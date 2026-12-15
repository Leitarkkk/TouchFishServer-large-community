import config_utils


def _spec(key):
    return next(item for item in config_utils.SETTINGS_SPEC if item["key"] == key)


def test_community_settings_spec_defaults_match_legacy_behavior():
    mode = _spec("community_mode")
    policy = _spec("group_create_policy")
    assert mode["type"] == "enum" and mode["default"] == "multi"
    assert mode["options"] == ["multi", "single"]
    assert policy["type"] == "enum" and policy["default"] == "everyone"
    assert policy["options"] == ["everyone", "admin_only", "disabled"]


def test_missing_or_invalid_values_fall_back_to_defaults():
    assert config_utils.normalize_community_mode(None) == "multi"
    assert config_utils.normalize_community_mode("bogus") == "multi"
    assert config_utils.normalize_group_create_policy(None) == "everyone"
    assert config_utils.normalize_group_create_policy("bogus") == "everyone"
    assert config_utils.effective_group_create_policy({}) == "everyone"
    assert config_utils.effective_group_create_policy(None) == "everyone"
    assert config_utils.normalize_groups_limit(None) == 30
    assert config_utils.normalize_groups_limit("30") == 30
    assert config_utils.normalize_groups_limit(True) == 30
    assert config_utils.normalize_groups_limit(0) == 30
    assert config_utils.normalize_groups_limit(-1) == -1
    assert config_utils.normalize_groups_limit(15) == 15


def test_settings_spec_snapshot_is_isolated():
    snap = config_utils.get_settings_spec()
    mode = next(item for item in snap if item["key"] == "community_mode")
    mode["options"].append("hacked")
    assert _spec("community_mode")["options"] == ["multi", "single"]


def test_single_mode_enforces_admin_only_unless_disabled():
    assert config_utils.effective_group_create_policy({"community_mode": "single"}) == "admin_only"
    assert config_utils.effective_group_create_policy(
        {"community_mode": "single", "group_create_policy": "disabled"}
    ) == "disabled"
    assert config_utils.effective_group_create_policy(
        {"community_mode": "multi", "group_create_policy": "admin_only"}
    ) == "admin_only"
