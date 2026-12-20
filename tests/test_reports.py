from concurrent.futures import ThreadPoolExecutor

import pytest

from community_harness import Harness


@pytest.fixture
def h():
    harness = Harness()
    try:
        harness.alice = harness.make_user("alice")
        harness.bob = harness.make_user("bobby")
        yield harness
    finally:
        harness.close()


def call(h, who, path, **body):
    return h.post(path, {"uid": who[0], "password": who[1], **body})


def submit(h, target_type="user", target_id=None, **body):
    if target_id is None:
        target_id = h.bob[0]
    return call(h, h.alice, "/report/create", target_type=target_type, target_id=target_id,
                **{"reason": "  abusive  ", **body})


def test_report_three_targets_and_view_only_own_status(h):
    alice, bob = h.alice[0], h.bob[0]
    mid = h.messages.add_message(bob, alice, "private text")["mid"]
    h.forum.create_forum_table()
    fid = h.forum.create_forum("forum", bob, "intro")
    pid = h.forum.send_post(fid, bob, "title", "content")
    receipts = [submit(h), submit(h, "message", mid), submit(h, "post", pid, fid=fid)]
    assert h.last_status == 200, receipts
    assert all(r["success"] and r["status"] == "pending" for r in receipts)
    reports = call(h, h.alice, "/report/list", reporter_uid=bob)["reports"]
    assert [r["id"] for r in reports] == [r["id"] for r in receipts[::-1]]
    assert [r["target_type"] for r in reports] == ["post", "message", "user"]
    assert reports[0]["fid"] == fid and reports[1]["target_id"] == mid
    assert all(r["reason"] == "abusive" and r["status"] == "pending" for r in reports)
    assert call(h, h.bob, "/report/list", reporter_uid=alice)["reports"] == []
    assert "private text" not in repr(reports)


def test_only_visible_targets_and_authenticated_bounded_reports(h):
    bob = h.bob[0]
    charlie = h.make_user("charlie")[0]
    mid = h.messages.add_message(bob, charlie, "private")["mid"]
    assert submit(h, "message", mid)["error"] == "RESOURCE_NOT_FOUND"
    gid = h.groups.create_group(bob, "group", "", "")
    group_mid = h.messages.add_message(bob, -1, "group text", group_id=gid)["mid"]
    assert submit(h, "message", group_mid)["error"] == "RESOURCE_NOT_FOUND"
    h.groups.add_member(gid, h.alice[0])
    assert submit(h, "message", group_mid)["success"]
    assert h.post("/report/list", {"uid": bob})["error"] == "AUTH_NOT_AUTHENTICATED"
    assert submit(h, "user", 987654)["error"] == "RESOURCE_NOT_FOUND"
    for bad in [{"reason": " "}, {"reason": "x" * 501}, {"target_id": False},
                {"target_type": "post"}, {"target_type": "file"}, {"reason": "x\0y"}]:
        assert submit(h, **bad)["error"] == "VALIDATION_INVALID_REQUEST"
    assert len(call(h, h.alice, "/report/list")["reports"]) == 1


def test_owner_paging_and_admin_queue(h):
    admin = h.make_user("manager", stat="admin")
    old = submit(h, target_uid=admin[0], reporter_uid=admin[0])["id"]
    new = submit(h, reason="more")["id"]
    assert call(h, h.alice, "/report/list", limit=1)["next_before"] == new
    page = call(h, h.alice, "/report/list", before_id=new)
    assert page["next_before"] is None and [r["id"] for r in page["reports"]] == [old]
    path = "/admin/reports/list"
    assert call(h, h.alice, path)["error"] == "PERMISSION_DENIED"
    queue = call(h, admin, path, status="pending")["reports"]
    assert queue[1]["target_uid"] == h.bob[0] and queue[1]["reporter_uid"] == h.alice[0]
    assert not call(h, admin, path, status="resolved")["reports"]
    for bad in [{"limit": 101}, {"limit": True}, {"before_id": -1}, {"status": "???"}]:
        assert call(h, admin, path, **bad)["error"] == "VALIDATION_INVALID_REQUEST"


@pytest.mark.parametrize("action", ["mute", "ban", "dismiss"])
def test_admin_handles_once_and_records_action_without_leaking_notes(h, action):
    admin = h.make_user("moderator", stat="admin")
    rid = submit(h)["id"]
    path = "/admin/reports/handle"
    args = dict(report_id=rid, action=action, reason="moderator decision", duration_seconds=600,
                target_uid=h.alice[0])
    assert call(h, h.bob, path, **args)["error"] == "PERMISSION_DENIED"
    reply = call(h, admin, path, **args)
    assert reply["success"], reply
    assert call(h, admin, path, **args)["error"] == "CONFLICT"
    own = call(h, h.alice, "/report/list")["reports"][0]
    assert own["status"] == ("dismissed" if action == "dismiss" else "resolved")
    assert own["handled_at"] >= own["created_at"] and own["action"] == action
    assert "moderator decision" not in repr(own)
    assert h.reports.query("SELECT report_id, actor_uid, target_uid, action, reason, outcome "
                           "FROM audit_logs") == [(rid, admin[0], h.bob[0], action,
                                                  "moderator decision", "success")]
    if action != "dismiss":
        punishment, = h.punishments.list_for_user(h.bob[0])
        assert punishment[2:5] == (action, "moderator decision", admin[0])
        assert punishment[6] - punishment[5] == 600
        assert h.punishments.active_restriction(h.bob[0])


