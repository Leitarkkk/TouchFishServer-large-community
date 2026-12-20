import json
import secrets
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from types import SimpleNamespace

import pytest

from community_harness import Harness


SUMMARY = "/admin/ai/summary"
HEALTH = "/admin/health"


@pytest.fixture
def h():
    harness = Harness()
    harness.admin = harness.make_user("manager", stat="admin")
    harness.root = harness.make_user("root", stat="root")
    harness.member = harness.make_user("member")
    harness.gid = harness.groups.create_group(harness.admin[0], "group", "", "")
    yield harness
    harness.close()


def post(h, who, path=SUMMARY, **body):
    return h.post(path, {"uid": who[0], "password": who[1], **body})


def login(h, who):
    return {"Authorization": "Bearer " + post(h, who, "/auth/login", jwt=True)["token"]}


def test_auth_before_ai_config_and_job_lookup(h, monkeypatch):
    monkeypatch.setitem(sys.modules, "community_license", None)
    for path in (SUMMARY, SUMMARY + "/status"):
        assert h.post(path, {"uid": h.root[0]})["error"] == "AUTH_NOT_AUTHENTICATED"
        assert post(h, h.member, path, gid=h.gid)["error"] == "PERMISSION_DENIED"
        assert h.last_status == 403
        for who in (h.admin, h.root):
            assert post(h, who, path, gid=h.gid)["error"] == "ai_disabled"
    path = SUMMARY + "/unknown"
    assert h.client.get(path + "?token=not-accepted").status_code == 401
    assert h.client.get(path, headers=login(h, h.member)).status_code == 403
    headers = login(h, h.root)
    resp = h.client.get(path, headers=headers)
    assert resp.status_code == 403 and resp.json["error"] == "ai_disabled"
    assert resp.cache_control.no_store
    # No plaintext bearer tokens from an untrusted peer.
    resp = h.client.get(path, headers=headers, environ_base={"REMOTE_ADDR": "203.0.113.8"})
    assert resp.status_code == 403 and resp.json["error"] == "PERMISSION_DENIED"


REPORT = {"topics": ["构建"], "questions": ["何时上线？"], "sentiment": "中性",
          "risks": [], "suggestions": ["确认日期"]}


@pytest.fixture
def provider(h, monkeypatch):
    monkeypatch.delenv("TOUCHFISH_AI_API_KEY", raising=False)
    fake = SimpleNamespace(calls=[], started=threading.Event(), release=threading.Event(),
                           key=secrets.token_hex(16), result=REPORT, status=200)
    fake.release.set()

    class Endpoint(BaseHTTPRequestHandler):
        def do_POST(self):
            req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            fake.calls.append((self.path, self.headers.get("Authorization"), req))
            fake.started.set()
            fake.release.wait(5)
            data = {"choices": [{"message": {"content": json.dumps(fake.result)}}]}
            self.send_response(fake.status)
            self.end_headers()
            self.wfile.write(json.dumps(data).encode())

        def log_message(self, format, *args):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), Endpoint)
    thread = threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True)
    thread.start()
    monkeypatch.setitem(sys.modules, "community_license", SimpleNamespace(
        has_feature=lambda feature: feature == "ai_summary"))
    fake.config = {"enabled": True, "base_url": f"http://127.0.0.1:{server.server_port}/v1",
                   "api_key": fake.key, "model": "local-test"}
    fake.configure = lambda: h.config_path.write_text(json.dumps({**h.config(), "ai_summary": fake.config}))
    fake.configure()
    try:
        yield fake
    finally:
        fake.release.set()
        server.shutdown()
        thread.join()
        server.server_close()


def poll(h, headers, job_id):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        resp = h.client.get(SUMMARY + "/" + job_id, headers=headers)
        assert resp.status_code == 200 and resp.json["job_id"] == job_id, resp.data
        if resp.json["status"] in ("completed", "failed"):
            return resp.json
        time.sleep(0.01)
    pytest.fail("job did not finish")


