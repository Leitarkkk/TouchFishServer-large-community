import json
import sqlite3
import pytest
from community_harness import Harness


@pytest.fixture
def h():
    harness = Harness({"registration_mode": "invite", "invite_fail_rate_limit": 3})
    yield harness
    harness.close()


def _reg(h, name, code):
    return h.post("/auth/register", {"username": name, "password": "Passw0rd!x", "invite_code": code})


def test_failures_over_threshold_return_rate_limited(h):
    for i in range(3):
        res = _reg(h, "user%d" % i, "BADCODE%03d" % i)
        assert res["error"] == "INVALID_INVITE_CODE" and h.last_status == 400
    res = _reg(h, "user9", "ZZZZZZZZZZ")
    assert res["error"] == "RATE_LIMITED" and h.last_status == 429


def test_storage_errors_do_not_count_as_invalid_invites(h, monkeypatch):
    root = h.make_user("root_user", stat="root")
    made = h.post("/admin/invite_codes/create", {"uid": root[0], "password": root[1]})

    def unavailable(*args):
        raise sqlite3.OperationalError("storage offline")

    with monkeypatch.context() as m:
        m.setattr(h.invites, "redeem", unavailable)
        for _ in range(3):
            res = _reg(h, "retry_user", made["code"])
            assert h.last_status == 503 and res["error"] == "RESOURCE_UNAVAILABLE"
    result = _reg(h, "retry_user", made["code"])
    assert isinstance(result, bytes) and result.endswith(b"True")
    assert h.invites.get(made["id"])[7] == 1


def test_valid_code_also_blocked_once_limited_and_nothing_consumed(h):
    root = h.make_user("root_user", stat="root")
    made = h.post("/admin/invite_codes/create", {"uid": root[0], "password": root[1]})
    for i in range(3):
        _reg(h, "user%d" % i, "BADCODE%03d" % i)
    assert _reg(h, "good", made["code"])["error"] == "RATE_LIMITED"
    assert h.invites.get(made["id"])[7] == 0


def test_error_message_does_not_leak_state(h):
    root = h.make_user("root_user", stat="root")
    revoked = h.post("/admin/invite_codes/create", {"uid": root[0], "password": root[1]})
    h.invites.revoke(revoked["id"])
    a = _reg(h, "user1", revoked["code"])
    b = _reg(h, "user2", "ZZZZZZZZZZ")
    assert a == b


def test_missing_code_is_not_counted_as_guess(h):
    for i in range(6):
        assert h.post("/auth/register", {"username": "u%d" % i, "password": "Passw0rd!x"})["error"] == "INVITE_CODE_REQUIRED"
    assert _reg(h, "user1", "ZZZZZZZZZZ")["error"] == "INVALID_INVITE_CODE"


def test_limit_zero_disables_and_is_root_configurable(h):
    root = h.make_user("root_user", stat="root")
    res = h.post("/auth/server_settings/update", {"uid": root[0], "password": root[1], "invite_fail_rate_limit": 0})
    assert "error" not in res and h.config()["invite_fail_rate_limit"] == 0
    for i in range(8):
        assert _reg(h, "user%d" % i, "BADCODE%03d" % i)["error"] == "INVALID_INVITE_CODE"
    bad = h.post("/auth/server_settings/update", {"uid": root[0], "password": root[1], "invite_fail_rate_limit": -1})
    assert bad["error"] == "VALIDATION_INVALID_REQUEST" and h.last_status == 400
    assert h.config()["invite_fail_rate_limit"] == 0


def test_ipv6_same_64_subnet_shares_rate_limit_bucket():
    h = Harness({
        "registration_mode": "invite",
        "invite_fail_rate_limit": 3,
        "reverse_proxy_enabled": True,
    })
    try:
        for i in range(3):
            res = h.post(
                "/auth/register",
                {"username": "v6user%d" % i, "password": "Passw0rd!x", "invite_code": "BADCODE%03d" % i},
                headers={"X-Forwarded-For": "2001:db8:abcd:1234::%x" % (i + 1)},
            )
            assert h.last_status == 400 and res["error"] == "INVALID_INVITE_CODE"
        blocked = h.post(
            "/auth/register",
            {"username": "v6user9", "password": "Passw0rd!x", "invite_code": "ZZZZZZZZZZ"},
            headers={"X-Forwarded-For": "2001:db8:abcd:1234::ffff"},
        )
        assert h.last_status == 429 and blocked["error"] == "RATE_LIMITED"
    finally:
        h.close()
