import copy
import hashlib
import json
import os

import pytest

import config_utils as cu
import web
from community_harness import Harness


@pytest.fixture
def h():
    harness = Harness()
    yield harness
    harness.close()


def _root(h):
    return h.make_user("root_user", stat="root")


def _save_layout(h, uid, pwd, layout):
    return h.post(
        "/auth/server_settings/update",
        {"uid": uid, "password": pwd, "layout": layout},
    )


def _save_draft(h, uid, pwd, draft):
    return h.post(
        "/auth/server_settings/update",
        {"uid": uid, "password": pwd, "layout_draft": draft},
    )


def _chat_page(slots=None):
    return {"slots": slots if slots is not None else {
        "list": [{"id": "c-list", "type": "conversation_list"}],
    }}


def _forum_page(slots=None):
    return {"slots": slots if slots is not None else {
        "main": [{"id": "f-feed", "type": "topic_stream"}],
    }}


def _valid_free_forum(block_overrides=None):
    block = {
        "id": "f-feed", "type": "topic_stream",
        "x": 0, "y": 0, "w": 80, "h": 600, "z": 1, "rotate": 0,
    }
    block.update(block_overrides or {})
    return {"pages": {"forum": {"expanded": {"slots": {"main": {
        "mode": "free", "design_width": 1280, "blocks": [block],
    }}}}}}


# ---- manifest / defaults ----

def test_layout_manifest_matches_file_and_is_consistent():
    path = os.path.join(os.path.dirname(cu.__file__), "docs", "api", "layout-blocks.json")
    with open(path, "r", encoding="utf-8") as handle:
        data = json.load(handle)
    assert cu.layout_manifest() == data
    assert set(data["pages"]) == {
        "chat", "chat_detail", "announcement", "forum", "account", "admin"}
    assert data["branches"] == list(cu.LAYOUT_BRANCHES)
    blocks = data["blocks"]
    for page_name, page in data["pages"].items():
        for slot_name, slot in page["slots"].items():
            for block_type in slot["blocks"]:
                assert block_type in blocks, (page_name, slot_name, block_type)
            for required in slot.get("required", []):
                assert required in slot["blocks"]
    for name, spec in blocks.items():
        assert isinstance(spec["variants"], list)
        assert spec["default_visible_to"] in cu.LAYOUT_VISIBLE_TO
        assert spec["min_size"]["w"] > 0 and spec["min_size"]["h"] > 0
        assert spec["default_height"] > 0
        assert 1 <= spec["default_span"] <= 12
    assert blocks["pending_boards"]["default_visible_to"] == "admin"
    assert blocks["message_panel"]["min_size"] == {"w": 320, "h": 360}
    assert blocks["message_panel"]["full_width_on_compact"] is True
    assert set(blocks["settings_entries"]["locked_entries"]) == {
        "change_password", "session_devices"}


def test_default_layout_has_expected_structure():
    layout = cu.default_layout()
    assert set(layout) == {"schema", "shell", "background", "styles", "icons", "pages"}
    assert layout["schema"] == 1
    assert layout["shell"]["home"] == "chat"
    assert layout["shell"]["nav"]["order"] == [
        "chat", "announcement", "forum", "account", "admin"]
    assert layout["background"] == {
        "image_url": "", "fit": "cover", "dim": 14, "blur": 0, "scale": 100}
    assert layout["styles"] == []
    assert set(layout["pages"]) == {
        "chat", "chat_detail", "announcement", "forum", "account", "admin"}
    for sizes in layout["pages"].values():
        assert all(value is None for value in sizes.values())
    assert "compact" in layout["pages"]["admin"]


def test_normalize_layout_fills_missing_fields_with_defaults():
    layout = cu.normalize_layout({
        "shell": {"home": "forum"},
        "background": {"dim": 50},
    })
    assert layout["shell"]["home"] == "forum"
    assert layout["shell"]["nav"] == cu.default_layout()["shell"]["nav"]
    assert layout["shell"]["app_bar"] == cu.default_layout()["shell"]["app_bar"]
    assert layout["background"]["dim"] == 50
    assert layout["background"]["fit"] == "cover"
    assert layout["styles"] == []
    assert layout["pages"] == cu.default_layout()["pages"]


def test_normalize_layout_accepts_garbage():
    default = cu.default_layout()
    for raw in (None, [], "layout", 42, {"shell": "x"}, {"pages": []},
                {"styles": "nope"}, {"background": 5}, {"pages": {"chat": "x"}}):
        assert cu.normalize_layout(raw) == default


# ---- validation: deep merge vs replace ----

def test_validate_layout_deep_merges_shell_background_and_styles():
    first = cu.validate_layout({
        "shell": {"home": "forum", "nav": {"hidden": ["admin"]}},
        "background": {"dim": 40},
        "styles": [{
            "id": "frosted-jade", "name": "A", "bg": "#112233",
            "border": {"width": 2},
        }],
    })
    assert first["shell"]["home"] == "forum"
    assert first["shell"]["nav"]["hidden"] == ["admin"]
    assert first["background"]["dim"] == 40
    style = first["styles"][0]
    assert style["bg"] == "#112233"
    assert style["accent"] == "#000000"
    assert style["border"] == {"color": "#FFFFFF", "width": 2, "opacity": 100}

    second = cu.validate_layout({
        "shell": {"nav": {"expanded_style": "drawer"}},
        "background": {"blur": 4},
        "styles": [
            {"id": "frosted-jade", "name": "B"},
            {"id": "gilded-frame", "bg": "#445566"},
        ],
    }, first)
    assert second["shell"]["home"] == "forum"
    assert second["shell"]["nav"]["hidden"] == ["admin"]
    assert second["shell"]["nav"]["expanded_style"] == "drawer"
    assert second["background"]["dim"] == 40
    assert second["background"]["blur"] == 4
    assert [item["id"] for item in second["styles"]] == ["frosted-jade", "gilded-frame"]
    assert second["styles"][0]["name"] == "B"
    assert second["styles"][0]["bg"] == "#112233"
    assert second["styles"][0]["border"]["width"] == 2
    assert second["styles"][1]["bg"] == "#445566"

    cleared = cu.validate_layout({"styles": None, "shell": {"nav": None}}, second)
    assert cleared["styles"] == []
    assert cleared["shell"]["nav"] == cu.default_layout()["shell"]["nav"]
    assert cleared["shell"]["home"] == "forum"

    reset_bg = cu.validate_layout({"background": None}, second)
    assert reset_bg["background"] == cu.default_layout()["background"]