def test_async_summary_over_http_is_scoped_and_secret(h, provider):
    headers = login(h, h.root)
    h.messages.add_message(42, 0, "何时上线？", group_id=h.gid)
    h.messages.add_message(42, 0, "private")
    h.messages.add_message(42, 0, "other", group_id=h.gid + 1)
    h.messages.add_message(42, 0, "file", group_id=h.gid, content_type="file")
    mid = h.messages.add_message(42, 0, "recalled", group_id=h.gid)["mid"]
    h.messages.recall_message(mid, 42)
    provider.release.clear()
    started = post(h, h.admin, gid=h.gid, days=7)
    try:
        assert started["success"] and started["status"] == "queued", started
        job_id = started["job_id"]
        assert provider.started.wait(3)
        assert post(h, h.admin, SUMMARY + "/status", job_id=job_id)["status"] == "running"
        assert h.client.get(SUMMARY + "/" + job_id, headers=login(h, h.member)).status_code == 403
    finally:
        provider.release.set()
    done = poll(h, headers, job_id)
    assert done["status"] == "completed" and done["result"] == REPORT
    assert done["message_count"] == 1 and done["gid"] == h.gid
    [(path, auth, req)] = provider.calls
    assert path == "/v1/chat/completions" and auth == "Bearer " + provider.key
    assert req["model"] == "local-test" and req["messages"][0]["role"] == "system"
    assert json.loads(req["messages"][1]["content"]) == ["何时上线？"]
    assert 0 < req["max_tokens"] <= 1024
    for data in (started, done, req, h.client.get("/info").json,
                 post(h, h.root, "/auth/server_settings/query")):
        assert provider.key not in repr(data)


def insert_messages(h, texts):
    h.messages.update(
        "INSERT INTO messages(sender_uid, receiver_uid, group_id, content, send_time) VALUES(1,0,?,?,?)",
        [(h.gid, text, time.time() - 60) for text in texts])


def test_segments_are_chronological_and_merges_are_bounded(h, provider):
    texts = [str(i) for i in range(1001)]
    insert_messages(h, texts)
    provider.result = dict(REPORT, topics=["话题" * 600])
    task = post(h, h.admin, gid=h.gid)
    done = poll(h, login(h, h.root), task["job_id"])
    assert done["message_count"] == len(texts) and done["result"] == provider.result
    batches, merges = [], []
    for _, _, req in provider.calls:
        system, user = req["messages"]
        assert len(user["content"].encode()) <= 12000
        data = json.loads(user["content"])
        if isinstance(data[0], str):
            batches.append(data)
        else:
            assert "merge" in system["content"].lower()
            assert data == [provider.result, provider.result]
            merges.append(data)
    assert list(map(len, batches)) == [200, 200, 200, 200, 200, 1]
    assert [text for batch in batches for text in batch] == texts
    assert len(merges) == len(batches) - 1


def test_oversized_unicode_and_escapes_are_split_losslessly(h, provider):
    texts = ["😀\x00\n\"" * 4000, "尾声"]
    insert_messages(h, texts)
    task = post(h, h.admin, gid=h.gid)
    done = poll(h, login(h, h.root), task["job_id"])
    assert done["message_count"] == len(texts)
    parts = []
    for _, _, req in provider.calls:
        body = req["messages"][1]["content"]
        assert len(body.encode()) <= 12000
        data = json.loads(body)
        if isinstance(data[0], str):
            parts.extend(data)
    assert "".join(parts) == "".join(texts)


def test_empty_summary_skips_model(h, provider):
    task = post(h, h.admin, gid=h.gid)
    done = poll(h, login(h, h.root), task["job_id"])
    assert done["status"] == "completed" and done["message_count"] == 0
    assert done["result"] == dict.fromkeys(("topics", "questions", "risks", "suggestions"), []) | {"sentiment": ""}
    assert not provider.calls