def test_admin_cannot_punish_root_or_delete_account_by_report(h):
    admin = h.make_user("moderator", stat="admin")
    root = h.make_user("owner", stat="root")
    rid = submit(h, target_id=root[0])["id"]
    path = "/admin/reports/handle"
    for action in ["delete", "invalid", "ban"]:
        res = call(h, admin, path, report_id=rid, action=action, reason="internal")
        assert res["error"] in ("VALIDATION_INVALID_REQUEST", "PERMISSION_DENIED")
    assert not h.punishments.active_restriction(root[0])
    assert call(h, admin, "/admin/reports/list")["reports"][0]["status"] == "pending"


def test_delete_reuses_recall_fanout_and_forum_removal(h):
    admin = h.make_user("moderator", stat="admin")
    alice, bob = h.alice[0], h.bob[0]
    mid = h.messages.add_message(bob, alice, "message evidence")["mid"]
    h.forum.create_forum_table()
    fid = h.forum.create_forum("forum", bob, "intro")
    pid = h.forum.send_post(fid, bob, "title", "post evidence")
    for kind, key in [("message", mid), ("post", pid)]:
        rid = submit(h, kind, key, fid=fid)["id"]
        report = call(h, admin, "/admin/reports/list")["reports"][0]
        assert "evidence" in report["preview"]
        assert call(h, admin, "/admin/reports/handle", report_id=rid,
                    action="delete", reason="not allowed")["success"]
    assert h.messages.get_message(mid)["deleted_by"] == admin[0]
    assert {uid for uid, event in h.recalls if event["mid"] == mid} == {alice, bob}
    assert not h.forum.query_post_pid(fid, pid)
    assert len(h.reports.query("SELECT id FROM audit_logs WHERE action='delete' AND outcome='success'")) == 2


def test_audit_export_requires_manager_filters_target_and_half_open_time(h):
    admin = h.make_user("moderator", stat="admin")
    path = "/admin/audit/export"
    for who in [h.alice, h.bob, h.bob]:
        rid = submit(h, target_id=who[0])["id"]
        assert call(h, admin, "/admin/reports/handle", report_id=rid,
                    action="dismiss", reason="已查证")["success"]
    assert call(h, h.alice, path)["error"] == "PERMISSION_DENIED"
    assert h.last_status == 403
    exported = call(h, admin, path, target_uid=h.bob[0])
    newest, older = exported["audit_logs"]
    assert newest["reason"] == "已查证" and newest["time_utc"].endswith("+00:00")
    assert admin[1] not in repr(exported) and "abusive" not in repr(exported)
    filtered = call(h, admin, path, start=older["created_at"], end=newest["created_at"])
    assert filtered["audit_logs"] == [older]
    assert call(h, admin, path, actor_uid=h.alice[0])["audit_logs"] == []
    for bad in [{"start": 5, "end": 2}, {"start": float("nan")}, {"target_uid": -1},
                {"end": "today"}, {"actor_uid": False}, {"limit": 5000}]:
        assert call(h, admin, path, **bad)["error"] == "VALIDATION_INVALID_REQUEST"


def test_uncertain_action_preserves_claim_and_redacts_failure(h, monkeypatch):
    admin = h.make_user("moderator", stat="admin")
    rid = submit(h)["id"]
    args = dict(report_id=rid, action="mute", reason="reviewed")
    path = "/admin/reports/handle"
    create = h.punishments.create

    def lost_reply(*args, **kwargs):
        create(*args, **kwargs)
        raise RuntimeError("sensitive details")

    monkeypatch.setattr(h.punishments, "create", lost_reply)
    assert call(h, admin, path, **args)["error"] == "SERVER_ERROR"
    assert call(h, admin, path, **args)["error"] == "CONFLICT"
    assert len(h.punishments.list_for_user(h.bob[0])) == 1
    rows = call(h, admin, "/admin/audit/export")["audit_logs"]
    assert rows[0]["outcome"] == "uncertain" and "sensitive details" not in repr(rows)


def test_two_stores_cannot_claim_same_report_twice(h):
    rid = submit(h)["id"]
    store = h.reports
    with type(store)(store.path, store.api_pt) as other, ThreadPoolExecutor(max_workers=2) as pool:
        claims = list(pool.map(lambda db: db.claim(rid, 3, "dismiss", "checked", None), (store, other)))
        assert claims.count(None) == 1
        assert len(other.query("SELECT id FROM audit_logs")) == 1