def test_validate_layout_pages_replace_whole_size_and_null_resets():
    first = cu.validate_layout({
        "pages": {"chat": {"expanded": {"slots": {
            "list": [{"id": "a", "type": "conversation_list", "span": 12}],
            "list_header": [{"id": "h", "type": "masthead"}],
        }}}},
    })
    assert len(first["pages"]["chat"]["expanded"]["slots"]["list"]["blocks"]) == 1

    second = cu.validate_layout({
        "pages": {"chat": {"expanded": {"slots": {
            "list": [{"id": "b", "type": "conversation_list", "variant": "compact"}],
        }}}},
    }, first)
    slots = second["pages"]["chat"]["expanded"]["slots"]
    assert set(slots) == {"list"}
    assert slots["list"]["blocks"][0]["id"] == "b"
    assert slots["list"]["blocks"][0]["variant"] == "compact"

    reset_size = cu.validate_layout({"pages": {"chat": {"expanded": None}}}, second)
    assert reset_size["pages"]["chat"]["expanded"] is None
    assert reset_size["pages"]["chat"]["compact"] is None

    reset_page = cu.validate_layout({"pages": {"chat": None}}, second)
    assert all(value is None for value in reset_page["pages"]["chat"].values())

    reset_all = cu.validate_layout({"pages": None}, second)
    assert reset_all["pages"] == cu.default_layout()["pages"]

    whole = cu.validate_layout(None, second)
    assert whole == cu.default_layout()


def test_required_blocks_rejected_with_field_path():
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"chat": {"expanded": {"slots": {"list": []}}}}})
    assert exc.value.field == "pages.chat.expanded.slots.list"
    assert "conversation_list" in exc.value.message

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"forum": {"compact": {"slots": {}}}}})
    assert exc.value.field == "pages.forum.compact.slots.main"
    assert "topic_stream" in exc.value.message

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"chat_detail": {"compact": {"slots": {
            "main": [{"id": "p", "type": "message_panel"}],
        }}}}})
    assert exc.value.field == "pages.chat_detail.compact.slots.top"
    assert "chat_header" in exc.value.message

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"announcement": {"compact": {"slots": {
            "header": [{"id": "h", "type": "masthead"}],
        }}}}})
    assert exc.value.field == "pages.announcement.compact.slots.main"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"account": {"compact": {"slots": {
            "main": [{"id": "s", "type": "settings_entries"}],
        }}}}})
    assert exc.value.field == "pages.account.compact.slots.header"


def test_unknown_page_size_slot_and_block_fields_rejected():
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"bogus": {}}})
    assert exc.value.field == "pages.bogus"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"chat": {"tiny": {}}}})
    assert exc.value.field == "pages.chat.tiny"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"chat": {"expanded": {"slots": {
            "list": [{"id": "x", "type": "not_a_block"}],
        }}}}})
    assert exc.value.field == "pages.chat.expanded.slots.list[0].type"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"chat": {"expanded": {"slots": {
            "list": [{"id": "x", "type": "masthead"}],
        }}}}})
    assert exc.value.field == "pages.chat.expanded.slots.list[0].type"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"chat": {"compact": {"slots": {
            "aside": [{"id": "x", "type": "masthead"}],
        }}}}})
    assert exc.value.field == "pages.chat.compact.slots.aside"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"admin": {"compact": {"slots": {
            "main": [],
        }}}}})
    assert exc.value.field == "pages.admin.compact"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"chat": {"expanded": {"slots": {
            "list": [{"id": "x", "type": "conversation_list", "bogus": 1}],
        }}}}})
    assert exc.value.field == "pages.chat.expanded.slots.list[0].bogus"


@pytest.mark.parametrize("overrides,field", [
    ({"x": 90, "w": 20}, "pages.forum.expanded.slots.main.blocks[0].w"),
    ({"y": 5900, "h": 200}, "pages.forum.expanded.slots.main.blocks[0].h"),
    ({"w": 20}, "pages.forum.expanded.slots.main.blocks[0].w"),
    ({"h": 100}, "pages.forum.expanded.slots.main.blocks[0].h"),
    ({"z": 0}, "pages.forum.expanded.slots.main.blocks[0].z"),
    ({"z": 1000}, "pages.forum.expanded.slots.main.blocks[0].z"),
    ({"rotate": 181}, "pages.forum.expanded.slots.main.blocks[0].rotate"),
    ({"rotate": -181}, "pages.forum.expanded.slots.main.blocks[0].rotate"),
    ({"overlap": True}, "pages.forum.expanded.slots.main.blocks[0].overlap"),
    ({"x": -1}, "pages.forum.expanded.slots.main.blocks[0].x"),
    ({"y": -1}, "pages.forum.expanded.slots.main.blocks[0].y"),
    ({"w": 0}, "pages.forum.expanded.slots.main.blocks[0].w"),
])
def test_free_canvas_bounds_rejected(overrides, field):
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout(_valid_free_forum(overrides))
    assert exc.value.field == field


