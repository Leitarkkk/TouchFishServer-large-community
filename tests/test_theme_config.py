import copy
import hashlib
import json
import sys
from concurrent.futures import ThreadPoolExecutor

import pytest

import config_utils as cu
import web
from community_harness import Harness


def _make_lottie(layers=None):
    return {
        "v": "5.7.4",
        "fr": 30,
        "ip": 0,
        "op": 60,
        "w": 200,
        "h": 200,
        "nm": "welcome",
        "ddd": 0,
        "assets": [],
        "layers": layers if layers is not None else [
            {"ddd": 0, "ind": 1, "ty": 4, "nm": "shape", "ks": {}}
        ],
    }


@pytest.fixture
def h():
    harness = Harness()
    yield harness
    harness.close()


def _root(h):
    return h.make_user("root_user", stat="root")


def _update_theme(h, uid, pwd, theme):
    return h.post(
        "/auth/server_settings/update",
        {"uid": uid, "password": pwd, "theme": theme},
    )


# ---- TF-029 配置模型与默认值 ----

def test_default_theme_has_all_sections():
    theme = cu.default_theme()
    assert set(theme) == {"brand", "welcome", "colors", "shape", "typography", "motion"}
    assert theme["welcome"]["layout"] == "hero"
    assert theme["shape"]["corner_radius"] == 20
    assert theme["motion"] == {"mode": "full", "lottie": None}
    for key in cu.THEME_KEYS["colors"]:
        assert cu.THEME_COLOR_RE.match(theme["colors"][key])


def test_normalize_fills_missing_fields_with_defaults():
    merged = cu.normalize_theme({"brand": {"app_name": "Fish"}, "welcome": {"layout": "minimal"}})
    assert merged["brand"]["app_name"] == "Fish"
    assert merged["brand"]["logo_url"] == ""
    assert merged["welcome"]["layout"] == "minimal"
    assert merged["welcome"]["title"] == ""
    assert merged["colors"] == cu.default_theme()["colors"]
    assert merged["motion"] == cu.default_theme()["motion"]


def test_validate_theme_merges_partial_updates():
    first = cu.validate_theme({"welcome": {"layout": "split", "title": "Hi"}})
    second = cu.validate_theme({"welcome": {"subtitle": "Sub"}}, first)
    assert second["welcome"]["layout"] == "split"
    assert second["welcome"]["title"] == "Hi"
    assert second["welcome"]["subtitle"] == "Sub"
    assert second["colors"] == cu.default_theme()["colors"]


@pytest.mark.parametrize("raw,field", [
    ({"brand": "nope"}, "brand"),
    ({"brand": {"app_name": 5}}, "brand.app_name"),
    ({"welcome": {"layout": "grid"}}, "welcome.layout"),
    ({"welcome": {"title": 1}}, "welcome.title"),
    ({"colors": {"primary": 123}}, "colors.primary"),
    ({"shape": {"corner_radius": "20"}}, "shape.corner_radius"),
    ({"typography": {"font_family": []}}, "typography.font_family"),
    ({"motion": {"mode": "fast"}}, "motion.mode"),
    ({"motion": {"lottie": "file.json"}}, "motion.lottie"),
])
def test_invalid_types_rejected_with_field(raw, field):
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme(raw)
    assert exc.value.field == field


def test_unknown_fields_rejected_with_field():
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme({"unknown": {}})
    assert exc.value.field == "unknown"
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme({"welcome": {"bogus": "x"}})
    assert exc.value.field == "welcome.bogus"
    with pytest.raises(cu.ThemeValidationError):
        cu.validate_theme(["theme"])


# ---- TF-031 字段合法性校验 ----

@pytest.mark.parametrize("value", ["red", "#FFF", "#GGGGGG", "6750A4", "#6750A44", 5, None])
def test_invalid_colors_rejected(value):
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme({"colors": {"primary": value}})
    assert exc.value.field == "colors.primary"