def test_cache_by_gid_and_window_coalesces_before_quota(h, provider):
    provider.config["daily_quota"] = 2
    provider.configure()
    insert_messages(h, ["hello"])
    headers = login(h, h.root)
    provider.release.clear()
    try:
        first = post(h, h.admin, gid=h.gid, days=1)
        assert provider.started.wait(3)
        again = post(h, h.root, gid=h.gid, days=1)
        assert first["job_id"] == again["job_id"] and again["cached"]
    finally:
        provider.release.set()
    assert poll(h, headers, first["job_id"])["status"] == "completed"
    second = post(h, h.admin, gid=h.gid, days=7)
    assert second["job_id"] != first["job_id"]
    assert poll(h, headers, second["job_id"])["status"] == "completed"
    other = h.groups.create_group(h.admin[0], "elsewhere", "", "")
    assert post(h, h.admin, gid=other, days=1)["error"] == "ai_quota_exceeded"
    assert h.last_status == 429
    cached = post(h, h.root, gid=h.gid, days=1)
    assert cached["job_id"] == first["job_id"] and cached["cached"]
    assert len(provider.calls) == 2


def test_historical_window_and_validation(h, provider):
    now = int(time.time())
    h.messages.update(
        "INSERT INTO messages(sender_uid, receiver_uid, group_id, content, send_time) VALUES(1,0,?,?,?)",
        [(h.gid, str(n), now - n) for n in (10, 20, 30)])
    for extra in ({"days": 0}, {"days": True}, {"days": 31}, {"start": now},
                  {"end": now}, {"start": 1, "end": now}, {"start": True, "end": 2},
                  {"start": float("nan"), "end": now}, {"start": now, "end": now + 60},
                  {"days": 1, "start": now - 10, "end": now}):
        assert post(h, h.admin, gid=h.gid, **extra)["error"] == "VALIDATION_INVALID_REQUEST"
    for bad in (None, True, -1, 2**63, "1"):
        assert post(h, h.root, gid=bad)["error"] == "VALIDATION_INVALID_REQUEST"
    assert post(h, h.root, gid=42)["error"] == "RESOURCE_GROUP_NOT_FOUND"
    assert not provider.calls
    task = post(h, h.admin, gid=h.gid, start=now - 20, end=now - 10)
    assert poll(h, login(h, h.root), task["job_id"])["message_count"] == 1
    assert json.loads(provider.calls[0][2]["messages"][1]["content"]) == ["20"]


def test_group_delivery_continues_during_and_after_provider_outage(h, provider):
    provider.status = 503
    provider.release.clear()
    delivered = []
    h.contact.push_group_message = lambda members, sender, event: delivered.append(event["mid"])

    def send(text):
        sent = post(h, h.admin, "/message/send", recipient=f"G{h.gid}", content=text, client_mid=text)
        assert sent["status"] == "sent"
        assert h.messages.get_message(sent["mid"])["content"] == text
        return sent["mid"]

    mids = [send("before-outage")]
    job = post(h, h.admin, gid=h.gid)
    try:
        assert provider.started.wait(3)
        mids.append(send("during-outage"))
        assert delivered == mids
        assert post(h, h.admin, SUMMARY + "/status", job_id=job["job_id"])["status"] == "running"
    finally:
        provider.release.set()
    failed = poll(h, login(h, h.admin), job["job_id"])
    assert failed["failure_code"] == "summary_failed"
    mids.append(send("after-outage"))
    assert delivered == mids
    assert post(h, h.admin, HEALTH, days=7)["success"]