def test_free_canvas_requires_coords_and_accepts_boundaries():
    base = _valid_free_forum()
    for coord in ("x", "y", "w", "h"):
        raw = copy.deepcopy(base)
        del raw["pages"]["forum"]["expanded"]["slots"]["main"]["blocks"][0][coord]
        with pytest.raises(cu.LayoutValidationError) as exc:
            cu.validate_layout(raw)
        assert exc.value.field.endswith("blocks[0]." + coord)

    full_height = cu.validate_layout(_valid_free_forum({
        "y": 0, "h": 6000, "w": 80, "x": 20,
    }))
    block = full_height["pages"]["forum"]["expanded"]["slots"]["main"]["blocks"][0]
    assert block["h"] == 6000
    assert block["x"] == 20

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout(_valid_free_forum({"y": 5900, "h": 200}))
    assert exc.value.field == "pages.forum.expanded.slots.main.blocks[0].h"


def test_free_canvas_design_width_bounds_and_compact_message_panel():
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"forum": {"expanded": {"slots": {"main": {
            "mode": "free", "design_width": 100, "blocks": [{
                "id": "f-feed", "type": "topic_stream",
                "x": 0, "y": 0, "w": 80, "h": 600,
            }],
        }}}}}})
    assert exc.value.field == "pages.forum.expanded.slots.main.design_width"

    raw = {"pages": {"chat_detail": {"compact": {"slots": {
        "top": [{"id": "top", "type": "chat_header"}],
        "main": {"mode": "free", "design_width": 390, "blocks": [{
            "id": "panel", "type": "message_panel",
            "x": 0, "y": 0, "w": 90, "h": 500,
        }]},
    }}}}}
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout(raw)
    assert exc.value.field == "pages.chat_detail.compact.slots.main.blocks[0].w"

    raw["pages"]["chat_detail"]["compact"]["slots"]["main"]["blocks"][0]["w"] = 100
    ok = cu.validate_layout(raw)
    block = ok["pages"]["chat_detail"]["compact"]["slots"]["main"]["blocks"][0]
    assert block["w"] == 100
    assert block["rotate"] == 0 and block["z"] == 1


def test_overlap_allowed_only_for_decoration_blocks_in_free_mode():
    raw = {"pages": {"forum": {"expanded": {"slots": {
        "header": {"mode": "free", "design_width": 1280, "blocks": [
            {"id": "m", "type": "masthead", "x": 0, "y": 0, "w": 60, "h": 120, "overlap": True},
        ]},
        "main": {"mode": "free", "design_width": 1280, "blocks": [
            {"id": "f-feed", "type": "topic_stream", "x": 0, "y": 140, "w": 80, "h": 600},
        ]},
    }}}}}
    ok = cu.validate_layout(raw)
    blocks = ok["pages"]["forum"]["expanded"]["slots"]["header"]["blocks"]
    assert blocks[0]["overlap"] is True

    grid = {"pages": {"forum": {"expanded": {"slots": {
        "header": [{"id": "m", "type": "masthead", "overlap": True}],
        "main": [{"id": "f", "type": "topic_stream"}],
    }}}}}
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout(grid)
    assert exc.value.field == "pages.forum.expanded.slots.header[0].overlap"


def test_grid_block_field_rules():
    ok = cu.validate_layout({"pages": {"forum": {"compact": {"slots": {
        "main": [{"id": "f", "type": "topic_stream", "span": 6}],
    }}}}})
    block = ok["pages"]["forum"]["compact"]["slots"]["main"]["blocks"][0]
    assert block["span"] == 12
    assert block["variant"] == "editorial"
    assert block["params"] == {"page_size": 20}
    assert block["visible_to"] == "all"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"forum": {"expanded": {"slots": {"main": [
            {"id": "f", "type": "topic_stream", "x": 0, "y": 0, "w": 20, "h": 300},
        ]}}}}})
    assert exc.value.field == "pages.forum.expanded.slots.main[0].x"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"forum": {"expanded": {"slots": {"main": [
            {"id": "f", "type": "topic_stream", "variant": "bogus"},
        ]}}}}})
    assert exc.value.field == "pages.forum.expanded.slots.main[0].variant"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"forum": {"expanded": {"slots": {"main": [
            {"id": "f", "type": "topic_stream", "style": "missing-style"},
        ]}}}}})
    assert exc.value.field == "pages.forum.expanded.slots.main[0].style"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"forum": {"expanded": {"slots": {"main": [
            {"id": "f", "type": "topic_stream", "params": {"bogus": 1}},
        ]}}}}})
    assert exc.value.field == "pages.forum.expanded.slots.main[0].params.bogus"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"forum": {"expanded": {"slots": {"main": [
            {"id": "f", "type": "topic_stream", "params": {"page_size": 1}},
        ]}}}}})
    assert exc.value.field == "pages.forum.expanded.slots.main[0].params.page_size"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"forum": {"expanded": {"slots": {"main": [
            {"id": "f", "type": "topic_stream"},
            {"id": "f2", "type": "board_directory"},
            {"id": "f", "type": "board_directory"},
        ]}}}}})
    assert exc.value.field == "pages.forum.expanded.slots.main[2].id"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"forum": {"expanded": {"slots": {"main": [
            {"type": "topic_stream"},
        ]}}}}})
    assert exc.value.field == "pages.forum.expanded.slots.main[0].id"

    pending = cu.validate_layout({"pages": {"forum": {"expanded": {"slots": {
        "main": [{"id": "f", "type": "topic_stream"}],
        "aside": [{"id": "b", "type": "pending_boards"}],
    }}}}})
    aside = pending["pages"]["forum"]["expanded"]["slots"]["aside"]["blocks"][0]
    assert aside["visible_to"] == "admin"


