import json

import pytest

from community_harness import Harness


@pytest.fixture
def h():
    harness = Harness()
    yield harness
    harness.close()


def _set(h, **cfg):
    current = h.config()
    current.update(cfg)
    h.config_path.write_text(json.dumps(current), encoding="utf-8")


def _create(h, uid, pwd, name="my group"):
    return h.post("/group/create_group", {"uid": uid, "password": pwd, "groupname": name})


def test_default_policy_everyone_allows_regular_user(h):
    uid, pwd = h.make_user("plain_user")
    res = _create(h, uid, pwd)
    assert "gid" in res and h.last_status == 200


@pytest.mark.parametrize("stored", ["bad", 0, False])
def test_group_creation_enforces_same_fallback_as_info(h, stored):
    _set(h, groups_limit=stored)
    uid, pwd = h.make_user("plain_user")
    limit = h.client.get("/info").get_json()["community"]["groups_limit"]
    assert limit == 30
    assert "gid" in _create(h, uid, pwd)
    for i in range(1, limit):
        assert h.groups.create_group(uid, "group%d" % i, "", "")
    assert not h.groups.create_group(uid, "over limit", "", "")


def test_disabled_rejects_everyone_including_root(h):
    _set(h, group_create_policy="disabled")
    for name, stat in (("plain_user", "user"), ("admin_user", "admin"), ("root_user", "root")):
        uid, pwd = h.make_user(name, stat=stat)
        res = _create(h, uid, pwd)
        assert res["error"] == "GROUP_CREATE_DISABLED" and h.last_status == 403


def test_admin_only_rejects_regular_users_but_allows_admin_and_root(h):
    _set(h, group_create_policy="admin_only")
    uid, pwd = h.make_user("plain_user")
    res = _create(h, uid, pwd)
    assert res["error"] == "PERMISSION_DENIED" and h.last_status == 403
    for name, stat in (("admin_user", "admin"), ("root_user", "root")):
        uid, pwd = h.make_user(name, stat=stat)
        assert "gid" in _create(h, uid, pwd, name + " grp")


def test_single_mode_behaves_as_admin_only(h):
    _set(h, community_mode="single")
    uid, pwd = h.make_user("plain_user")
    assert _create(h, uid, pwd)["error"] == "PERMISSION_DENIED"
    uid2, pwd2 = h.make_user("admin_user", stat="admin")
    assert "gid" in _create(h, uid2, pwd2)


def test_single_mode_still_honors_disabled(h):
    _set(h, community_mode="single", group_create_policy="disabled")
    uid, pwd = h.make_user("admin_user", stat="admin")
    assert _create(h, uid, pwd)["error"] == "GROUP_CREATE_DISABLED"


def test_feature_flag_still_applies_globally(h):
    _set(h, features={"chat": {"group_create": False}})
    uid, pwd = h.make_user("root_user", stat="root")
    res = _create(h, uid, pwd)
    assert res["error"] == "FEATURE_DISABLED_CHAT_GROUP_CREATE" and h.last_status == 403
    assert res["error_message"] == "Creating groups is disabled on this server"


def test_create_group_strips_padding_and_validates_text_fields(h):
    uid, pwd = h.make_user("plain_user")
    res = _create(h, uid, pwd, name=" " * 200 + "trimmed" + " " * 200)
    assert "gid" in res
    stored_name = h.groups.query_gid(res["gid"])[0][2]
    assert stored_name == "trimmed"
    bad_type = h.post("/group/create_group", {"uid": uid, "password": pwd, "groupname": "ok", "introduction": ["x"]})
    assert bad_type["error"] == "VALIDATION_INVALID_REQUEST" and h.last_status == 400
    bad_len = h.post("/group/create_group", {"uid": uid, "password": pwd, "groupname": "ok", "introduction": "x" * 501})
    assert bad_len["error"] == "VALIDATION_INVALID_REQUEST" and h.last_status == 400