def test_provider_error_is_sanitized_and_not_cached(h, provider):
    insert_messages(h, ["sample"])
    headers = login(h, h.admin)
    for status, report in ((503, REPORT), (200, {"topics": "wrong"}),
                           (200, dict(REPORT, risks=[provider.key])),
                           (200, dict(REPORT, topics=["a" * 4500]))):
        provider.result, provider.status = report, status
        started = post(h, h.root, gid=h.gid)
        failed = poll(h, headers, started["job_id"])
        assert failed["status"] == "failed" and failed["failure_code"] == "summary_failed"
        assert provider.key not in repr(failed) and "result" not in failed
    provider.result = REPORT
    task = post(h, h.admin, gid=h.gid)
    assert poll(h, headers, task["job_id"])["result"] == REPORT
    assert len(provider.calls) == 5


def test_license_and_configuration_fail_closed(h, provider, monkeypatch):
    headers = login(h, h.admin)
    task = post(h, h.admin, gid=h.gid)
    poll(h, headers, task["job_id"])
    for key, value in (("enabled", "true"), ("api_key", ""), ("base_url", "http://example.com"),
                       ("daily_quota", True), ("daily_quota", -1), ("model", None)):
        old = provider.config.get(key)
        provider.config[key] = value
        provider.configure()
        assert post(h, h.admin, gid=h.gid)["error"] == "ai_disabled"
        provider.config[key] = old
        if old is None:
            provider.config.pop(key)
    provider.configure()
    for module in (None, SimpleNamespace(has_feature=lambda feature: False),
                   SimpleNamespace(has_feature=lambda feature: 1/0)):
        monkeypatch.setitem(sys.modules, "community_license", module)
        assert post(h, h.admin, gid=h.gid)["error"] == "ai_disabled"
        assert h.client.get(SUMMARY + "/" + task["job_id"], headers=headers).json["error"] == "ai_disabled"
    assert not provider.calls


def test_health_empty_and_authorization_without_llm(h, monkeypatch):
    monkeypatch.setitem(sys.modules, "community_license", None)
    assert post(h, h.member, HEALTH)["error"] == "PERMISSION_DENIED"
    assert post(h, h.admin, HEALTH, days=8)["error"] == "VALIDATION_INVALID_REQUEST"
    assert post(h, h.admin, HEALTH, gid=True)["error"] == "VALIDATION_INVALID_REQUEST"
    assert post(h, h.admin, HEALTH, gid=404)["error"] == "RESOURCE_GROUP_NOT_FOUND"
    headers = login(h, h.admin)
    assert h.client.get(HEALTH + "?days=seven", headers=headers).status_code == 400
    data = h.client.get(HEALTH + "?days=30", headers=headers).json
    assert data["success"] and data["days"] == len(data["daily"]) == 30
    assert data["daily"][-1]["new"] == 3  # All registered users, including the root.
    for day in data["daily"]:
        for key in ("messages", "active", "retention", "unanswered_questions"):
            assert day[key] == 0
    assert all(day["new"] == 0 for day in data["daily"][:-1])


