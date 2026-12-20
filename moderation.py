"""Opt-in, post-commit text checks. Only humans can delete or punish."""
import base64
import json
import logging
import os
import re
import threading


class _Worker:
    def __init__(self, messages, reports, provider, timeout):
        self.messages = messages
        self.reports = reports
        self.provider = provider
        self.timeout = timeout
        self._stop = threading.Event()
        self._slots = threading.BoundedSemaphore(2)
        self._thread = threading.Thread(target=self._run, name="tf-moderation", daemon=True)
        self._thread.start()

    def close(self):
        self._stop.set()
        self._thread.join(self.timeout + 2)

    def _check(self, text):
        # SDK socket timeouts are not a wall clock deadline (e.g. DNS). A
        # stuck call keeps its slot; we never build an unbounded executor queue.
        if self.provider is None:
            return "configuration"
        if not self._slots.acquire(blocking=False):
            return "overload"
        done = threading.Event()
        result = "error"

        def invoke():
            nonlocal result
            try:
                verdict = self.provider(text)
                if verdict in ("pass", "review", "block"):
                    result = verdict
            except TimeoutError:
                result = "timeout"
            except Exception:
                # SDK exception strings may include request text or credentials.
                result = "error"
            finally:
                self._slots.release()
                done.set()

        threading.Thread(target=invoke, name="tf-text-check", daemon=True).start()
        return result if done.wait(self.timeout) else "timeout"

    def _run(self):
        while not self._stop.is_set():
            try:
                jobs = self.messages.query("SELECT mid FROM moderation_outbox ORDER BY mid LIMIT 32")
                if not jobs:
                    self._stop.wait(0.25)
                for (mid,) in jobs:
                    if self._stop.is_set():
                        return
                    message = self.messages.get_message(mid)
                    if message and not message["deleted"]:
                        result = self._check(message["content"])
                        if result != "pass":
                            self.reports.queue_review(mid, message["sender_uid"], result)
                    self.messages.execute("DELETE FROM moderation_outbox WHERE mid = ?", (mid,))
            except Exception:
                logging.error("Unable to process moderation outbox; retrying")
                self._stop.wait(2)


def start(messages, reports, config, *, provider=None):
    if not isinstance(config, dict) or config.get("enabled") is not True:
        return None
    timeout = config.get("timeout_seconds", 3)
    if type(timeout) not in (int, float) or not 0.1 <= timeout <= 30:
        timeout, provider = 3, None
    elif provider is None and config.get("send_text_to_cloud") is True:
        try:
            provider = cloud_provider(config, timeout)
        except Exception:
            # Missing credentials/SDK, invalid settings: stay available and
            # send every new item to manual review, never log the exception.
            provider = None
    if provider is None:
        logging.warning("Cloud moderation unavailable; routing messages to manual review")
    messages.enable_moderation()
    return _Worker(messages, reports, provider, timeout)


def _credential(name):
    value = os.environ[name]
    if not value.strip():
        raise ValueError("empty credential")
    return value


def cloud_provider(config, timeout):
    """Load only the selected official SDK. No caller-selected endpoint."""
    region = config["region"]
    if not re.fullmatch(r"[a-z][a-z0-9-]{1,48}", region):
        raise ValueError("invalid region")
    if config["provider"] == "aliyun":
        from alibabacloud_green20220302 import client, models
        from alibabacloud_tea_openapi.utils_models import Config
        from darabonba.runtime import RuntimeOptions

        service = config["service"]
        if not isinstance(service, str) or not service.strip():
            raise ValueError("missing service")
        api = client.Client(Config(
            access_key_id=_credential("ALIBABA_CLOUD_ACCESS_KEY_ID"),
            access_key_secret=_credential("ALIBABA_CLOUD_ACCESS_KEY_SECRET"),
            region_id=region,
        ))

        def aliyun(text):
            request = models.TextModerationPlusRequest(
                service=service, service_parameters=json.dumps({"content": text}, ensure_ascii=False))
            runtime = RuntimeOptions(autoretry=False, connect_timeout=int(timeout * 1000),
                                     read_timeout=int(timeout * 1000))
            body = api.text_moderation_plus_with_options(request, runtime).body
            if body.code != 200 or not body.data:
                return "error"
            return {"none": "pass", "low": "review", "medium": "review",
                    "high": "block"}.get(body.data.risk_level, "error")

        return aliyun
    if config["provider"] == "tencent":
        from tencentcloud.common.credential import Credential
        from tencentcloud.common.profile.client_profile import ClientProfile
        from tencentcloud.common.profile.http_profile import HttpProfile
        from tencentcloud.tms.v20201229.models import TextModerationRequest
        from tencentcloud.tms.v20201229.tms_client import TmsClient

        credentials = Credential(_credential("TENCENTCLOUD_SECRET_ID"),
                                 _credential("TENCENTCLOUD_SECRET_KEY"))
        profile = ClientProfile(httpProfile=HttpProfile(reqTimeout=timeout))
        api = TmsClient(credentials, region, profile)

        def tencent(text):
            request = TextModerationRequest()
            request.Content = base64.b64encode(text.encode("utf-8")).decode("ascii")
            if config.get("biz_type"):
                request.BizType = config["biz_type"]
            return {"Pass": "pass", "Review": "review", "Block": "block"}.get(
                api.TextModeration(request).Suggestion, "error")

        return tencent
    raise ValueError("unknown moderation provider")