def test_custom_note_params_and_settings_entries_locks():
    body = "x" * 2000
    ok = cu.validate_layout({"pages": {"forum": {"expanded": {"slots": {
        "main": [{"id": "f", "type": "topic_stream"}],
        "aside": [{"id": "n", "type": "custom_note", "params": {"body": body}}],
    }}}}})
    note = ok["pages"]["forum"]["expanded"]["slots"]["aside"]["blocks"][0]
    assert note["params"]["body"] == body

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"forum": {"expanded": {"slots": {
            "main": [{"id": "f", "type": "topic_stream"}],
            "aside": [{"id": "n", "type": "custom_note", "params": {"body": "x" * 2001}}],
        }}}}})
    assert exc.value.field == "pages.forum.expanded.slots.aside[0].params.body"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"pages": {"account": {"compact": {"slots": {
            "header": [{"id": "p", "type": "profile_card"}],
            "main": [{"id": "s", "type": "settings_entries",
                      "params": {"hidden": ["change_password"]}}],
        }}}}})
    assert exc.value.field == "pages.account.compact.slots.main[0].params.hidden"

    ok_settings = cu.validate_layout({"pages": {"account": {"compact": {"slots": {
        "header": [{"id": "p", "type": "profile_card"}],
        "main": [{"id": "s", "type": "settings_entries", "params": {
            "order": ["theme", "change_password"],
            "hidden": ["about"],
        }}],
    }}}}})
    entries = ok_settings["pages"]["account"]["compact"]["slots"]["main"]["blocks"][0]
    assert entries["params"]["order"] == ["theme", "change_password"]
    assert entries["params"]["hidden"] == ["about"]


def test_message_panel_params_validation_and_style_references():
    raw = {
        "styles": [{"id": "jade", "bg": "#FFFFFF"}],
        "pages": {"chat_detail": {"compact": {"slots": {
            "top": [{"id": "top", "type": "chat_header"}],
            "main": [{
                "id": "panel", "type": "message_panel", "style": "jade",
                "params": {
                    "bubble": {"shape": "pill", "self_style": "jade"},
                    "composer": {"toolbar": ["emoji", "mention"], "send_button": "text"},
                },
            }],
        }}}},
    }
    ok = cu.validate_layout(raw)
    panel = ok["pages"]["chat_detail"]["compact"]["slots"]["main"]["blocks"][0]
    assert panel["style"] == "jade"
    assert panel["params"]["bubble"]["shape"] == "pill"
    assert panel["params"]["bubble"]["self_style"] == "jade"
    assert panel["params"]["composer"]["toolbar"] == ["emoji", "mention"]
    assert panel["params"]["density"] == "normal"
    assert panel["params"]["composer"]["send_button"] == "text"

    bad = copy.deepcopy(raw)
    bad["pages"]["chat_detail"]["compact"]["slots"]["main"][0]["params"]["bubble"]["self_style"] = "missing"
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout(bad)
    assert exc.value.field.endswith("params.bubble.self_style")

    bad_toolbar = copy.deepcopy(raw)
    bad_toolbar["pages"]["chat_detail"]["compact"]["slots"]["main"][0]["params"]["composer"]["toolbar"] = ["emoji", "emoji"]
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout(bad_toolbar)
    assert exc.value.field.endswith("params.composer.toolbar[1]")


def test_shell_validation_rules():
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"home": "admin"}})
    assert exc.value.field == "shell.home"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"home": "bogus"}})
    assert exc.value.field == "shell.home"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"nav": {"order": ["chat", "forum"]}}})
    assert exc.value.field == "shell.nav.order"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"nav": {"order": [
            "chat", "chat", "forum", "account", "admin"]}}})
    assert exc.value.field == "shell.nav.order[1]"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"nav": {"hidden": ["admin", "nope"]}}})
    assert exc.value.field == "shell.nav.hidden[1]"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"nav": {"label_mode": "sometimes"}}})
    assert exc.value.field == "shell.nav.label_mode"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"nav": {"expanded_style": "bottom"}}})
    assert exc.value.field == "shell.nav.expanded_style"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"app_bar": {"opacity": 10}}})
    assert exc.value.field == "shell.app_bar.opacity"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"app_bar": {"blur": 40}}})
    assert exc.value.field == "shell.app_bar.blur"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"app_bar": {"items": ["brand", "brand"]}}})
    assert exc.value.field == "shell.app_bar.items[1]"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"app_bar": {"mode": "sticky"}}})
    assert exc.value.field == "shell.app_bar.mode"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"shell": {"bogus": 1}})
    assert exc.value.field == "shell.bogus"


def test_background_validation_rules():
    ok = cu.validate_layout({"background": {
        "image_url": "https://cdn.example.com/bg.png",
        "fit": "contain", "dim": 30, "blur": 8, "scale": 120,
    }})
    assert ok["background"]["fit"] == "contain"

    for url in ("javascript:alert(1)", "data:text/html,x", "ftp://x/a.png",
                "//evil.example/a.png", "/../secret", "https://user@evil.example/x"):
        with pytest.raises(cu.LayoutValidationError) as exc:
            cu.validate_layout({"background": {"image_url": url}})
        assert exc.value.field == "background.image_url"

    for key, value in (("fit", "stretch"), ("dim", 101), ("blur", 37), ("scale", 5)):
        with pytest.raises(cu.LayoutValidationError) as exc:
            cu.validate_layout({"background": {key: value}})
        assert exc.value.field == "background." + key

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"background": {"bogus": 1}})
    assert exc.value.field == "background.bogus"


