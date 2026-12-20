"""Authenticated API routes; reuse web.api's transport, identity and write guards."""
import json
from datetime import datetime, timezone
from functools import wraps

from flask import g


def _error(code):
    return {"success": False, "error": code}


def _valid_id(value):
    # The first uid, fid and pid can all be zero.
    return type(value) is int and 0 <= value <= 2_147_483_647


def _reason(value):
    if not isinstance(value, str) or "\0" in value or not 1 <= len(value.strip()) <= 500:
        return None
    try:
        value.encode("utf-8")
    except UnicodeError:
        return None
    return value.strip()


def _paging(req):
    limit, before = req.get("limit", 50), req.get("before_id")
    if type(limit) is not int or not 1 <= limit <= 100:
        return None
    if before is not None and not _valid_id(before):
        return None
    return {"limit": limit, "before_id": before}


def register(api, reports, users, messages, groups, forum, is_manager,
             issue_punishment, recall_as, remove_post_as):
    def authenticated(*, admin=False):
        def decorate(handler):
            @wraps(handler)
            def guarded(req):
                identity = g.get("auth_identity")
                if not identity:
                    return _error("not_authenticated")
                uid = identity["uid"]
                if admin and not is_manager(uid):
                    return _error("forbidden")
                return handler(uid, req)
            return guarded
        return decorate

    @api("/report/create", methods=["POST"])
    @authenticated()
    def report_create(uid, req):
        kind, key = req.get("target_type"), req.get("target_id")
        reason = _reason(req.get("reason"))
        if not _valid_id(key) or not reason:
            return _error("invalid_request")
        fid = None
        if kind == "user":
            if not users.uid_query(key):
                return _error("not_found")
            author = key
        elif kind == "message":
            message = messages.get_message(key)
            if not message or message["deleted"]:
                return _error("not_found")
            author, gid = message["sender_uid"], message["group_id"]
            if gid is not None:
                visible = groups.is_member(gid, uid)
            else:
                visible = uid in (author, message["receiver_uid"])
            if not visible:
                return _error("not_found")
        elif kind == "post":
            fid = req.get("fid")
            if not _valid_id(fid):
                return _error("invalid_request")
            post = forum.query_post_pid(fid, key)
            if not post:
                return _error("not_found")
            author = post[0][3]
        else:
            return _error("invalid_request")
        report_id = reports.create(uid, kind, key, author, reason, fid)
        return {"success": True, "id": report_id, "status": "pending"}

    def page(req, reporter_uid=None):
        options = _paging(req)
        status = req.get("status")
        if not options or status not in (None, "pending", "processing", "resolved", "dismissed"):
            return _error("invalid_request")
        items, before = reports.page(reporter_uid=reporter_uid, status=status, **options)
        return {"success": True, "reports": items, "next_before": before}

    @api("/report/list", methods=["POST"])
    @authenticated()
    def report_list(uid, req):
        return page(req, uid)

    @api("/admin/reports/list", methods=["POST"])
    @authenticated(admin=True)
    def admin_report_list(uid, req):
        result = page(req)
        for report in result.get("reports", []):
            key = report["target_id"]
            if report["target_type"] == "message":
                message = messages.get_message(key)
                if message and not message["deleted"]:
                    report["preview"] = (message["content"] or "")[:500]
            elif report["target_type"] == "post":
                post = forum.query_post_pid(report["fid"], key)
                if post:
                    report["preview"] = (post[0][4] or "")[:500]
        return result

    @api("/admin/reports/handle", methods=["POST"])
    @authenticated(admin=True)
    def handle_report(uid, req):
        rid, action = req.get("report_id"), req.get("action")
        reason = _reason(req.get("reason"))
        if not _valid_id(rid) or not reason or action not in ("mute", "ban", "dismiss", "delete"):
            return _error("invalid_request")
        duration = req.get("duration_seconds") if action in ("mute", "ban") else None
        if duration is not None and (not _valid_id(duration) or duration == 0):
            return _error("invalid_request")
        target = reports.target(rid)
        if not target:
            return _error("not_found")
        kind, key, fid, author = target
        if action == "delete" and kind not in ("message", "post"):
            return _error("invalid_request")
        audit_id = reports.claim(rid, uid, action, reason, duration)
        if audit_id is None:
            return _error("conflict")
        try:
            if action == "dismiss":
                result = {"success": True}
            elif action == "delete":
                if kind == "message":
                    result = json.loads(recall_as(uid, key))
                else:
                    result = {"success": remove_post_as(uid, fid, key)}
            else:
                result = issue_punishment(uid, {
                    "target_uid": author, "kind": action, "reason": reason,
                    "duration_seconds": duration,
                })
        except Exception:
            reports.finish(rid, audit_id, action, "uncertain")
            return _error("Server error")
        if not isinstance(result, dict) or not result.get("success"):
            reports.finish(rid, audit_id, action, "rejected")
            return _error("forbidden")
        reports.finish(rid, audit_id, action, "success", result.get("punishment_id"))
        return {"success": True, "id": rid, "audit_id": audit_id}

    @api("/admin/audit/export", methods=["POST"])
    @authenticated(admin=True)
    def audit_export(uid, req):
        options = _paging(req)
        target, actor = req.get("target_uid"), req.get("actor_uid")
        start, end = req.get("start"), req.get("end")
        if not options or any(v is not None and not _valid_id(v) for v in (target, actor)):
            return _error("invalid_request")
        for stamp in (start, end):
            if stamp is not None and (type(stamp) not in (int, float) or not 0 <= stamp < 253402300800):
                return _error("invalid_request")
        if start is not None and end is not None and start >= end:
            return _error("invalid_request")
        rows, before = reports.audit(target_uid=target, actor_uid=actor, start=start, end=end, **options)
        for row in rows:
            row["time_utc"] = datetime.fromtimestamp(row["created_at"], timezone.utc).isoformat()
        return {"success": True, "audit_logs": rows, "next_before": before}
