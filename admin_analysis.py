"""Authenticated group analysis endpoints. Never take credentials from URLs."""
import time

from flask import g, request

from ai_summary import SummaryJobs, settings
from error_codes import normalize_error


def _error(code):
    return {"success": False, "error": code}


def _manager_error():
    identity = g.get("auth_identity")
    if not identity:
        return _error("not_authenticated")
    if identity["stat"] not in ("admin", "root"):
        return _error("forbidden")


def _valid_gid(gid):
    return type(gid) is int and 0 <= gid <= 2**63 - 1


def _health_rows(messages, gid, start, end):
    # Only transfer IDs, timestamps and a question flag, never message bodies.
    query = """SELECT send_time, mid, group_id, sender_uid, quote,
                      CASE WHEN content_type = 'plain' AND (RTRIM(content) LIKE ? OR RTRIM(content) LIKE ?)
                           THEN 1 ELSE 0 END
               FROM messages WHERE deleted = 0 AND content_type != 'event'
               AND (send_time, mid) > (?, ?) AND send_time < ? AND """
    query += "group_id IS NOT NULL" if gid is None else "group_id = ?"
    query += " ORDER BY send_time, mid LIMIT 1024"
    cursor = (start, -1)
    while True:
        args = ("%?", "%？", *cursor, end)
        rows = messages.query(query, args if gid is None else args + (gid,))
        yield from rows
        if len(rows) < 1024:
            return
        cursor = rows[-1][:2]


def _health(messages, groups, users, gid, days):
    now = time.time()
    # The extra UTC day supplies the denominator for the first reported day.
    start = (int(now // 86400) - days) * 86400
    active = [set() for _ in range(days + 1)]
    daily: list[dict] = [
        {"date": time.strftime("%Y-%m-%d", time.gmtime(start + i * 86400)),
         "messages": 0, "new": 0, "unanswered_questions": 0}
        for i in range(days + 1)
    ]
    pending = {}
    for ts, mid, group, sender, quote, question in _health_rows(messages, gid, start, now):
        index = int((ts - start) // 86400)
        active[index].add(sender)
        daily[index]["messages"] += 1
        if index == 0:
            continue
        previous = pending.get((group, quote))
        if previous and previous[1] != sender:
            daily[previous[0]]["unanswered_questions"] -= 1
            del pending[group, quote]
        if question:
            pending[group, mid] = index, sender
            daily[index]["unanswered_questions"] += 1
    if gid is None:
        joins = users.query("SELECT create_time FROM users WHERE create_time >= ? AND create_time < ?",
                            (start + 86400, now))
    else:
        joins = groups.query("""SELECT join_time FROM group_members WHERE gid = ?
                                AND join_time >= ? AND join_time < ?""", (gid, start + 86400, now))
    for (ts,) in joins:
        daily[int((ts - start) // 86400)]["new"] += 1
    for i in range(1, days + 1):
        today, yesterday = active[i], active[i - 1]
        daily[i]["active"] = len(today)
        daily[i]["retention"] = len(today & yesterday) / len(yesterday) if yesterday else 0.0
    return {"success": True, "gid": gid, "days": days, "daily": daily[1:]}


def register(app, api, resolve_auth, plaintext_allowed, read_config, messages, groups, users):
    jobs = SummaryJobs(messages, read_config)

    def bearer_get(handler):
        # Secret POST remains available when the transport requires TF encryption.
        if not request.is_secure and not plaintext_allowed(request):
            data = _error("forbidden")
        else:
            scheme, _, token = request.headers.get("Authorization", "").partition(" ")
            if scheme.lower() != "bearer" or not token:
                data = _error("not_authenticated")
            else:
                ok, resolved = resolve_auth({"token": token})
                data = handler() if ok else resolved
        body, status = normalize_error(data, detailed=True)
        return body, status, {"Cache-Control": "private, no-store"}

    @api("/admin/ai/summary", methods=["POST"])
    def create_summary(req):
        if denied := _manager_error():
            return denied
        cfg = settings(read_config())
        if not cfg:
            return _error("ai_disabled")
        gid = req.get("gid")
        if not _valid_gid(gid):
            return _error("invalid_request")
        if "start" in req or "end" in req:
            start, end = req.get("start"), req.get("end")
            if ("days" in req or type(start) not in (float, int) or type(end) not in (float, int)
                    or not 0 <= start < end <= time.time() or end - start > 30 * 86400):
                return _error("invalid_request")
            days = None
        else:
            days = req.get("days", 7)
            if type(days) is not int or not 1 <= days <= 30:
                return _error("invalid_request")
            end = time.time()
            start = end - days * 86400
        if not groups.get_group_settings(gid):
            return _error("group_not_found")
        return jobs.submit(cfg, gid, start, end, days)

    def status(job_id):
        if denied := _manager_error():
            return denied
        if not settings(read_config()):
            return _error("ai_disabled")
        if not isinstance(job_id, str):
            return _error("invalid_request")
        return jobs.status(job_id) or _error("not_found")

    @app.get("/admin/ai/summary/<job_id>")
    def get_summary(job_id):
        return bearer_get(lambda: status(job_id))

    @api("/admin/ai/summary/status", methods=["POST"])
    def summary_status(req):
        return status(req.get("job_id"))

    def health(req):
        if denied := _manager_error():
            return denied
        gid, days = req.get("gid"), req.get("days", 7)
        if type(days) is not int or days not in (7, 30):
            return _error("invalid_request")
        if "gid" in req:
            if not _valid_gid(gid):
                return _error("invalid_request")
            if not groups.get_group_settings(gid):
                return _error("group_not_found")
        return _health(messages, groups, users, gid, days)

    @app.get("/admin/health")
    def get_health():
        args = {k: int(v) if v.isascii() and v.isdigit() and len(v) <= 19 else None
                for k, v in request.args.items() if k in ("gid", "days")}
        return bearer_get(lambda: health(args))

    @api("/admin/health", methods=["POST"])
    def query_health(req):
        return health(req)