def test_styles_validation_rules():
    ok = cu.validate_layout({"styles": [{
        "id": "gilded-frame", "name": "鎏金九宫画框", "bg": "#FBF8F1",
        "accent": "#9A7237", "opacity": 94, "blur": 6, "radius": None,
        "shadow": "lifted",
        "frame": {"image_url": "/res/frames/gilded.png", "slice": 28, "width": 18, "fill": False},
    }]})
    style = ok["styles"][0]
    assert style["frame"]["image_url"] == "/res/frames/gilded.png"
    assert style["shadow"] == "lifted"

    for url in ("/res/frames/gilded.svg", "javascript:alert(1)", "", "/../x.png"):
        with pytest.raises(cu.LayoutValidationError) as exc:
            cu.validate_layout({"styles": [{
                "id": "s1", "frame": {"image_url": url},
            }]})
        assert exc.value.field.startswith("styles[0].frame.image_url")

    bad_cases = [
        ({"id": "Bad ID"}, "styles[0].id"),
        ({"id": "s1", "bg": "white"}, "styles[0].bg"),
        ({"id": "s1", "opacity": 9}, "styles[0].opacity"),
        ({"id": "s1", "blur": 37}, "styles[0].blur"),
        ({"id": "s1", "radius": 41}, "styles[0].radius"),
        ({"id": "s1", "shadow": "glow"}, "styles[0].shadow"),
        ({"id": "s1", "border": {"width": 5}}, "styles[0].border.width"),
        ({"id": "s1", "border": {"opacity": 101}}, "styles[0].border.opacity"),
        ({"id": "s1", "frame": {"image_url": "/res/frames/gilded.png", "slice": 0}},
         "styles[0].frame.slice"),
        ({"id": "s1", "name": "x" * 41}, "styles[0].name"),
        ({"id": "s1", "bogus": 1}, "styles[0].bogus"),
    ]
    for style_raw, field in bad_cases:
        with pytest.raises(cu.LayoutValidationError) as exc:
            cu.validate_layout({"styles": [style_raw]})
        assert exc.value.field == field

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"styles": [{"id": "s1"}, {"id": "s1"}]})
    assert exc.value.field == "styles[1].id"

    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"styles": "nope"})
    assert exc.value.field == "styles"


def test_custom_css_rejected_everywhere_and_dropped_on_read():
    for raw, field_end in (
        ({"customCss": ".x{}"}, "customCss"),
        ({"custom_css": ".x{}"}, "custom_css"),
        ({"globalCustomCss": ".x{}"}, "globalCustomCss"),
        ({"styles": [{"id": "s1", "customCss": "x"}]}, "styles[0].customCss"),
        ({"pages": {"forum": {"expanded": {"slots": {"main": {
            "mode": "grid", "blocks": [{"id": "f", "type": "topic_stream", "custom_css": "x"}],
        }}}}}}, "pages.forum.expanded.slots.main.blocks[0].custom_css"),
    ):
        with pytest.raises(cu.LayoutValidationError) as exc:
            cu.validate_layout(raw)
        assert exc.value.field.endswith(field_end)
        assert "custom CSS" in exc.value.message

    scrubbed = cu.normalize_layout({
        "customCss": ".x{}",
        "pages": {"forum": {"expanded": {"slots": {"main": [
            {"id": "f", "type": "topic_stream", "customCss": "body{}"},
        ]}}}},
    })
    assert "customCss" not in json.dumps(scrubbed)
    assert scrubbed["pages"]["forum"]["expanded"]["slots"]["main"]["blocks"][0]["type"] == "topic_stream"


def test_layout_limits():
    styles = [{"id": "s{}".format(index)} for index in range(17)]
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout({"styles": styles})
    assert exc.value.field == "styles"

    blocks = [{"id": "n{}".format(index), "type": "custom_note"} for index in range(24)]
    # 24 blocks in header + required conversation_list in list = 25 > 24
    raw = {"pages": {"chat": {"expanded": {"slots": {
        "list_header": blocks,
        "list": [{"id": "c", "type": "conversation_list"}],
    }}}}}
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout(raw)
    assert "too many blocks" in exc.value.message

    ok = copy.deepcopy(raw)
    ok["pages"]["chat"]["expanded"]["slots"]["list_header"] = blocks[:23]
    assert cu.validate_layout(ok)["pages"]["chat"]["expanded"]["slots"]["list"]["blocks"][0]["type"] == "conversation_list"


def test_layout_over_256kb_rejected():
    body = "x" * 2000
    note = lambda index: {"id": "n{}".format(index), "type": "custom_note",
                          "params": {"body": body}}
    chat = {"slots": {
        "list_header": [note(index) for index in range(23)],
        "list": [{"id": "c", "type": "conversation_list"}],
    }}
    detail = {"slots": {
        "top": [{"id": "top", "type": "chat_header"}],
        "main": ([{"id": "panel", "type": "message_panel"}]
                 + [note(index + 1) for index in range(22)]),
    }}
    raw = {"pages": {
        "chat": {"compact": chat, "medium": copy.deepcopy(chat), "expanded": copy.deepcopy(chat)},
        "chat_detail": {"compact": detail, "medium": copy.deepcopy(detail), "expanded": copy.deepcopy(detail)},
    }}
    with pytest.raises(cu.LayoutValidationError) as exc:
        cu.validate_layout(raw)
    assert "256KB" in exc.value.message


