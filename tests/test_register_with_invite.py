import json
import threading
import time

import pytest

import invite_codes
from community_harness import Harness

SECRET = b"test-secret-01234567890123456789"


@pytest.fixture
def h():
    harness = Harness({"registration_mode": "invite"})
    yield harness
    harness.close()


@pytest.fixture
def root(h):
    return h.make_user("root_user", stat="root")


def _mint(h, root, **body):
    uid, pwd = root
    res = h.post("/admin/invite_codes/create", {"uid": uid, "password": pwd, **body})
    assert res["success"] is True, res
    return res


def _register(h, name, code=None, **extra):
    body = {"username": name, "password": "Passw0rd!x", **extra}
    if code is not None:
        body["invite_code"] = code
    return h.post("/auth/register", body)


def _ok(res):
    # 成功时沿用旧协议：返回 "<时间戳>True" 文本
    return isinstance(res, bytes) and res.endswith(b"True")


def _exists(h, name):
    return bool(h.users.username_query(name))


def _used(h, invite_id):
    return h.invites.get(invite_id)[7]


def test_invite_mode_requires_code(h):
    res = _register(h, "newbie1")
    assert res["error"] == "INVITE_CODE_REQUIRED" and h.last_status == 400
    res = _register(h, "newbie1", "   ")
    assert res["error"] == "INVITE_CODE_REQUIRED"
    assert not _exists(h, "newbie1")


def test_valid_code_registers_and_consumes_once(h, root):
    created = _mint(h, root)
    res = _register(h, "newbie1", created["code"])
    assert _ok(res) and _exists(h, "newbie1")
    assert _used(h, created["id"]) == 1
    again = _register(h, "newbie2", created["code"])
    assert again["error"] == "INVALID_INVITE_CODE" and not _exists(h, "newbie2")
    assert _used(h, created["id"]) == 1


def test_code_is_normalized_like_crockford(h, root):
    created = _mint(h, root)
    code = created["code"]
    messy = " {}-{}-{} ".format(code[:3].lower(), code[3:6].lower(), code[6:])
    assert _ok(_register(h, "newbie1", messy))
    assert _exists(h, "newbie1")


@pytest.mark.parametrize("kind", ["unknown", "revoked", "expired", "exhausted", "malformed", "wrong_type"])
def test_all_bad_codes_get_the_same_error(h, root, kind):
    created = _mint(h, root, max_uses=1)
    code = created["code"]
    if kind == "revoked":
        h.invites.revoke(created["id"])
    elif kind == "expired":
        h.invites.execute("UPDATE invite_codes SET expires_at = ? WHERE id = ?", (time.time() - 1, created["id"]))
    elif kind == "exhausted":
        h.invites.execute("UPDATE invite_codes SET used_count = 1 WHERE id = ?", (created["id"],))
    elif kind == "unknown":
        code = invite_codes.generate_code()
    elif kind == "malformed":
        code = "not-a-code"
    elif kind == "wrong_type":
        code = 12345
    res = _register(h, "newbie1", code)
    assert res["error"] == "INVALID_INVITE_CODE" and h.last_status == 400
    assert res["error_message"] == "Invite code is invalid"
    assert not _exists(h, "newbie1")


def test_failed_registration_rolls_back_redemption(h, root):
    h.make_user("taken_name")
    created = _mint(h, root, max_uses=2)
    # 用户名已存在 -> user_create 失败 -> 核销回滚
    assert not _ok(_register(h, "taken_name", created["code"]))
    assert _used(h, created["id"]) == 0
    # 密码不合规在核销之前就被拒绝，同样不消耗
    assert not _ok(h.post("/auth/register", {"username": "newbie1", "password": "", "invite_code": created["code"]}))
    assert _used(h, created["id"]) == 0 and not _exists(h, "newbie1")
    # 仍可正常使用
    assert _ok(_register(h, "newbie1", created["code"]))
    assert _used(h, created["id"]) == 1


def test_unexpected_error_after_redeem_rolls_back(h, root, monkeypatch):
    created = _mint(h, root)
    original_create = h.users.user_create
    state = {"created": False}

    def create_then_flag(*args, **kwargs):
        ok = original_create(*args, **kwargs)
        state["created"] = True
        return ok

    original_query = h.users.username_query

    def boom(name):
        if state["created"]:
            raise RuntimeError("boom")
        return original_query(name)

    monkeypatch.setattr(h.users, "user_create", create_then_flag)
    monkeypatch.setattr(h.users, "username_query", boom)
    _register(h, "newbie1", created["code"])
    assert _used(h, created["id"]) == 0
    assert h.users.query("SELECT 1 FROM users WHERE username = ?", ("newbie1",)) == []


def test_invalid_username_does_not_leak_code_validity_oracle(h, root):
    h.make_user("taken_name")
    created = _mint(h, root, max_uses=1)
    for bad_name in ("taken_name", "a" * 25, "bad space"):
        r_valid = _register(h, bad_name, created["code"])
        r_invalid = _register(h, bad_name, "ZZZZZZZZZZ")
        assert isinstance(r_valid, bytes) and r_valid.endswith(b"False")
        assert isinstance(r_invalid, bytes) and r_invalid.endswith(b"False")
    assert _used(h, created["id"]) == 0


