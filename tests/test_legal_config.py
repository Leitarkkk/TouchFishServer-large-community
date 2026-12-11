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


@pytest.mark.parametrize("field,value", [
    ("icp_number", "ICP备12345678号"), ("icp_number", "京ICP备123号"), ("icp_number", "京ICP备12345678"),
    ("icp_number", "abcICP备12345678号"), ("police_number", "京公网安备123号"),
    ("police_number", "公网安备11010502012345号"),
    ("icp_url", "javascript:alert(1)"), ("privacy_url", "ftp://example.com/x"),
    ("terms_url", "//example.com"), ("terms_url", "https://"), ("terms_url", "http://a b.com"),
    ("company_name", "x" * 201), ("company_name", 5), ("icp_number", None),
])
def test_invalid_values_rejected(field, value):
    with pytest.raises(ValueError):
        cu.validate_legal({field: value})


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