@pytest.mark.parametrize("value", [-1, 41, 1.5, True, "20", None])
def test_invalid_radius_rejected(value):
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme({"shape": {"corner_radius": value}})
    assert exc.value.field == "shape.corner_radius"


def test_radius_bounds_accepted():
    assert cu.validate_theme({"shape": {"corner_radius": 0}})["shape"]["corner_radius"] == 0
    assert cu.validate_theme({"shape": {"corner_radius": 40}})["shape"]["corner_radius"] == 40


@pytest.mark.parametrize("raw,field", [
    ({"brand": {"app_name": "x" * 41}}, "brand.app_name"),
    ({"welcome": {"title": "x" * 81}}, "welcome.title"),
    ({"welcome": {"subtitle": "x" * 161}}, "welcome.subtitle"),
    ({"welcome": {"description": "x" * 601}}, "welcome.description"),
    ({"welcome": {"button_text": "x" * 33}}, "welcome.button_text"),
    ({"typography": {"font_family": "x" * 65}}, "typography.font_family"),
    ({"welcome": {"title": "bad\x00title"}}, "welcome.title"),
])
def test_text_length_and_control_chars_rejected(raw, field):
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme(raw)
    assert exc.value.field == field


@pytest.mark.parametrize("url", [
    "javascript:alert(1)", "data:text/html,<script>", "ftp://example.com/a.png",
    "//evil.example/a.png", "file:///etc/passwd", "/../secret", "https://",
    "http://a b.com", "https://example.com/\"onload=\"x",
    "https://user@evil.example/x", "https://user:pass@evil.example/x",
])
def test_unsafe_urls_rejected(url):
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme({"welcome": {"background_image_url": url}})
    assert exc.value.field == "welcome.background_image_url"
    with pytest.raises(cu.ThemeValidationError):
        cu.validate_theme({"brand": {"logo_url": url}})


def test_safe_urls_accepted():
    for url in [
        "", "https://cdn.example.com/bg.png", "http://127.0.0.1:8000/file/get_file/abc",
        "/file/get_file/abc", "/avatar/get_logo",
    ]:
        assert cu.validate_theme({"welcome": {"background_image_url": url}})["welcome"]["background_image_url"] == url


def test_multiline_description_normalizes_crlf_and_cr():
    theme = cu.validate_theme({"welcome": {"description": "line1\r\nline2\rline3"}})
    assert theme["welcome"]["description"] == "line1\nline2\nline3"
    # 单行字段仍然拒绝回车等控制字符
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme({"welcome": {"title": "bad\rtitle"}})
    assert exc.value.field == "welcome.title"


def test_lottie_valid_accepted_and_cleared():
    lottie = _make_lottie()
    theme = cu.validate_theme({"motion": {"lottie": lottie, "mode": "reduce"}})
    assert theme["motion"]["lottie"] == lottie
    assert theme["motion"]["mode"] == "reduce"
    cleared = cu.validate_theme({"motion": {"lottie": None}}, theme)
    assert cleared["motion"]["lottie"] is None


@pytest.mark.parametrize("lottie,field", [
    ({"v": "1"}, "motion.lottie.fr"),
    ({"v": "", "fr": 30, "ip": 0, "op": 60, "w": 10, "h": 10, "layers": [{}]}, "motion.lottie.v"),
    ({"v": "1", "fr": 0, "ip": 0, "op": 60, "w": 10, "h": 10, "layers": [{}]}, "motion.lottie"),
    ({"v": "1", "fr": 30, "ip": 0, "op": 0, "w": 10, "h": 10, "layers": [{}]}, "motion.lottie.op"),
    ({"v": "1", "fr": 30, "ip": 0, "op": 60, "w": 10, "h": 10, "layers": []}, "motion.lottie.layers"),
    ({"v": "1", "fr": 30, "ip": 0, "op": 60, "w": 10, "h": 10, "layers": ["x"]}, "motion.lottie.layers[0]"),
    ({"v": "1", "fr": True, "ip": 0, "op": 60, "w": 10, "h": 10, "layers": [{}]}, "motion.lottie.fr"),
    ({"v": "1", "fr": float("nan"), "ip": 0, "op": 60, "w": 10, "h": 10, "layers": [{}]}, "motion.lottie.fr"),
])
def test_invalid_lottie_structure_rejected(lottie, field):
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme({"motion": {"lottie": lottie}})
    assert exc.value.field == field


