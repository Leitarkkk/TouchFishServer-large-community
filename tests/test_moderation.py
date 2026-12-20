from concurrent.futures import ThreadPoolExecutor
from threading import Event
import time

import pytest

from community_harness import Harness


@pytest.fixture
def h():
    harness = Harness()
    try:
        yield harness
    finally:
        harness.close()


def test_only_new_plain_messages_enter_durable_outbox(h):
    store = h.messages
    store.add_message(1, 2, "disabled")
    store.enable_moderation()
    store.add_message(1, 2, "file", content_type="file")
    first = store.add_message(1, 2, "first", client_mid="test1")
    assert store.add_message(1, 2, "first", client_mid="test1")["duplicate"]
    with ThreadPoolExecutor(max_workers=6) as pool:
        others = list(pool.map(lambda i: store.add_message(1, 0, str(i), group_id=4), range(20)))
    expected = sorted(m["mid"] for m in [first, *others])
    store.close_all()
    with type(store)(store.path, store.api_pt) as reopened:
        assert [r[0] for r in reopened.query("SELECT mid FROM moderation_outbox ORDER BY mid")] == expected


def test_async_timeout_error_and_risk_are_visible_in_admin_queue_only(h):
    import moderation
    from test_realtime_regressions import make_channel

    admin, pwd = h.make_user("manager", stat="admin")
    sender, password = h.make_user("sender")
    h.users.ensure_friend(sender, admin)
    channel = make_channel(h.users, h.messages)
    started, release = Event(), Event()
    calls = []

    def provider(text):
        calls.append(text)
        if text == "slow":
            started.set()
            release.wait(10)
            return "pass"
        if text == "error":
            raise RuntimeError("private provider detail")
        return text

    worker = moderation.start(h.messages, h.reports, {"enabled": True, "timeout_seconds": 0.2},
                              provider=provider)
    try:
        with ThreadPoolExecutor(max_workers=1) as pool:
            sending = pool.submit(h.post, "/message/send", {
                "uid": sender, "password": password, "recipient": f"U{admin}",
                "content": "slow", "client_mid": "http-check",
            })
            assert started.wait(4)
            sent = sending.result(timeout=1)
            assert sent["status"] == "sent" and h.messages.get_message(sent["mid"])["content"] == "slow"
            ack = pool.submit(channel._process_plain_message_sync, sender, {
                "client_mid": "ws-check", "content": {"send_to": f"U{admin}", "plain": "pass"},
            }).result(timeout=1)
            assert ack["action"] == "deliver_private" and not release.is_set()
        for text in ("review", "block", "error", "unexpected"):
            h.messages.add_message(sender, admin, text)
        deadline = time.monotonic() + 6
        while h.messages.query("SELECT mid FROM moderation_outbox") and time.monotonic() < deadline:
            time.sleep(0.02)
        assert not h.messages.query("SELECT mid FROM moderation_outbox")
        items = h.post("/admin/reports/list", {"uid": admin, "password": pwd})["reports"]
        assert [r["reason"] for r in items[::-1]] == ["timeout", "review", "block", "error", "error"]
        assert all(r["status"] == "pending" and r["target_uid"] == sender
                   and r["source"] == "moderation" and r["reporter_uid"] is None for r in items)
        assert "private provider detail" not in repr(items)
        assert not h.post("/report/list", {"uid": sender, "password": password})["reports"]
        assert calls == ["slow", "pass", "review", "block", "error", "unexpected"]
    finally:
        release.set()
        worker.close()


def test_moderation_default_off_bad_config_is_manual_and_replay_deduplicates(h):
    import moderation

    for cfg in (None, {}, {"enabled": "true"}, {"enabled": False}):
        assert moderation.start(h.messages, h.reports, cfg) is None
    worker = moderation.start(h.messages, h.reports, {"enabled": True, "provider": "unknown"})
    try:
        mid = h.messages.add_message(1, 2, "configuration fallback")["mid"]
        deadline = time.monotonic() + 5
        while h.messages.query("SELECT mid FROM moderation_outbox") and time.monotonic() < deadline:
            time.sleep(0.02)
        h.reports.queue_review(mid, 1, "review")
        assert h.reports.query("SELECT reason FROM reports") == [("configuration",)]
    finally:
        worker.close()


def test_cloud_requires_separate_consent_and_bad_sdk_configuration_is_manual(h, monkeypatch):
    import moderation

    calls = []

    def local_factory(config, timeout):
        calls.append(config["provider"])
        raise ValueError("credential unavailable")

    monkeypatch.setattr(moderation, "cloud_provider", local_factory)
    for consent in (False, "true", True):
        worker = moderation.start(h.messages, h.reports, {
            "enabled": True, "provider": "tencent", "send_text_to_cloud": consent,
        })
        try:
            assert worker.provider is None
        finally:
            worker.close()
    assert calls == ["tencent"]