def test_bound_group_defers_until_email_activation(monkeypatch):
    import register_tool
    captured = {}

    def fake_email_async(sender, port_api, email, pwd, cfg_lock, act_lock, *, uid, purpose):
        captured["uid"] = uid
        captured["code"] = register_tool.issue_email_code(
            port_api, email, act_lock, uid=uid, purpose=purpose
        )
        return True

    monkeypatch.setattr(register_tool, "email_code_async", fake_email_async)
    h = Harness({
        "registration_mode": "invite",
        "email_activate": "noreply@example.com",
        "email_password": "secret",
    })
    try:
        root = h.make_user("root_user", stat="root")
        gid = h.groups.create_group(root[0], "bound_act", "", "")
        created = _mint(h, root, bound_gid=gid)
        res = _register(h, "pending_u", created["code"], email="pending_u@example.com")
        assert _ok(res)
        uid = captured["uid"]
        # 激活前尚未入群
        members_before = {r[0] for r in h.groups.query("SELECT uid FROM group_members WHERE gid = ?", (gid,))}
        assert uid not in members_before
        # 错误激活码不入群
        bad_act = h.post("/auth/activate", {"uid": uid, "activate_code": 0})
        assert isinstance(bad_act, bytes) and bad_act.endswith(b"False")
        assert uid not in {r[0] for r in h.groups.query("SELECT uid FROM group_members WHERE gid = ?", (gid,))}
        # 正确激活后立即入群
        ok_act = h.post("/auth/activate", {"uid": uid, "activate_code": captured["code"]})
        assert _ok(ok_act)
        members_after = {r[0] for r in h.groups.query("SELECT uid FROM group_members WHERE gid = ?", (gid,))}
        assert uid in members_after
    finally:
        h.close()


def test_external_login_auto_create_requires_invite_code():
    import jwt as pyjwt
    from crypto import generate_rsa_keys
    pri_key, _pub_key, _pri_pem, pub_pem, _h = generate_rsa_keys()
    issuer = "https://ext.touchfish.test"
    h = Harness({
        "registration_mode": "invite",
        "jwt_external_issuers": [{
            "iss": issuer,
            "public_key_pem": pub_pem.decode("utf-8"),
            "allow_auto_create": True,
        }],
    })
    try:
        root = h.make_user("root_user", stat="root")
        gid = h.groups.create_group(root[0], "ext_bound", "", "")
        created = _mint(h, root, bound_gid=gid, max_uses=1)
        ext_token = pyjwt.encode(
            {"iss": issuer, "sub": "ext-user-1", "username": "ext_alice", "exp": int(time.time()) + 300},
            pri_key,
            algorithm="RS256",
        )
        # 未带邀请码 -> INVITE_CODE_REQUIRED
        r_missing = h.post("/auth/external/login", {"external_token": ext_token})
        assert r_missing["error"] == "INVITE_CODE_REQUIRED" and h.last_status == 400
        # 错误邀请码 -> INVALID_INVITE_CODE
        r_bad = h.post("/auth/external/login", {"external_token": ext_token, "invite_code": "ZZZZZZZZZZ"})
        assert r_bad["error"] == "INVALID_INVITE_CODE" and h.last_status == 400
        assert _used(h, created["id"]) == 0
        # 携带有效邀请码 -> 建号、绑定、自动加入 bound_gid
        r_ok = h.post("/auth/external/login", {"external_token": ext_token, "invite_code": created["code"]})
        assert "token" in r_ok and _used(h, created["id"]) == 1
        uid = h.users.get_identity_uid(issuer, "ext-user-1")
        assert uid in {r[0] for r in h.groups.query("SELECT uid FROM group_members WHERE gid = ?", (gid,))}
        # 已绑定账号再次外部登录无需邀请码
        r_relogin = h.post("/auth/external/login", {"external_token": ext_token})
        assert "token" in r_relogin
    finally:
        h.close()


def test_bound_group_auto_join(h, root):
    gid = h.groups.create_group(root[0], "bound", "", "")
    created = _mint(h, root, bound_gid=gid)
    assert _ok(_register(h, "newbie1", created["code"]))
    uid = h.users.username_query("newbie1")[0][0]
    rows = h.groups.query("SELECT uid FROM group_members WHERE gid = ?", (gid,))
    assert uid in {r[0] for r in rows}


def test_open_mode_ignores_codes():
    h = Harness()  # 默认 open
    try:
        assert _ok(_register(h, "newbie1"))
        assert _ok(_register(h, "newbie2", "garbage"))
        assert _exists(h, "newbie1") and _exists(h, "newbie2")
    finally:
        h.close()


def test_register_disabled_wins_over_invite(h, root):
    h.config_path.write_text(json.dumps({**h.config(), "allow_register": False}), encoding="utf-8")
    created = _mint(h, root)
    assert _register(h, "newbie1", created["code"])["error"] == "REGISTER_DISABLED"
    assert _used(h, created["id"]) == 0


def test_redeem_is_atomic_under_thread_contention(h, root):
    created = _mint(h, root, max_uses=3)
    digest = invite_codes.hash_code(SECRET, created["code"])
    results = []
    barrier = threading.Barrier(20)

    def worker():
        barrier.wait()
        results.append(h.invites.redeem(digest, time.time()) is not None)

    threads = [threading.Thread(target=worker) for _ in range(20)]
    [t.start() for t in threads]
    [t.join() for t in threads]
    assert sum(results) == 3
    assert _used(h, created["id"]) == 3