def test_lottie_external_resource_references_rejected():
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme({"motion": {"lottie": _make_lottie([
            {"ty": 2, "refId": "img", "u": "https://evil.example/images/", "p": "a.png"}
        ])}})
    assert exc.value.field.startswith("motion.lottie")

    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme({"motion": {"lottie": _make_lottie([
            {"ty": 2, "nm": "https://evil.example/x.json"}
        ])}})
    assert "external resources" in str(exc.value)

    with pytest.raises(cu.ThemeValidationError):
        cu.validate_theme({"motion": {"lottie": _make_lottie([
            {"ty": 2, "p": "../secret.png"}
        ])}})


@pytest.mark.parametrize("asset", [
    # Bodymovin 默认导出：目录 + 文件名
    {"id": "img", "u": "images/", "p": "img_0.png", "e": 0},
    # 无目录的裸文件名同样指向外部文件
    {"id": "img", "u": "", "p": "img_0.png"},
    {"id": "img", "u": "", "p": "file:///etc/passwd"},
    # SVG data URI 可再引用外部资源，不放行
    {"id": "img", "u": "", "p": "data:image/svg+xml;base64,PHN2Zz4=", "e": 1},
    # 空的内嵌图片没有意义，也不应被接受
    {"id": "img", "u": "", "p": "data:image/png;base64,", "e": 1},
])
def test_lottie_non_embedded_assets_rejected(asset):
    lottie = _make_lottie([{"ty": 2, "refId": "img"}])
    lottie["assets"] = [asset]
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme({"motion": {"lottie": lottie}})
    assert exc.value.field.startswith("motion.lottie.assets[0]")


def test_lottie_embedded_raster_image_allowed():
    lottie = _make_lottie([{"ty": 2, "refId": "img"}])
    lottie["assets"] = [{
        "id": "img", "w": 1, "h": 1, "u": "", "e": 1,
        "p": "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==",
    }]
    merged = cu.validate_theme({"motion": {"lottie": lottie}})
    assert merged["motion"]["lottie"]["assets"][0]["e"] == 1


def test_lottie_over_512kb_rejected():
    big = _make_lottie([{"ty": 4, "nm": "x" * 600000}])
    with pytest.raises(cu.ThemeValidationError) as exc:
        cu.validate_theme({"motion": {"lottie": big}})
    assert exc.value.field == "motion.lottie"


def test_normalize_theme_scrubs_tampered_values():
    tampered = {
        "brand": {"app_name": "ok", "logo_url": "javascript:alert(1)"},
        "welcome": {"layout": "bogus", "title": 5},
        "colors": {"primary": "blue", "secondary": "#123456"},
        "shape": {"corner_radius": 999},
        "motion": {"mode": "warp", "lottie": {"v": "1"}},
    }
    cleaned = cu.normalize_theme(tampered)
    assert cleaned["brand"]["app_name"] == "ok"
    assert cleaned["brand"]["logo_url"] == ""
    assert cleaned["welcome"]["layout"] == "hero"
    assert cleaned["welcome"]["title"] == ""
    assert cleaned["colors"]["primary"] == cu.default_theme()["colors"]["primary"]
    assert cleaned["colors"]["secondary"] == "#123456"
    assert cleaned["shape"]["corner_radius"] == 20
    assert cleaned["motion"] == {"mode": "full", "lottie": None}
    assert cu.normalize_theme(None) == cu.default_theme()
    assert cu.normalize_theme({"welcome": "x"}) == cu.default_theme()


# ---- TF-030 GET /client/theme 与版本协商 ----