def test_daily_health_scoped_and_replies_across_days(h, provider):
    today = int(time.time() // 86400) * 86400
    def msg(uid, text, timestamp, *, gid=h.gid, quote=-1, kind="plain", deleted=0):
        return h.messages.execute(
            """INSERT INTO messages(sender_uid, receiver_uid, group_id, content,
               send_time, quote, content_type, deleted) VALUES(?,0,?,?,?,?,?,?)""",
            (uid, gid, text, timestamp, quote, kind, deleted))

    msg(1, "previous", today - 7 * 86400)
    msg(1, "retained", today - 6 * 86400)
    q = msg(1, "when?", today - 10)
    unanswered = msg(2, "何时？ ", today - 9)
    msg(1, "ignored?", today - 8, deleted=1)
    msg(2, "ignored?", today - 7, kind="event")
    msg(3, "unrelated?", today - 6, gid=h.gid + 1, quote=unanswered)
    msg(3, "private?", today - 5, gid=None)
    msg(2, "rephrasing", today - 1, quote=unanswered)
    msg(2, "reply", today, quote=q)
    msg(3, "attachment?", today, kind="file")
    data = post(h, h.admin, HEALTH, gid=h.gid, days=7)
    assert data["success"] and len(data["daily"]) == 7
    first, *_, yesterday, current = data["daily"]
    assert first["retention"] == 1 and first["messages"] == 1
    assert yesterday["messages"] == 3 and yesterday["active"] == 2
    assert yesterday["unanswered_questions"] == 1 and yesterday["retention"] == 0
    assert current["messages"] == 2 and current["active"] == 2 and current["new"] == 1
    assert current["unanswered_questions"] == 0 and current["retention"] == 0.5
    assert current["date"] == time.strftime("%Y-%m-%d", time.gmtime(today))
    headers = login(h, h.root)
    assert h.client.get(f"{HEALTH}?gid={h.gid}", headers=headers).json["daily"] == data["daily"]
    all_groups = h.client.get(HEALTH, headers=headers).json["daily"]
    assert all_groups[-2]["messages"] == 4 and all_groups[-2]["unanswered_questions"] == 2
    assert not provider.calls


def test_cache_expiration_and_daily_rollover(h, provider, monkeypatch):
    import ai_summary

    clock = SimpleNamespace(seconds=0)
    monkeypatch.setattr(ai_summary, "time", SimpleNamespace(
        monotonic=lambda: clock.seconds, time=lambda: clock.seconds))
    provider.config["daily_quota"] = 1
    provider.configure()
    headers = login(h, h.root)
    first = post(h, h.root, gid=h.gid)
    poll(h, headers, first["job_id"])
    clock.seconds = 599
    assert post(h, h.admin, gid=h.gid)["cached"]
    clock.seconds = 600
    assert post(h, h.admin, gid=h.gid)["error"] == "ai_quota_exceeded"
    clock.seconds = 3600
    assert h.client.get(SUMMARY + "/" + first["job_id"], headers=headers).status_code == 404
    clock.seconds = 86400
    second = post(h, h.root, gid=h.gid)
    assert first["job_id"] != second["job_id"]
    poll(h, headers, second["job_id"])


def test_health_paging_same_timestamp_and_real_empty_group(h):
    h.groups.execute("UPDATE group_members SET join_time = 0 WHERE gid = ?", (h.gid,))
    daily = post(h, h.root, HEALTH, gid=h.gid)["daily"]
    assert all(all(v == 0 for key, v in row.items() if key != "date") for row in daily)
    then = time.time() - 60
    h.messages.update(
        "INSERT INTO messages(sender_uid, receiver_uid, group_id, content, send_time) VALUES(1,0,?,?,?)",
        [(h.gid, "how?", then)] * 1025)
    daily = post(h, h.root, HEALTH, gid=h.gid)["daily"]
    assert sum(row["messages"] for row in daily) == 1025
    assert sum(row["unanswered_questions"] for row in daily) == 1025


def test_worker_stops_sending_after_license_revocation(h, provider, monkeypatch):
    insert_messages(h, ["text"] * 201)
    # Keep the manager authorized to poll, revoke generation after the first call.
    caller = threading.current_thread()
    monkeypatch.setitem(sys.modules, "community_license", SimpleNamespace(
        has_feature=lambda _: threading.current_thread() is caller or not provider.calls))
    headers = login(h, h.root)
    task = post(h, h.admin, gid=h.gid)
    assert provider.started.wait(3)
    assert poll(h, headers, task["job_id"])["status"] == "failed"
    assert len(provider.calls) == 1


def test_segment_limit_is_a_failure_not_a_truncated_success(h, provider, monkeypatch):
    import ai_summary

    monkeypatch.setattr(ai_summary, "MAX_SEGMENTS", 2)
    insert_messages(h, ["text"] * 401)
    task = post(h, h.admin, gid=h.gid)
    done = poll(h, login(h, h.root), task["job_id"])
    assert done["status"] == "failed" and "result" not in done
    assert len(provider.calls) == 2
