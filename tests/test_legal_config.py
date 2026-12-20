import pytest

import config_utils as cu
from community_harness import Harness

VALID = {
    "icp_number": "京ICP备12345678号-1",
    "icp_url": "https://beian.miit.gov.cn/",
    "police_number": "京公网安备11010502012345号",
    "police_url": "http://www.beian.gov.cn/portal/registerSystemInfo?recordcode=11010502012345",
    "company_name": "示例科技有限公司",
    "privacy_url": "https://example.com/privacy",
    "terms_url": "https://example.com/terms",
}


def test_defaults_are_empty_and_nothing_preset():
    assert cu.default_legal() == {k: "" for k in cu.LEGAL_FIELDS}
    assert cu.normalize_legal(None) == cu.default_legal()
    assert cu.normalize_legal({"icp_number": 5, "company_name": "x"})["icp_number"] == ""


def test_valid_values_accepted_and_merged():
    assert cu.validate_legal(VALID) == VALID
    merged = cu.validate_legal({"company_name": "新名字"}, VALID)
    assert merged["company_name"] == "新名字" and merged["icp_number"] == VALID["icp_number"]
    cleared = cu.validate_legal({"icp_number": ""}, VALID)
    assert cleared["icp_number"] == ""
    spaced_police = cu.validate_legal({"police_number": "京公网安备 11010502012345号"})
    assert spaced_police["police_number"] == "京公网安备 11010502012345号"
    alpha_icp = cu.validate_legal({"icp_number": "京ICP备2023012345号-2A"})
    assert alpha_icp["icp_number"] == "京ICP备2023012345号-2A"


@pytest.mark.parametrize("field,value", [
    ("icp_number", "ICP备12345678号"), ("icp_number", "京ICP备123号"), ("icp_number", "京ICP备12345678"),
    ("icp_number", "abcICP备12345678号"), ("icp_number", "京ICP备１２３４５６７８号"),
    ("police_number", "京公网安备123号"), ("police_number", "京公网安备１１０１０５０２０１２３４５号"),
    ("police_number", "公网安备11010502012345号"),
    ("icp_url", "javascript:alert(1)"), ("privacy_url", "ftp://example.com/x"),
    ("terms_url", "//example.com"), ("terms_url", "https://"), ("terms_url", "http://a b.com"),
    ("terms_url", 'https://example.com/"onload="alert(1)'),
    ("terms_url", "http://@"), ("terms_url", "https://<script>"),
    ("terms_url", "http://example.com:99999"),
    ("company_name", "x" * 201), ("company_name", 5), ("icp_number", None),
    ("company_name", "<script>alert(1)</script>"), ("company_name", "bad\x00name"),
])
def test_invalid_values_rejected(field, value):
    with pytest.raises(ValueError):
        cu.validate_legal({field: value})


@pytest.mark.parametrize("authority", ["operator@example.org", "@example.org"])
def test_public_legal_links_never_include_userinfo(authority):
    value = {"privacy_url": "https://" + authority + "/privacy"}
    with pytest.raises(ValueError):
        cu.validate_legal(value)
    assert cu.normalize_legal(value)["privacy_url"] == ""


def test_normalize_legal_scrubs_tampered_config_values():
    tampered = {
        "icp_number": "bad-icp",
        "privacy_url": "javascript:alert(1)",
        "terms_url": 'https://example.com/"onclick="alert(1)',
        "company_name": "合法公司名称",
    }
    cleaned = cu.normalize_legal(tampered)
    assert cleaned["icp_number"] == ""
    assert cleaned["privacy_url"] == ""
    assert cleaned["terms_url"] == ""
    assert cleaned["company_name"] == "合法公司名称"


@pytest.mark.parametrize("field, value", [
    ("company_name", "bad\ud800name"),
    ("terms_url", "https://example.org/\udcff"),
])
def test_invalid_unicode_cannot_break_public_info(field, value):
    h = Harness({"legal": {field: value, "icp_number": VALID["icp_number"]}})
    try:
        response = h.client.get("/info")
        assert response.status_code == 200
        legal = response.get_json()["legal"]
        assert legal[field] == "" and legal["icp_number"] == VALID["icp_number"]
        with pytest.raises(ValueError):
            cu.validate_legal({field: value})
    finally:
        h.close()


def test_unknown_field_and_non_object_rejected():
    with pytest.raises(ValueError):
        cu.validate_legal({"hack": "x"})
    with pytest.raises(ValueError):
        cu.validate_legal(["icp_number"])


def test_api_roundtrip_and_info_exposure():
    h = Harness()
    try:
        assert h.client.get("/info").get_json()["legal"] == cu.default_legal()
        root = h.make_user("root_user", stat="root")
        res = h.post("/auth/server_settings/update", {"uid": root[0], "password": root[1], "legal": VALID})
        assert res["legal"] == VALID
        assert h.config()["legal"] == VALID
        bad = h.post("/auth/server_settings/update",
                     {"uid": root[0], "password": root[1], "legal": {"icp_number": "bad"}})
        assert bad["error"] == "VALIDATION_INVALID_REQUEST" and h.last_status == 400
        assert h.config()["legal"] == VALID
        user = h.make_user("plain_user")
        denied = h.post("/auth/server_settings/update", {"uid": user[0], "password": user[1], "legal": VALID})
        assert denied["error"] == "PERMISSION_DENIED"
    finally:
        h.close()
