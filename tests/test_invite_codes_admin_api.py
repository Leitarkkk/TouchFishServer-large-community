import re
import time

import pytest

import invite_codes
from community_harness import Harness

CODE_RE = re.compile(r"^[0-9A-HJKMNP-TV-Z]{10}$")


@pytest.fixture
def h():
    harness = Harness()
    yield harness
    harness.close()


@pytest.fixture
def root(h):
    return h.make_user("root_user", stat="root")


def _call(h, action, who, **body):
    uid, pwd = who
    return h.post("/admin/invite_codes/" + action, {"uid": uid, "password": pwd, **body})


def test_create_returns_plaintext_once_and_stores_only_hmac(h, root):
    res = _call(h, "create", root, max_uses=3, note=" beta ")
    assert res["success"] is True and CODE_RE.match(res["code"])
    assert res["code_prefix"] == res["code"][:4]
    assert res["max_uses"] == 3 and res["used_count"] == 0
    assert res["note"] == "beta" and h.invites.get(res["id"])[9] == "beta"
    row = h.invites.get(res["id"])
    assert row[1] == invite_codes.hash_code(b"test-secret-01234567890123456789", res["code"])
    assert res["code"] not in repr(row)
    # 整库扫描：明文不得落盘
    dump = repr(h.invites.query("SELECT * FROM invite_codes"))
    assert res["code"] not in dump


def test_list_only_exposes_prefix_and_usage(h, root):
    created = [_call(h, "create", root, note=str(i)) for i in range(3)]
    res = _call(h, "list", root)
    assert res["success"] and res["total"] == 3
    for item in res["codes"]:
        assert set(item) == {"id", "code_prefix", "created_by", "created_at", "expires_at", "max_uses",
                             "used_count", "bound_gid", "note", "revoked", "status"}
        assert item["status"] == "active"
    blob = repr(res)
    for c in created:
        assert c["code"] not in blob
    # 倒序 + 分页
    assert [x["id"] for x in res["codes"]] == sorted((c["id"] for c in created), reverse=True)
    page = _call(h, "list", root, limit=1, offset=1)
    assert len(page["codes"]) == 1 and page["total"] == 3


def test_revoke_takes_effect_immediately(h, root):
    created = _call(h, "create", root)
    assert _call(h, "revoke", root, id=created["id"])["success"] is True
    assert _call(h, "revoke", root, id=created["id"])["success"] is True  # 幂等
    row = h.invites.get(created["id"])
    assert row[10] == 1
    listed = _call(h, "list", root)["codes"][0]
    assert listed["revoked"] is True and listed["status"] == "revoked"
    missing = _call(h, "revoke", root, id=9999)
    assert missing["error"] == "RESOURCE_NOT_FOUND"


def test_status_reflects_expiry_and_exhaustion(h, root):
    created = _call(h, "create", root, expires_in_seconds=3600, max_uses=1)
    assert created["status"] == "active"
    h.invites.execute("UPDATE invite_codes SET expires_at = ? WHERE id = ?", (time.time() - 1, created["id"]))
    assert _call(h, "list", root)["codes"][0]["status"] == "expired"
    h.invites.execute("UPDATE invite_codes SET expires_at = NULL, used_count = max_uses WHERE id = ?", (created["id"],))
    assert _call(h, "list", root)["codes"][0]["status"] == "exhausted"


def test_only_root_may_manage(h, root):
    created = _call(h, "create", root)
    for name, stat in (("admin_user", "admin"), ("plain_user", "user")):
        who = h.make_user(name, stat=stat)
        for action, extra in (("create", {}), ("list", {}), ("revoke", {"id": created["id"]})):
            res = _call(h, action, who, **extra)
            assert res["error"] == "PERMISSION_DENIED" and h.last_status == 403
    assert h.invites.get(created["id"])[10] == 0
    wrong = _call(h, "list", (root[0], "wrong-password"))
    assert wrong["error"] == "AUTH_FAILED"


@pytest.mark.parametrize("body", [
    {"max_uses": 0}, {"max_uses": "3"}, {"max_uses": True}, {"max_uses": 10 ** 9},
    {"expires_in_seconds": -5}, {"expires_in_seconds": "x"},
    {"expires_in_seconds": 10 ** 400}, {"expires_at": 10 ** 400},
    {"expires_in_seconds": 1e-20},
    {"expires_in_seconds": float("nan")}, {"expires_in_seconds": float("inf")},
    {"expires_at": 1}, {"expires_at": float("nan")}, {"expires_at": float("inf")},
    {"expires_in_seconds": 60, "expires_at": time.time() + 120},
    {"bound_gid": 424242}, {"bound_gid": "1"}, {"bound_gid": 10 ** 25},
    {"note": "x" * 201}, {"note": 5},
])
def test_create_validation(h, root, body):
    res = _call(h, "create", root, **body)
    assert res["error"] == "VALIDATION_INVALID_REQUEST" and h.last_status == 400
    assert h.invites.query("SELECT COUNT(*) FROM invite_codes")[0][0] == 0


def test_list_and_revoke_reject_overflow_and_invalid_types(h, root):
    for bad in ({"offset": 10 ** 25}, {"offset": True}, {"limit": True}, {"limit": 1.5}):
        res = _call(h, "list", root, **bad)
        assert res["error"] == "VALIDATION_INVALID_REQUEST" and h.last_status == 400
    for bad_id in (10 ** 25, 0, -1, True):
        res = _call(h, "revoke", root, id=bad_id)
        assert res["error"] == "VALIDATION_INVALID_REQUEST" and h.last_status == 400


def test_create_with_bound_group_and_expiry(h, root):
    gid = h.groups.create_group(root[0], "bound", "", "")
    res = _call(h, "create", root, bound_gid=gid, expires_in_seconds=60)
    assert res["bound_gid"] == gid and res["status"] == "active"
    assert 0 < res["expires_at"] - time.time() <= 60


def test_codes_are_unique_and_normalizable():
    codes = {invite_codes.generate_code() for _ in range(500)}
    assert len(codes) == 500 and all(CODE_RE.match(c) for c in codes)
    assert invite_codes.normalize_code(" abcd-efgh-jk ") == "ABCDEFGHJK"
    assert invite_codes.normalize_code("oi1lO0abcd") == "011100ABCD"
    assert invite_codes.normalize_code("short") is None
    assert invite_codes.normalize_code("ABCDEFGHJU") is None  # U 不在字母表
    assert invite_codes.normalize_code(None) is None


def test_hash_depends_on_secret():
    assert invite_codes.hash_code(b"a", "ABCDEFGHJK") != invite_codes.hash_code(b"b", "ABCDEFGHJK")
    assert invite_codes.hash_code("a", "ABCDEFGHJK") == invite_codes.hash_code(b"a", "ABCDEFGHJK")