def test_get_client_theme_returns_defaults_version_and_cache_headers(h):
    resp = h.client.get("/client/theme")
    assert resp.status_code == 200
    data = resp.get_json()
    assert data["version"] == 1
    assert data["theme"] == cu.default_theme()
    etag = resp.headers["ETag"]
    assert etag and etag.startswith('"') and etag.endswith('"')
    assert resp.headers["Cache-Control"] == "no-cache"


def test_etag_negotiation_returns_304_when_unchanged(h):
    first = h.client.get("/client/theme")
    etag = first.headers["ETag"]
    second = h.client.get("/client/theme", headers={"If-None-Match": etag})
    assert second.status_code == 304
    assert second.headers["ETag"] == etag
    assert second.headers["Cache-Control"] == "no-cache"
    assert second.data in (b"", None)
    weak = h.client.get("/client/theme", headers={"If-None-Match": "W/" + etag})
    assert weak.status_code == 304
    listed = h.client.get("/client/theme", headers={"If-None-Match": '"other", ' + etag})
    assert listed.status_code == 304
    star = h.client.get("/client/theme", headers={"If-None-Match": "*"})
    assert star.status_code == 304
    stale = h.client.get("/client/theme", headers={"If-None-Match": '"stale"'})
    assert stale.status_code == 200


def test_theme_etag_matches_body_across_concurrent_cache_replacement(h):
    warm = h.client.get("/client/theme")
    handler = h.app.view_functions["client_theme"].__code__
    replaced = []

    def replace_cache():
        cfg = h.config()
        cfg.update(theme_version=2, theme={"brand": {"app_name": "Updated"}})
        h.config_path.write_text(json.dumps(cfg), encoding="utf-8")
        return h.app.test_client().get("/client/theme")

    # Pause the cache hit as soon as it has a local body, without sleeps or
    # relying on a source line number. A second request publishes a new pair.
    def trace(frame, event, arg):
        if frame.f_code is not handler:
            return None
        if event == "line" and not replaced and "body" in frame.f_locals:
            replaced.append(pool.submit(replace_cache).result(timeout=5))
        return trace

    with ThreadPoolExecutor(max_workers=1) as pool:
        previous = sys.gettrace()
        try:
            sys.settrace(trace)
            hit = h.client.get("/client/theme")
        finally:
            sys.settrace(previous)
    assert hit.data == warm.data
    assert replaced[0].get_json()["version"] == 2
    for response in (hit, replaced[0]):
        assert response.headers["ETag"] == '"' + hashlib.sha256(response.data).hexdigest() + '"'


def test_web_client_can_read_etag_on_fresh_and_revalidated_themes(h):
    headers = {"Origin": "https://client.example"}
    for status in (200, 304):
        resp = h.client.get("/client/theme", headers=headers)
        assert resp.status_code == status
        exposed = resp.headers.get("Access-Control-Expose-Headers", "")
        assert "etag" in {key.strip().lower() for key in exposed.split(",")}
        headers["If-None-Match"] = resp.headers["ETag"]


def test_theme_payload_is_cached_until_config_changes(h, monkeypatch):
    uid, pwd = _root(h)
    calls = {"n": 0}
    real_normalize = web.normalize_theme

    def counting_normalize(raw):
        calls["n"] += 1
        return real_normalize(raw)

    monkeypatch.setattr(web, "normalize_theme", counting_normalize)

    first = h.client.get("/client/theme")
    assert first.status_code == 200
    assert calls["n"] == 1
    # 未变更时直接复用规范化结果/ETag，不重复扫描 Lottie
    for headers in ({}, {"If-None-Match": first.headers["ETag"]}):
        again = h.client.get("/client/theme", headers=headers)
        assert again.status_code in (200, 304)
        assert again.headers["ETag"] == first.headers["ETag"]
    assert calls["n"] == 1

    saved = _update_theme(h, uid, pwd, {"brand": {"app_name": "AfterCache"}})
    assert saved["theme_version"] == 2
    before_third = calls["n"]
    third = h.client.get("/client/theme")
    assert third.status_code == 200
    assert third.headers["ETag"] != first.headers["ETag"]
    assert third.get_json()["theme"]["brand"]["app_name"] == "AfterCache"
    assert calls["n"] == before_third + 1