def test_validate_layout_does_not_mutate_input():
    raw = {
        "shell": {"home": "forum", "nav": {"hidden": ["admin"]}},
        "styles": [{"id": "s1", "border": {"width": 2}}],
        "pages": {"forum": {"expanded": {"slots": {"main": [
            {"id": "f", "type": "topic_stream", "params": {"page_size": 30}},
        ]}}}},
    }
    snapshot = copy.deepcopy(raw)
    cu.validate_layout(raw)
    assert raw == snapshot


# ---- normalize scrubbing ----

def test_normalize_layout_scrubs_tampered_values():
    raw = {
        "schema": 3,
        "shell": {
            "home": "forum",
            "nav": {"order": ["bad"], "hidden": ["admin", "nope"],
                    "label_mode": "sometimes", "expanded_style": "drawer"},
            "app_bar": {"mode": "sticky", "opacity": 10, "blur": 4},
        },
        "background": {"image_url": "javascript:alert(1)", "dim": 30, "fit": "stretch"},
        "styles": [
            {"id": "s1", "bg": "not-a-color", "accent": "#123456",
             "frame": {"image_url": "/res/frames/x.svg"}},
            {"id": "bad id", "bg": "#FFFFFF"},
        ],
        "pages": {
            "chat": {"expanded": {"slots": {"list": [
                {"id": "c1", "type": "conversation_list", "span": 99, "variant": "nope"},
            ]}}},
            "forum": {"expanded": {"slots": {"header": [{"id": "m", "type": "masthead"}]}}},
            "admin": {"compact": {"slots": {"main": []}}},
        },
    }
    cleaned = cu.normalize_layout(raw)
    assert cleaned["schema"] == 3
    assert cleaned["shell"]["home"] == "forum"
    assert cleaned["shell"]["nav"]["order"] == cu.default_layout()["shell"]["nav"]["order"]
    assert cleaned["shell"]["nav"]["hidden"] == []
    assert cleaned["shell"]["nav"]["label_mode"] == "selected"
    assert cleaned["shell"]["nav"]["expanded_style"] == "drawer"
    assert cleaned["shell"]["app_bar"]["mode"] == "pinned"
    assert cleaned["shell"]["app_bar"]["opacity"] == 92
    assert cleaned["shell"]["app_bar"]["blur"] == 4
    assert cleaned["background"]["image_url"] == ""
    assert cleaned["background"]["dim"] == 30
    assert cleaned["background"]["fit"] == "cover"
    assert [style["id"] for style in cleaned["styles"]] == ["s1"]
    assert cleaned["styles"][0]["bg"] == "#FFFFFF"
    assert cleaned["styles"][0]["accent"] == "#123456"
    assert cleaned["styles"][0]["frame"] is None
    chat_block = cleaned["pages"]["chat"]["expanded"]["slots"]["list"]["blocks"][0]
    assert chat_block["id"] == "c1"
    assert chat_block["span"] == 12
    assert chat_block["variant"] == "comfortable"
    # forum expanded missing required topic_stream -> 回落 null
    assert cleaned["pages"]["forum"]["expanded"] is None
    # admin compact 预留，读取时回落 null
    assert cleaned["pages"]["admin"]["compact"] is None


def test_normalize_layout_generates_missing_ids_and_clamps_free_blocks():
    raw = {"pages": {"forum": {"expanded": {"slots": {"main": {
        "mode": "free", "design_width": 1280, "blocks": [
            {"type": "topic_stream", "x": 0, "y": 0, "w": 10, "h": 100, "z": 5000},
        ],
    }}}}}}
    cleaned = cu.normalize_layout(raw)
    block = cleaned["pages"]["forum"]["expanded"]["slots"]["main"]["blocks"][0]
    assert block["id"]
    assert block["w"] >= 320 * 100 / 1280
    assert block["h"] >= 240
    assert block["z"] == 1


# ---- GET /client/layout ----

def test_get_client_layout_returns_defaults_version_and_cache_headers(h):
    resp = h.client.get("/client/layout")
    assert resp.status_code == 200
    data = resp.get_json()
    assert data["schema"] == 1
    assert data["version"] == 1
    assert data["layout"] == cu.default_layout()
    etag = resp.headers["ETag"]
    assert etag and etag.startswith('"') and etag.endswith('"')
    assert resp.headers["Cache-Control"] == "no-cache"
    exposed = resp.headers.get("Access-Control-Expose-Headers", "")
    assert "etag" in {part.strip().lower() for part in exposed.split(",")}


def test_layout_etag_negotiation_returns_304_when_unchanged(h):
    first = h.client.get("/client/layout")
    etag = first.headers["ETag"]
    for header in (etag, "W/" + etag, '"other", ' + etag, "*"):
        resp = h.client.get("/client/layout", headers={"If-None-Match": header})
        assert resp.status_code == 304
        assert resp.headers["ETag"] == etag
        assert resp.headers["Cache-Control"] == "no-cache"
        assert resp.data in (b"", None)
    stale = h.client.get("/client/layout", headers={"If-None-Match": '"stale"'})
    assert stale.status_code == 200


def test_layout_payload_is_cached_until_config_changes(h, monkeypatch):
    uid, pwd = _root(h)
    calls = {"n": 0}
    real_normalize = web.normalize_layout

    def counting_normalize(raw):
        calls["n"] += 1
        return real_normalize(raw)

    monkeypatch.setattr(web, "normalize_layout", counting_normalize)
    first = h.client.get("/client/layout")
    assert first.status_code == 200
    assert calls["n"] == 1
    for headers in ({}, {"If-None-Match": first.headers["ETag"]}):
        again = h.client.get("/client/layout", headers=headers)
        assert again.status_code in (200, 304)
        assert again.headers["ETag"] == first.headers["ETag"]
    assert calls["n"] == 1

    saved = _save_layout(h, uid, pwd, {"shell": {"home": "forum"}})
    assert saved["layout_version"] == 2
    before = calls["n"]
    third = h.client.get("/client/layout")
    assert third.status_code == 200
    assert third.headers["ETag"] != first.headers["ETag"]
    assert third.get_json()["layout"]["shell"]["home"] == "forum"
    assert calls["n"] == before + 1


