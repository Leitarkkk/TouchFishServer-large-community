"""Release gates: public schema compatibility, ordinary-user policy, message load."""
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier, Lock

from community_harness import Harness


# Reviewed allowlists, intentionally independent of config_utils / serializers.
INFO = set("""
    server_name port_api port_tcp ice_servers captcha captcha_provider captcha_site_key
    file_last_time media_features groups_limit single_group_max_people max_file_size
    max_avatar_size user_storage_quota max_user_storage_quota max_sticker_storage_quota
    default_join_targets max_message_length max_request_message_length min_search_length
    features min_group_name_length max_group_name_length max_sign_length
    max_introduction_length max_post_content_length min_username_length min_password_length
    max_sticker_packs_per_user max_stickers_per_pack daily_sticker_pack_creation_limit
    max_sticker_size email_activate legacy_auth_enabled transport_encryption_mode
    jwt_expires_seconds jwt_refresh_expires_seconds jwt_max_per_user jwt_signing_algorithm
    jwt_issuer jwt_jwks_uri jwt_jwks_enabled external_login_issuers external_auth_url
    platform_auth_enabled external_auth_providers allow_register registration_mode legal
    community default_asset_urls license
""".split())

INFO_OBJECTS = {
    "license": "version edition issuer features",
    "license.features": "ai_summary directory_listing theme_presets",
    "legal": "icp_number icp_url police_number police_url company_name privacy_url terms_url",
    "community": "mode group_create_policy groups_limit",
    "features": "chat forum sticker announcement presence tickets",
    "features.chat": "private_chat group_chat group_create friend_request read_receipt",
    "features.tickets": "report consult appeal",
    "default_asset_urls": "logo forum user group",
}
THEME_OBJECTS = {
    "brand": "app_name logo_url",
    "colors": "dark_primary dark_secondary dark_tertiary primary secondary tertiary",
    "motion": "lottie mode",
    "shape": "corner_radius",
    "typography": "font_family",
    "welcome": "background_image_url button_text description layout subtitle title",
}


def check_keys(payload, keys, objects):
    assert set(payload) == keys
    for path, fields in objects.items():
        obj = payload
        for component in path.split("."):
            obj = obj[component]
        assert set(obj) == set(fields.split()), path


def test_public_contracts_are_closed():
    sentinel = "not-public-fixture"
    h = Harness({"email_password": sentinel, "ai": {"api_key": sentinel},
                 "theme_updated_by": 17, "theme_updated_at": 1234,
                 "moderation": {"api_key": sentinel}})
    try:
        info = h.client.get("/info")
        theme = h.client.get("/client/theme")
        for response in (info, theme):
            assert response.status_code == 200
            assert sentinel not in response.get_data(as_text=True)
        check_keys(info.get_json(), INFO, INFO_OBJECTS)
        data = theme.get_json()
        assert set(data) == {"version", "theme"}
        check_keys(data["theme"], set(THEME_OBJECTS), THEME_OBJECTS)
    finally:
        h.close()


def test_regular_user_management_boundary():
    h = Harness({"group_create_policy": "admin_only"})
    try:
        uid, pwd = h.make_user("ordinary")
        for path, body in [
            ("/group/create_group", {"groupname": "management"}),
            ("/admin/invite_codes/create", {}),
            ("/admin/invite_codes/list", {}),
            ("/admin/invite_codes/revoke", {"id": 1}),
            ("/admin/ai/summary", {"gid": 1, "days": 7}),
            ("/admin/ai/summary/status", {"job_id": "unknown"}),
            ("/admin/health", {"days": 7}),
            ("/admin/reports/list", {}),
            ("/admin/reports/handle", {"report_id": 1, "action": "dismiss", "reason": "test"}),
            ("/admin/audit/export", {}),
            ("/auth/server_settings/update", {"group_create_policy": "everyone"}),
        ]:
            result = h.post(path, {"uid": uid, "password": pwd, **body})
            assert h.last_status == 403, (path, result)
            assert result["error"] == "PERMISSION_DENIED", path
        login = h.post("/auth/login", {"uid": uid, "password": pwd, "jwt": True})
        headers = {"Authorization": "Bearer " + login["token"]}
        for path in ("/admin/ai/summary/unknown", "/admin/health?days=7"):
            response = h.client.get(path, headers=headers)
            assert response.status_code == 403, path
            assert response.json["error"] == "PERMISSION_DENIED", path
        assert not h.reports.audit()[0]
        assert not h.invites.query("SELECT id FROM invite_codes")
        assert h.config()["group_create_policy"] == "admin_only"
    finally:
        h.close()


def test_concurrent_group_delivery_and_idempotent_retry():
    h = Harness()
    try:
        uid, pwd = h.make_user("load_sender")
        auth = {"uid": uid, "password": pwd}
        gid = h.post("/group/create_group", {**auth, "groupname": "load"})["gid"]
        delivered = []
        lock = Lock()

        def on_fanout(members, sender, notification):
            with lock:
                delivered.append(notification["mid"])

        h.contact.push_group_message = on_fanout
        workers = 12
        barrier = Barrier(workers, timeout=15)

        def send(index):
            client = h.app.test_client()
            barrier.wait()
            mids = []
            for number in range(4):
                ref = f"batch-{index}-{number}"
                data = {**auth, "recipient": f"G{gid}", "content": ref, "client_mid": ref}
                for attempt in range(2):
                    response = client.post("/message/send", json=data,
                                           headers={"X-TF-Plaintext": "1"})
                    ack = response.get_json(force=True)
                    assert response.status_code == 200 and ack["status"] == "sent", ack
                    if attempt:
                        assert ack["mid"] == mids[-1]
                    else:
                        mids.append(ack["mid"])
            return mids

        with ThreadPoolExecutor(max_workers=workers) as pool:
            mids = [mid for batch in pool.map(send, range(workers)) for mid in batch]
        assert len(set(mids)) == workers * 4
        assert sorted(delivered) == sorted(mids)
        assert sorted(h.messages.get_message(mid)["room_seq"] for mid in mids) == list(
            range(1, len(mids) + 1))
    finally:
        h.close()