# ---- TF-032 保存与版本递增 ----

def test_save_increments_version_records_operator_and_updates_etag(h):
    uid, pwd = _root(h)
    before = h.client.get("/client/theme")
    etag_before = before.headers["ETag"]
    res = _update_theme(h, uid, pwd, {
        "brand": {"app_name": "FishHub"},
        "welcome": {"layout": "split", "title": "Welcome"},
        "colors": {"primary": "#112233"},
        "shape": {"corner_radius": 12},
    })
    assert res.get("error") is None, res
    assert res["theme_version"] == 2
    assert res["theme"]["brand"]["app_name"] == "FishHub"
    assert res["theme"]["welcome"]["layout"] == "split"
    assert res["theme"]["colors"]["primary"] == "#112233"
    assert res["theme"]["colors"]["secondary"] == cu.default_theme()["colors"]["secondary"]
    assert res["theme_updated_by"] == uid
    assert isinstance(res["theme_updated_at"], (int, float))

    cfg = h.config()
    assert cfg["theme_version"] == 2
    assert cfg["theme_updated_by"] == uid
    assert cfg["theme"]["brand"]["app_name"] == "FishHub"

    after = h.client.get("/client/theme")
    assert after.status_code == 200
    assert after.headers["ETag"] != etag_before
    body = after.get_json()
    assert body["version"] == 2
    assert body["theme"]["welcome"]["layout"] == "split"
    # 客户端携带旧 ETag 时必须拿到最新版而不是 304
    refreshed = h.client.get("/client/theme", headers={"If-None-Match": etag_before})
    assert refreshed.status_code == 200
    assert refreshed.get_json()["version"] == 2

    # 第二次保存继续递增，且记为操作者
    res2 = _update_theme(h, uid, pwd, {"shape": {"corner_radius": 8}})
    assert res2["theme_version"] == 3
    assert res2["theme"]["shape"]["corner_radius"] == 8
    assert res2["theme"]["welcome"]["layout"] == "split"
    assert h.config()["theme_version"] == 3


def test_invalid_theme_rejected_with_field_and_not_saved(h):
    uid, pwd = _root(h)
    before_cfg = h.config()
    res = _update_theme(h, uid, pwd, {"colors": {"primary": "red"}})
    assert res["error"] == "VALIDATION_INVALID_REQUEST"
    assert h.last_status == 400
    assert res["field"] == "theme.colors.primary"
    assert "theme" not in h.config()
    assert "theme_version" not in h.config()
    assert h.config() == before_cfg

    # 不递增版本
    assert h.client.get("/client/theme").get_json()["version"] == 1
    # 保存失败不影响已有版本
    ok = _update_theme(h, uid, pwd, {"brand": {"app_name": "OK"}})
    assert ok["theme_version"] == 2
    bad = _update_theme(h, uid, pwd, {"motion": {"mode": "bogus"}})
    assert bad["error"] == "VALIDATION_INVALID_REQUEST"
    assert bad["field"] == "theme.motion.mode"
    assert h.config()["theme_version"] == 2
    assert h.config()["theme"]["brand"]["app_name"] == "OK"


def test_only_root_can_save_theme(h):
    admin = h.make_user("admin_user", stat="admin")
    res = _update_theme(h, admin[0], admin[1], {"brand": {"app_name": "Nope"}})
    assert res["error"] == "PERMISSION_DENIED"
    assert h.last_status == 403
    assert "theme" not in h.config()
    plain = h.make_user("plain_user")
    res = _update_theme(h, plain[0], plain[1], {"brand": {"app_name": "Nope"}})
    assert res["error"] == "PERMISSION_DENIED"
    assert "theme" not in h.config()