def test_get_client_layout_blocks_matches_manifest(h):
    resp = h.client.get("/client/layout/blocks")
    assert resp.status_code == 200
    with open(os.path.join(os.path.dirname(cu.__file__), "docs", "api", "layout-blocks.json"),
              "r", encoding="utf-8") as handle:
        data = json.load(handle)
    assert resp.get_json() == data
    etag = resp.headers["ETag"]
    assert etag == '"' + hashlib.sha256(resp.data).hexdigest() + '"'
    again = h.client.get("/client/layout/blocks", headers={"If-None-Match": etag})
    assert again.status_code == 304


def test_frames_route_serves_pregenerated_pngs_and_blocks_traversal(h):
    for name in ("gilded.png", "gilded@2x.png", "vermilion@3x.png",
                 "tech-bracket.png", "tech-bracket@2x.png"):
        resp = h.client.get("/res/frames/" + name)
        assert resp.status_code == 200
        assert resp.headers["Content-Type"].startswith("image/png")
        assert resp.data[:8] == b"\x89PNG\r\n\x1a\n"
    assert h.client.get("/res/frames/gilded.svg").status_code == 404
    assert h.client.get("/res/frames/missing.png").status_code == 404
    assert h.client.get("/res/frames/..%2fconfig.json").status_code == 404
    assert h.client.get("/res/frames/sub/gilded.png").status_code == 404


def test_corrupt_config_json_returns_default_layout(h):
    h.config_path.write_text("{not valid json", encoding="utf-8")
    resp = h.client.get("/client/layout")
    assert resp.status_code == 200
    data = resp.get_json()
    assert data["version"] == 1
    assert data["layout"] == cu.default_layout()
    assert resp.headers.get("ETag")


def test_tampered_config_layout_is_scrubbed_on_read(h):
    cfg = h.config()
    cfg["layout"] = {
        "schema": 1,
        "shell": {"home": "admin", "nav": {"label_mode": "bogus"}},
        "background": {"image_url": "javascript:alert(1)"},
        "styles": [{"id": "s1", "bg": "bad"}],
    }
    cfg["layout_version"] = "bad"
    h.config_path.write_text(json.dumps(cfg), encoding="utf-8")
    body = h.client.get("/client/layout").get_json()
    assert body["version"] == 1
    assert body["layout"]["shell"]["home"] == "chat"
    assert body["layout"]["shell"]["nav"]["label_mode"] == "selected"
    assert body["layout"]["background"]["image_url"] == ""
    assert body["layout"]["styles"][0]["bg"] == "#FFFFFF"


# ---- POST /auth/server_settings/update ----

def test_save_layout_increments_version_records_operator_and_updates_etag(h):
    uid, pwd = _root(h)
    before = h.client.get("/client/layout")
    etag_before = before.headers["ETag"]
    res = _save_layout(h, uid, pwd, {
        "shell": {"home": "forum", "nav": {"hidden": ["admin"]}},
        "background": {"dim": 20},
        "pages": {"forum": {"expanded": {"slots": {
            "main": [{"id": "f-feed", "type": "topic_stream", "variant": "compact"}],
        }}}},
    })
    assert res.get("error") is None, res
    assert res["layout_version"] == 2
    assert res["layout"]["shell"]["home"] == "forum"
    assert res["layout"]["shell"]["nav"]["hidden"] == ["admin"]
    assert res["layout"]["background"]["dim"] == 20
    assert res["layout_updated_by"] == uid
    assert isinstance(res["layout_updated_at"], (int, float))

    cfg = h.config()
    assert cfg["layout_version"] == 2
    assert cfg["layout_updated_by"] == uid
    assert cfg["layout"]["shell"]["home"] == "forum"

    after = h.client.get("/client/layout")
    assert after.status_code == 200
    assert after.headers["ETag"] != etag_before
    body = after.get_json()
    assert body["version"] == 2
    assert body["layout"]["shell"]["home"] == "forum"
    refreshed = h.client.get("/client/layout", headers={"If-None-Match": etag_before})
    assert refreshed.status_code == 200
    assert refreshed.get_json()["version"] == 2

    res2 = _save_layout(h, uid, pwd, {"background": {"blur": 6}})
    assert res2["layout_version"] == 3
    assert res2["layout"]["background"]["blur"] == 6
    assert res2["layout"]["background"]["dim"] == 20
    assert res2["layout"]["shell"]["home"] == "forum"


def test_invalid_layout_rejected_with_field_and_not_saved(h):
    uid, pwd = _root(h)
    before_cfg = h.config()
    res = _save_layout(h, uid, pwd, {"shell": {"home": "admin"}})
    assert res["error"] == "VALIDATION_INVALID_REQUEST"
    assert h.last_status == 400
    assert res["field"] == "layout.shell.home"
    assert "layout" not in h.config()
    assert "layout_version" not in h.config()
    assert h.config() == before_cfg
    assert h.client.get("/client/layout").get_json()["version"] == 1

    ok = _save_layout(h, uid, pwd, {"shell": {"home": "forum"}})
    assert ok["layout_version"] == 2
    bad = _save_layout(h, uid, pwd, {"pages": {"chat": {"expanded": {"slots": {
        "list": [{"id": "c", "type": "not_a_block"}],
    }}}}})
    assert bad["error"] == "VALIDATION_INVALID_REQUEST"
    assert h.last_status == 400
    assert bad["field"] == "layout.pages.chat.expanded.slots.list[0].type"
    assert h.config()["layout_version"] == 2
    assert h.config()["layout"]["shell"]["home"] == "forum"


