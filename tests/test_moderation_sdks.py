"""Install requirements-moderation.txt to exercise both SDKs. No network."""
import base64
import json

import pytest

import moderation


def test_aliyun_sdk_text_only(monkeypatch):
    client = pytest.importorskip("alibabacloud_green20220302.client")
    monkeypatch.setenv("ALIBABA_CLOUD_ACCESS_KEY_ID", "test")
    monkeypatch.setenv("ALIBABA_CLOUD_ACCESS_KEY_SECRET", "test")

    def local(self, params, request, runtime):
        assert params.action == "TextModerationPlus" and params.protocol == "HTTPS"
        assert request.body["Service"] == "chat_detection_pro"
        assert json.loads(request.body["ServiceParameters"]) == {"content": "示例"}
        assert runtime.connect_timeout == runtime.read_timeout == 2000
        return {"body": {"Code": 200, "Data": {"RiskLevel": "high"}}}

    monkeypatch.setattr(client.Client, "call_api", local)
    check = moderation.cloud_provider({"provider": "aliyun", "region": "cn-shanghai",
                                       "service": "chat_detection_pro"}, 2)
    assert check("示例") == "block"


def test_tencent_sdk_text_only(monkeypatch):
    client = pytest.importorskip("tencentcloud.tms.v20201229.tms_client")
    from tencentcloud.tms.v20201229.models import TextModerationResponse
    monkeypatch.setenv("TENCENTCLOUD_SECRET_ID", "test")
    monkeypatch.setenv("TENCENTCLOUD_SECRET_KEY", "test")

    def local(self, request):
        assert request.BizType == "chat"
        assert base64.b64decode(request.Content).decode() == "示例"
        assert request.User is None and request.DataId is None
        result = TextModerationResponse()
        result.Suggestion = "Review"
        return result

    monkeypatch.setattr(client.TmsClient, "TextModeration", local)
    check = moderation.cloud_provider({"provider": "tencent", "region": "ap-guangzhou",
                                       "biz_type": "chat"}, 2)
    assert check("示例") == "review"
