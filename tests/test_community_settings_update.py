import pytest

from community_harness import Harness


@pytest.fixture
def h():
    harness = Harness()
    yield harness
    harness.close()


def _update(h, uid, pwd, **body):
    return h.post("/auth/server_settings/update", {"uid": uid, "password": pwd, **body})


def test_root_can_update_community_settings(h):
    uid, pwd = h.make_user("root_user", stat="root")
    res = _update(h, uid, pwd, community_mode="single", group_create_policy="admin_only")
    assert "error" not in res
    cfg = h.config()
    assert cfg["community_mode"] == "single"
    assert cfg["group_create_policy"] == "admin_only"


@pytest.mark.parametrize("body", [
    {"community_mode": "bogus"},
    {"community_mode": 1},
    {"community_mode": ["multi"]},
    {"group_create_policy": "nobody"},
    {"group_create_policy": None},
    {"groups_limit": 0},
    {"groups_limit": 1.5},
    {"groups_limit": 10 ** 25},
])
def test_invalid_values_rejected_with_invalid_request(h, body):
    uid, pwd = h.make_user("root_user", stat="root")
    res = _update(h, uid, pwd, **body)
    assert res["error"] == "VALIDATION_INVALID_REQUEST" and h.last_status == 400
    assert "community_mode" not in h.config() and "group_create_policy" not in h.config()


@pytest.mark.parametrize("body", [
    {"min_password_length": 257},
    {"min_username_length": 21},
    {"min_group_name_length": 9, "max_group_name_length": 8},
    {"min_group_name_length": 51},
])
def test_length_settings_must_allow_at_least_one_valid_value(h, body):
    root = h.make_user("root_user", stat="root")
    before = h.config()
    res = _update(h, *root, community_mode="single", **body)
    assert res.get("error") == "VALIDATION_INVALID_REQUEST" and h.last_status == 400
    assert h.config() == before


def test_group_name_range_validated_against_saved_settings(h):
    root = h.make_user("root_user", stat="root")
    assert "error" not in _update(h, *root, min_group_name_length=6, max_group_name_length=6,
                                  min_username_length=20, min_password_length=256)
    res = _update(h, *root, max_group_name_length=5)
    assert res.get("error") == "VALIDATION_INVALID_REQUEST"
    assert h.config()["max_group_name_length"] == 6


def test_only_root_can_change(h):
    uid, pwd = h.make_user("admin_user", stat="admin")
    res = _update(h, uid, pwd, community_mode="single")
    assert res["error"] == "PERMISSION_DENIED" and h.last_status == 403
    uid2, pwd2 = h.make_user("plain_user", stat="user")
    res = _update(h, uid2, pwd2, group_create_policy="disabled")
    assert res["error"] == "PERMISSION_DENIED" and h.last_status == 403
    assert "community_mode" not in h.config()


def test_legacy_auth_brute_force_on_settings_is_rate_limited():
    h = Harness({"http_login_fail_rate_limit": 3})
    try:
        uid, _ = h.make_user("root_user", stat="root")
        for _ in range(3):
            res = _update(h, uid, "wrong-password", community_mode="single")
            assert res["error"] == "AUTH_FAILED" and h.last_status == 401
        blocked = _update(h, uid, "wrong-password", community_mode="single")
        assert blocked["error"] == "RATE_LIMITED" and h.last_status == 429
    finally:
        h.close()