def test_only_root_can_save_layout(h):
    admin = h.make_user("admin_user", stat="admin")
    res = _save_layout(h, admin[0], admin[1], {"shell": {"home": "forum"}})
    assert res["error"] == "PERMISSION_DENIED"
    assert h.last_status == 403
    assert "layout" not in h.config()
    plain = h.make_user("plain_user")
    res = _save_layout(h, plain[0], plain[1], {"shell": {"home": "forum"}})
    assert res["error"] == "PERMISSION_DENIED"
    assert h.last_status == 403
    assert "layout" not in h.config()


def test_layout_save_failure_does_not_increment_version(h, monkeypatch):
    uid, pwd = _root(h)
    ok = _save_layout(h, uid, pwd, {"shell": {"home": "forum"}})
    assert ok["layout_version"] == 2
    backup = h.config()

    def boom(path, mutator, default=...):
        raise OSError("disk full")

    monkeypatch.setattr(web, "update_json", boom)
    res = _save_layout(h, uid, pwd, {"shell": {"home": "account"}})
    assert res["error"] == "RESOURCE_UNAVAILABLE"
    assert h.last_status == 503
    monkeypatch.undo()
    cfg = h.config()
    assert cfg["layout_version"] == 2
    assert cfg["layout"]["shell"]["home"] == "forum"
    assert cfg == backup


def test_layout_draft_is_root_only_and_does_not_touch_public_layout(h):
    uid, pwd = _root(h)
    saved = _save_draft(h, uid, pwd, {"shell": {"home": "forum"}})
    assert saved.get("error") is None, saved
    assert saved.get("layout_version", 1) == 1
    assert saved["layout_draft"]["shell"]["home"] == "forum"
    assert "layout" not in h.config()
    assert "layout_version" not in h.config()
    public = h.client.get("/client/layout").get_json()
    assert public["version"] == 1
    assert public["layout"]["shell"]["home"] == "chat"

    merged = _save_draft(h, uid, pwd, {"background": {"dim": 30}})
    assert merged["layout_draft"]["shell"]["home"] == "forum"
    assert merged["layout_draft"]["background"]["dim"] == 30

    query = h.post("/auth/server_settings/query", {"uid": uid, "password": pwd})
    assert query["layout_draft"]["shell"]["home"] == "forum"
    assert query["layout_version"] == 1

    bad = _save_draft(h, uid, pwd, {"shell": {"home": "admin"}})
    assert bad["error"] == "VALIDATION_INVALID_REQUEST"
    assert bad["field"] == "layout_draft.shell.home"
    assert h.last_status == 400

    cleared = _save_draft(h, uid, pwd, None)
    assert cleared.get("error") is None, cleared
    assert cleared["layout_draft"] is None
    assert "layout_draft" not in h.config()

    admin = h.make_user("admin_user", stat="admin")
    res = _save_draft(h, admin[0], admin[1], {"shell": {"home": "forum"}})
    assert res["error"] == "PERMISSION_DENIED"
    denied_query = h.post("/auth/server_settings/query", {"uid": admin[0], "password": admin[1]})
    assert "layout_draft" not in denied_query


def test_query_server_settings_exposes_layout_and_metadata(h):
    uid, pwd = _root(h)
    _save_layout(h, uid, pwd, {"shell": {"home": "account"}})
    res = h.post("/auth/server_settings/query", {"uid": uid, "password": pwd})
    assert res["layout_version"] == 2
    assert res["layout"]["shell"]["home"] == "account"
    assert res["layout_updated_by"] == uid
    info = h.client.get("/info").get_json()
    assert "layout" not in info


def test_layout_and_theme_etags_are_independent(h):
    uid, pwd = _root(h)
    layout_before = h.client.get("/client/layout").headers["ETag"]
    theme_before = h.client.get("/client/theme").headers["ETag"]
    res = h.post("/auth/server_settings/update", {
        "uid": uid, "password": pwd,
        "theme": {"brand": {"app_name": "ThemeChanged"}},
    })
    assert res.get("error") is None, res
    assert h.client.get("/client/layout").headers["ETag"] == layout_before
    assert h.client.get("/client/theme").headers["ETag"] != theme_before

    theme_after = h.client.get("/client/theme").headers["ETag"]
    res = _save_layout(h, uid, pwd, {"shell": {"home": "forum"}})
    assert res.get("error") is None, res
    assert h.client.get("/client/theme").headers["ETag"] == theme_after
    assert h.client.get("/client/layout").headers["ETag"] != layout_before


def test_unencodable_layout_text_does_not_break_read_or_save(h):
    uid, pwd = _root(h)
    cfg = h.config()
    cfg["layout"] = {
        "shell": {"home": "forum"},
        "pages": {"forum": {"expanded": {"slots": {"main": [
            {"id": "f", "type": "topic_stream", "title": "broken\ud800"},
        ]}}}},
    }
    h.config_path.write_text(json.dumps(cfg), encoding="utf-8")
    resp = h.client.get("/client/layout")
    assert resp.status_code == 200
    title = resp.get_json()["layout"]["pages"]["forum"]["expanded"]["slots"]["main"]["blocks"][0]["title"]
    assert title == ""
    failure = _save_layout(h, uid, pwd, {
        "pages": {"forum": {"expanded": {"slots": {"main": [
            {"id": "f", "type": "topic_stream", "title": "broken\ud800"},
        ]}}}},
    })
    assert h.last_status == 400
    assert failure["field"] == "layout.pages.forum.expanded.slots.main[0].title"