def test_save_failure_does_not_increment_version(h, monkeypatch):
    uid, pwd = _root(h)
    ok = _update_theme(h, uid, pwd, {"brand": {"app_name": "Before"}})
    assert ok["theme_version"] == 2

    def boom(path, mutator, default=...):
        raise OSError("disk full")

    monkeypatch.setattr(web, "update_json", boom)
    res = _update_theme(h, uid, pwd, {"brand": {"app_name": "After"}})
    assert res["error"] == "RESOURCE_UNAVAILABLE"
    assert h.last_status == 503
    cfg = h.config()
    assert cfg["theme_version"] == 2
    assert cfg["theme"]["brand"]["app_name"] == "Before"


def test_theme_uploads_survive_expiry_only_while_in_use(h):
    uid, pwd = _root(h)
    h.files.create_file_db()
    web.file.ensure_storage_dirs(h.port_api)

    def upload(name):
        return web.file.upload_file(h.port_api, uid, name.encode(), name, h.files)

    logo, background, unused = map(upload, ("logo.png", "bg.jpg", "unused.jpg"))
    theme = {
        "brand": {"logo_url": f"/file/get_file/{logo}"},
        "welcome": {"background_image_url": f"/file/get_file/{background}"},
    }
    assert _update_theme(h, uid, pwd, theme)["theme_version"] == 2
    assert web.file.collect_expired(h.port_api, h.stickers, h.files, 0) == [unused]
    assert h.files.file_exists(logo) and h.files.file_exists(background)

    assert _update_theme(h, uid, pwd, {"welcome": {"background_image_url": ""}})["theme_version"] == 3
    assert web.file.collect_expired(h.port_api, h.stickers, h.files, 0) == [background]
    assert h.files.file_exists(logo)


def test_query_server_settings_exposes_theme_and_metadata(h):
    uid, pwd = _root(h)
    _update_theme(h, uid, pwd, {"welcome": {"title": "Hello"}})
    res = h.post("/auth/server_settings/query", {"uid": uid, "password": pwd})
    assert res["theme_version"] == 2
    assert res["theme"]["welcome"]["title"] == "Hello"
    assert res["theme_updated_by"] == uid
    # 普通 /info 不携带大体积主题数据
    info = h.client.get("/info").get_json()
    assert "theme" not in info


def test_unencodable_pasted_text_does_not_break_theme_read_or_save(h):
    uid, pwd = _root(h)
    cfg = h.config()
    cfg["theme"] = {"welcome": {"title": "broken\ud800", "subtitle": "ok"}}
    h.config_path.write_text(json.dumps(cfg), encoding="utf-8")
    response = h.client.get("/client/theme")
    assert response.status_code == 200
    welcome = response.get_json()["theme"]["welcome"]
    assert welcome["title"] == "" and welcome["subtitle"] == "ok"
    failure = _update_theme(h, uid, pwd, cfg["theme"])
    assert h.last_status == 400
    assert failure["field"] == "theme.welcome.title"


def test_tampered_config_theme_is_scrubbed_on_read(h):
    cfg = h.config()
    cfg["theme"] = {
        "brand": {"app_name": "ok", "logo_url": "javascript:alert(1)"},
        "welcome": {"layout": "grid"},
        "colors": {"primary": "not-a-color"},
        "shape": {"corner_radius": 500},
    }
    cfg["theme_version"] = "bad"
    h.config_path.write_text(json.dumps(cfg), encoding="utf-8")
    body = h.client.get("/client/theme").get_json()
    assert body["version"] == 1
    assert body["theme"]["brand"] == {"app_name": "ok", "logo_url": ""}
    assert body["theme"]["welcome"]["layout"] == "hero"
    assert body["theme"]["colors"] == cu.default_theme()["colors"]
    assert body["theme"]["shape"]["corner_radius"] == 20


def test_theme_validation_does_not_mutate_input():
    raw = {"welcome": {"layout": "minimal"}}
    snapshot = copy.deepcopy(raw)
    cu.validate_theme(raw)
    assert raw == snapshot
