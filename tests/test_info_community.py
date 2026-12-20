import pytest

from community_harness import Harness


@pytest.fixture
def h():
    harness = Harness()
    yield harness
    harness.close()


def _info(h):
    return h.client.get("/info").get_json()


def test_info_defaults_match_legacy_deployments(h):
    community = _info(h)["community"]
    assert community == {"mode": "multi", "group_create_policy": "everyone", "groups_limit": 30}


def test_info_reflects_updated_settings(h):
    h.config_path.write_text(
        '{"transport_encryption_mode":"optional","community_mode":"single",'
        '"group_create_policy":"disabled","groups_limit":5}', encoding="utf-8")
    community = _info(h)["community"]
    assert community == {"mode": "single", "group_create_policy": "disabled", "groups_limit": 5}


def test_invalid_stored_values_fall_back_to_defaults(h):
    h.config_path.write_text(
        '{"transport_encryption_mode":"optional","community_mode":"x","group_create_policy":7,"groups_limit":"bad"}',
        encoding="utf-8")
    community = _info(h)["community"]
    assert community == {"mode": "multi", "group_create_policy": "everyone", "groups_limit": 30}


def test_single_mode_publishes_effective_admin_only_policy(h):
    h.config_path.write_text(
        '{"transport_encryption_mode":"optional","community_mode":"single"}',
        encoding="utf-8")
    community = _info(h)["community"]
    assert community == {"mode": "single", "group_create_policy": "admin_only", "groups_limit": 30}


def test_feature_switch_overrides_policy_without_changing_configured_value(h):
    uid, pwd = h.make_user("root_user", stat="root")
    body = {"uid": uid, "password": pwd, "community_mode": "single",
            "group_create_policy": "everyone", "features": {"chat": {"group_create": False}}}
    settings = h.post("/auth/server_settings/update", body)
    assert settings["group_create_policy"] == "everyone"
    assert _info(h)["community"]["group_create_policy"] == "disabled"
    assert settings["community"]["group_create_policy"] == "disabled"
    body["features"]["chat"]["group_create"] = True
    assert h.post("/auth/server_settings/update", body)["community"]["group_create_policy"] == "admin_only"


def test_root_settings_response_contains_community(h):
    uid, pwd = h.make_user("root_user", stat="root")
    res = h.post("/auth/server_settings/update",
                 {"uid": uid, "password": pwd, "community_mode": "single", "group_create_policy": "admin_only"})
    assert res["community"]["mode"] == "single"
    assert res["community"]["group_create_policy"] == "admin_only"
    assert any(item["key"] == "community_mode" for item in res["settings_spec"])
