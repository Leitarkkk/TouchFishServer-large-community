import copy
import json
import math
import os
import re
from urllib.parse import urlsplit


DEFAULT_MIN_PASSWORD_LENGTH = 8
MAX_PASSWORD_LENGTH = 256


def password_allowed(password, cfg):
    cfg = cfg if isinstance(cfg, dict) else {}
    try:
        minimum = int(cfg.get("min_password_length", DEFAULT_MIN_PASSWORD_LENGTH))
    except (TypeError, ValueError):
        minimum = DEFAULT_MIN_PASSWORD_LENGTH
    return isinstance(password, str) and max(1, minimum) <= len(password) <= MAX_PASSWORD_LENGTH


# 服务器功能开关
FEATURE_DEFAULTS = {
    "chat": {
        "private_chat": True,
        "group_chat": True,
        "group_create": True,
        "friend_request": True,
        "read_receipt": True,
    },
    "forum": True,
    "sticker": True,
    "announcement": True,
    "presence": True,
    "tickets": {
        "report": True,
        "consult": True,
        "appeal": True,
    },
}


def get_features(cfg) -> dict:
    """
    读取功能开关并与默认值深合并
    """
    raw = cfg.get("features") if isinstance(cfg, dict) else None
    if not isinstance(raw, dict):
        raw = {}
    merged = {}
    for key, default in FEATURE_DEFAULTS.items():
        if isinstance(default, dict):
            sub = raw.get(key)
            sub = sub if isinstance(sub, dict) else {}
            merged[key] = {
                leaf: (sub.get(leaf) if isinstance(sub.get(leaf), bool) else leaf_default)
                for leaf, leaf_default in default.items()
            }
        else:
            value = raw.get(key)
            merged[key] = value if isinstance(value, bool) else default
    return merged


def feature_gate(cfg, *path) -> bool:
    """
    按嵌套路径读取功能开关，缺键类型不对时 1111
    """
    defaults = FEATURE_DEFAULTS
    value = cfg.get("features") if isinstance(cfg, dict) else None
    for part in path:
        if not isinstance(defaults, dict) or part not in defaults:
            return True
        defaults = defaults[part]
        value = value.get(part) if isinstance(value, dict) else None
    if isinstance(defaults, bool):
        return value if isinstance(value, bool) else defaults
    return True


def merge_features(current, incoming) -> dict:
    """
    把客户端提交的 features 深合并进当前值
    """
    if not isinstance(incoming, dict):
        raise ValueError("features must be an object")
    merged = get_features({"features": current})
    for key, value in incoming.items():
        if key not in FEATURE_DEFAULTS:
            raise ValueError("unknown feature key: {}".format(key))
        default = FEATURE_DEFAULTS[key]
        if isinstance(default, dict):
            if not isinstance(value, dict):
                raise ValueError("feature group must be an object: {}".format(key))
            for leaf, leaf_value in value.items():
                if leaf not in default:
                    raise ValueError("unknown feature key: {}.{}".format(key, leaf))
                if not isinstance(leaf_value, bool):
                    raise ValueError("feature value must be boolean: {}.{}".format(key, leaf))
                merged[key][leaf] = leaf_value
        else:
            if not isinstance(value, bool):
                raise ValueError("feature value must be boolean: {}".format(key))
            merged[key] = value
    return merged


# 服务器可配置项
# type: str / int / bool / enum
# enum 附带 options
# 社区形态：multi=多群组社区（旧行为）；single=单社区空间（建群按 admin_only 执行）
COMMUNITY_MODES = ("multi", "single")
DEFAULT_COMMUNITY_MODE = "multi"
# 建群策略：everyone=所有人；admin_only=仅 admin/root；disabled=禁止建群
GROUP_CREATE_POLICIES = ("everyone", "admin_only", "disabled")
DEFAULT_GROUP_CREATE_POLICY = "everyone"


def normalize_community_mode(value):
    """缺失或非法值回落到默认（兼容旧配置）；校验写入请直接判断 in COMMUNITY_MODES。"""
    return value if value in COMMUNITY_MODES else DEFAULT_COMMUNITY_MODE


def normalize_group_create_policy(value):
    return value if value in GROUP_CREATE_POLICIES else DEFAULT_GROUP_CREATE_POLICY


def effective_group_create_policy(cfg):
    """全局开关优先；single 模式按 admin_only 执行，除非已被 disabled。"""
    cfg = cfg if isinstance(cfg, dict) else {}
    if not feature_gate(cfg, "chat", "group_create"):
        return "disabled"
    policy = normalize_group_create_policy(cfg.get("group_create_policy"))
    if normalize_community_mode(cfg.get("community_mode")) == "single" and policy == "everyone":
        return "admin_only"
    return policy


def normalize_groups_limit(value, default=30):
    if isinstance(value, bool) or not isinstance(value, int):
        return default
    if value == -1 or (1 <= value <= (1 << 62)):
        return value
    return default


# ---- legal 合规信息（TF-009）：不预置任何备案号，缺省全空 ----
LEGAL_FIELDS = ("icp_number", "icp_url", "police_number", "police_url",
                "company_name", "privacy_url", "terms_url")
_PROVINCES = "京津沪渝冀豫云辽黑湘皖鲁新苏浙赣鄂桂甘晋蒙陕吉闽贵粤青藏川宁琼"
ICP_RE = re.compile(r"^[{}]ICP备[0-9]{{8,10}}号(-[0-9]{{1,4}}[A-Za-z]?)?\Z".format(_PROVINCES))
POLICE_RE = re.compile(r"^[{}]公网安备 ?[0-9]{{12,14}}号\Z".format(_PROVINCES))
LEGAL_MAX_LENGTH = 200
_LEGAL_URL_FIELDS = ("icp_url", "police_url", "privacy_url", "terms_url")
_UNSAFE_URL_CHARS = frozenset('<>"\'`\\')


def default_legal():
    return {key: "" for key in LEGAL_FIELDS}


def _has_control_chars(value: str) -> bool:
    return any(ord(c) < 0x20 or ord(c) == 0x7f for c in value)


def _valid_http_url(value):
    from urllib.parse import urlsplit
    if any(c.isspace() or c in _UNSAFE_URL_CHARS for c in value) or _has_control_chars(value):
        return False
    try:
        parts = urlsplit(value)
        _ = parts.port
    except ValueError:
        return False
    hostname = parts.hostname
    if parts.scheme not in ("http", "https") or not hostname or "@" in parts.netloc:
        return False
    if any(c in _UNSAFE_URL_CHARS or c in "/@ " for c in hostname):
        return False
    return True


def _validate_single_legal_field(key, value):
    if key not in LEGAL_FIELDS:
        raise ValueError("unknown legal field")
    if not isinstance(value, str):
        raise ValueError("legal values must be strings")
    value = value.strip()
    if len(value) > LEGAL_MAX_LENGTH:
        raise ValueError("legal value too long")
    if _has_control_chars(value):
        raise ValueError("legal value contains control characters")
    # Escaped lone surrogates can be decoded from JSON but cannot be served as UTF-8.
    value.encode("utf-8")
    if value:
        if key == "icp_number" and not ICP_RE.match(value):
            raise ValueError("invalid icp_number")
        if key == "police_number" and not POLICE_RE.match(value):
            raise ValueError("invalid police_number")
        if key in _LEGAL_URL_FIELDS and not _valid_http_url(value):
            raise ValueError("invalid url")
        if key == "company_name" and any(c in "<>" for c in value):
            raise ValueError("invalid company_name")
    return value


def normalize_legal(raw):
    """读取侧：缺失/损坏/格式非法的值回落为空，不抛异常。"""
    out = default_legal()
    if isinstance(raw, dict):
        for key in LEGAL_FIELDS:
            candidate = raw.get(key)
            if isinstance(candidate, str):
                try:
                    out[key] = _validate_single_legal_field(key, candidate)
                except ValueError:
                    out[key] = ""
    return out


def validate_legal(raw, current=None):
    """校验并合并 legal 配置，返回完整字典；非法抛 ValueError。空字符串表示清除。"""
    if not isinstance(raw, dict):
        raise ValueError("legal must be an object")
    merged = normalize_legal(current)
    for key, value in raw.items():
        merged[key] = _validate_single_legal_field(key, value)
    return merged


# ---- 主题与欢迎页配置（TF-029..TF-032）----
THEME_LAYOUTS = ("hero", "split", "minimal")
THEME_MOTION_MODES = ("full", "reduce")
THEME_COLOR_RE = re.compile(r"^#[0-9A-Fa-f]{6}\Z")
THEME_RADIUS_MIN = 0
THEME_RADIUS_MAX = 40
THEME_LOTTIE_MAX_BYTES = 512 * 1024
THEME_KEYS = {
    "brand": ("app_name", "logo_url"),
    "welcome": ("layout", "title", "subtitle", "description", "button_text",
                "background_image_url"),
    "colors": ("primary", "secondary", "tertiary",
               "dark_primary", "dark_secondary", "dark_tertiary"),
    "shape": ("corner_radius",),
    "typography": ("font_family",),
    "motion": ("mode", "lottie"),
}
DEFAULT_THEME_VERSION = 1
_EXTERNAL_URL_MARKERS = ("http://", "https://", "file:", "ftp:",
                         "javascript:", "data:")
# Lottie 图片资源只允许内嵌位图（data URI，base64）；SVG 等可再引用外部资源的格式不放行
THEME_LOTTIE_EMBEDDED_IMAGE_RE = re.compile(
    r"^data:image/(?:png|jpeg|jpg|webp|gif);base64,[A-Za-z0-9+/=\r\n]+\Z")


class ThemeValidationError(ValueError):
    """主题字段校验错误，带出错字段路径（用于精确回显到管理端）。"""

    def __init__(self, field, message="invalid theme value"):
        super().__init__("{}: {}".format(field, message) if field else message)
        self.field = field
        self.message = message


def default_theme():
    return {
        "brand": {"app_name": "", "logo_url": ""},
        "welcome": {
            "layout": "hero",
            "title": "",
            "subtitle": "",
            "description": "",
            "button_text": "",
            "background_image_url": "",
        },
        "colors": {
            "primary": "#6750A4",
            "secondary": "#625B71",
            "tertiary": "#7D5260",
            "dark_primary": "#D0BCFF",
            "dark_secondary": "#CCC2DC",
            "dark_tertiary": "#EFB8C8",
        },
        "shape": {"corner_radius": 20},
        "typography": {"font_family": ""},
        "motion": {"mode": "full", "lottie": None},
    }


def normalize_theme_version(value):
    if isinstance(value, bool) or not isinstance(value, int):
        return DEFAULT_THEME_VERSION
    if not (1 <= value <= (1 << 62)):
        return DEFAULT_THEME_VERSION
    return value


def _theme_text(field, value, max_length, allow_newlines=False):
    if not isinstance(value, str):
        raise ThemeValidationError(field, "must be a string")
    if allow_newlines:
        # Windows 粘贴的多行文本通常是 CRLF；统一为 LF 后再落盘/比对
        value = value.replace("\r\n", "\n").replace("\r", "\n")
    value = value.strip()
    if len(value) > max_length:
        raise ThemeValidationError(field, "too long (max {})".format(max_length))
    for char in value:
        code = ord(char)
        if 0xd800 <= code <= 0xdfff:
            raise ThemeValidationError(field, "invalid Unicode character")
        if code == 0x7f or (code < 0x20 and not (
                allow_newlines and char in ("\n", "\t"))):
            raise ThemeValidationError(field, "contains control characters")
    return value


def _theme_url(field, value, max_length):
    value = _theme_text(field, value, max_length)
    if not value:
        return ""
    if any(c.isspace() or c in _UNSAFE_URL_CHARS for c in value) or _has_control_chars(value):
        raise ThemeValidationError(field, "invalid url")
    if value.startswith("/"):
        # 同源相对路径（上传后资源）；拒绝协议相对 //host 与目录穿越
        if value.startswith("//") or "\\" in value or ".." in value.split("/"):
            raise ThemeValidationError(field, "invalid url")
        return value
    try:
        parts = urlsplit(value)
        _ = parts.port
    except ValueError:
        raise ThemeValidationError(field, "invalid url")
    if "@" in parts.netloc:
        # 不允许 userinfo（user:pass@host），避免凭据出现在配置/日志中
        raise ThemeValidationError(field, "invalid url")
    hostname = parts.hostname
    if parts.scheme not in ("http", "https") or not hostname:
        raise ThemeValidationError(field, "url scheme must be http or https")
    if any(c in _UNSAFE_URL_CHARS or c in "/@ " for c in hostname):
        raise ThemeValidationError(field, "invalid url")
    return value


def _theme_color(field, value):
    if not isinstance(value, str) or not THEME_COLOR_RE.match(value):
        raise ThemeValidationError(field, "must be #RRGGBB")
    return value


def _scan_lottie_external(node, field):
    if isinstance(node, dict):
        for key, value in node.items():
            child = "{}.{}".format(field, key)
            if key == "u" and isinstance(value, str) and value.strip():
                raise ThemeValidationError(child, "external resources are not allowed")
            if key == "p" and isinstance(value, str):
                stripped = value.strip()
                if not stripped:
                    continue
                # 资源文件名（含无目录的 img_0.png）都指向 Lottie 之外的文件，
                # 只有内嵌位图 data URI 才是自包含的
                if THEME_LOTTIE_EMBEDDED_IMAGE_RE.match(stripped):
                    continue
                raise ThemeValidationError(child, "external resources are not allowed")
            _scan_lottie_external(value, child)
    elif isinstance(node, list):
        for index, item in enumerate(node):
            _scan_lottie_external(item, "{}[{}]".format(field, index))
    elif isinstance(node, str):
        lowered = node.strip().lower()
        if lowered.startswith("//") or any(m in lowered for m in _EXTERNAL_URL_MARKERS):
            raise ThemeValidationError(field, "external resources are not allowed")


def _validate_theme_lottie(value):
    field = "motion.lottie"
    if value is None:
        return None
    if not isinstance(value, dict):
        raise ThemeValidationError(field, "must be an object or null")
    for key in ("v", "fr", "ip", "op", "w", "h", "layers"):
        if key not in value:
            raise ThemeValidationError("{}.{}".format(field, key), "missing required field")
    if not isinstance(value["v"], str) or not value["v"].strip():
        raise ThemeValidationError(field + ".v", "must be a non-empty string")
    for key in ("fr", "ip", "op", "w", "h"):
        number = value[key]
        if isinstance(number, bool) or not isinstance(number, (int, float)) \
                or not math.isfinite(number) or number < 0:
            raise ThemeValidationError("{}.{}".format(field, key), "must be a number")
    if value["fr"] <= 0 or value["w"] <= 0 or value["h"] <= 0:
        raise ThemeValidationError(field, "fr, w and h must be positive")
    if value["op"] <= value["ip"]:
        raise ThemeValidationError(field + ".op", "must be greater than ip")
    layers = value["layers"]
    if not isinstance(layers, list) or not layers:
        raise ThemeValidationError(field + ".layers", "must be a non-empty array")
    for index, layer in enumerate(layers):
        if not isinstance(layer, dict):
            raise ThemeValidationError("{}.layers[{}]".format(field, index),
                                       "layer must be an object")
    _scan_lottie_external(value, field)
    try:
        size = len(json.dumps(value, ensure_ascii=False, separators=(",", ":"),
                              allow_nan=False).encode("utf-8"))
    except (TypeError, ValueError):
        raise ThemeValidationError(field, "invalid lottie data")
    if size > THEME_LOTTIE_MAX_BYTES:
        raise ThemeValidationError(field, "exceeds 512KB")
    return value


def _validate_theme_field(section, key, value):
    field = "{}.{}".format(section, key)
    if section == "brand":
        if key == "app_name":
            return _theme_text(field, value, 40)
        if key == "logo_url":
            return _theme_url(field, value, 512)
    elif section == "welcome":
        if key == "layout":
            if value not in THEME_LAYOUTS:
                raise ThemeValidationError(field, "must be hero, split or minimal")
            return value
        if key == "title":
            return _theme_text(field, value, 80)
        if key == "subtitle":
            return _theme_text(field, value, 160)
        if key == "description":
            return _theme_text(field, value, 600, allow_newlines=True)
        if key == "button_text":
            return _theme_text(field, value, 32)
        if key == "background_image_url":
            return _theme_url(field, value, 512)
    elif section == "colors":
        return _theme_color(field, value)
    elif section == "shape":
        if key == "corner_radius":
            if isinstance(value, bool) or not isinstance(value, int):
                raise ThemeValidationError(field, "must be an integer")
            if not (THEME_RADIUS_MIN <= value <= THEME_RADIUS_MAX):
                raise ThemeValidationError(field, "must be between 0 and 40")
            return value
    elif section == "typography":
        if key == "font_family":
            return _theme_text(field, value, 64)
    elif section == "motion":
        if key == "mode":
            if value not in THEME_MOTION_MODES:
                raise ThemeValidationError(field, "must be full or reduce")
            return value
        if key == "lottie":
            return _validate_theme_lottie(value)
    raise ThemeValidationError(field, "unknown field")


def normalize_theme(raw):
    """读取侧：缺失/损坏/非法值逐字段回落默认，不抛异常。"""
    out = default_theme()
    if not isinstance(raw, dict):
        return out
    for section, keys in THEME_KEYS.items():
        sub = raw.get(section)
        if not isinstance(sub, dict):
            continue
        for key in keys:
            if key not in sub:
                continue
            try:
                out[section][key] = _validate_theme_field(section, key, sub[key])
            except ThemeValidationError:
                pass
    return out


def validate_theme(raw, current=None):
    """校验并合并 theme 配置，返回完整字典；非法抛 ThemeValidationError。"""
    if not isinstance(raw, dict):
        raise ThemeValidationError("", "theme must be an object")
    merged = normalize_theme(current)
    for section, value in raw.items():
        if section not in THEME_KEYS:
            raise ThemeValidationError(str(section), "unknown field")
        if not isinstance(value, dict):
            raise ThemeValidationError(section, "must be an object")
        for key, field_value in value.items():
            if key not in THEME_KEYS[section]:
                raise ThemeValidationError("{}.{}".format(section, key), "unknown field")
            merged[section][key] = _validate_theme_field(section, key, field_value)
    return merged


# 注册模式：open=自助注册（旧行为）；invite=注册必须提供有效邀请码
REGISTRATION_MODES = ("open", "invite")
DEFAULT_REGISTRATION_MODE = "open"


def normalize_registration_mode(value):
    return value if value in REGISTRATION_MODES else DEFAULT_REGISTRATION_MODE


SETTINGS_SPEC = [
    {"key": "server_name", "type": "str", "default": "TouchFish", "category": "general"},
    {"key": "media_features", "type": "bool", "default": True, "category": "general"},
    {"key": "legacy_auth_enabled", "type": "bool", "default": True, "category": "security"},
    {"key": "jwt_expires_seconds", "type": "int", "min": 60, "default": 3600, "category": "security"},
    {"key": "jwt_refresh_expires_seconds", "type": "int", "min": 60, "default": 604800, "category": "security"},
    {"key": "jwt_max_per_user", "type": "int", "min": 0, "allow_unlimited": True, "default": 5, "category": "security"},
    {"key": "captcha", "type": "bool", "default": False, "category": "security"},
    {"key": "file_last_time", "type": "int", "min": 0, "default": 72, "category": "storage"},
    {"key": "file_ref_last_time", "type": "int", "min": 0, "allow_unlimited": True, "default": -1, "category": "storage"},
    {"key": "max_file_size", "type": "int", "min": 0, "allow_unlimited": True, "default": -1, "category": "storage"},
    {"key": "max_avatar_size", "type": "int", "min": 0, "allow_unlimited": True, "default": -1, "category": "storage"},
    {"key": "user_storage_quota", "type": "int", "min": 0, "allow_unlimited": True, "default": -1, "category": "storage"},
    {"key": "max_user_storage_quota", "type": "int", "min": 0, "allow_unlimited": True, "default": 73400320, "category": "storage"},
    {"key": "max_sticker_storage_quota", "type": "int", "min": 0, "allow_unlimited": True, "default": 31457280, "category": "storage"},
    {"key": "file_download_mode", "type": "enum", "options": ["redirect", "proxy"], "default": "redirect", "category": "storage"},
    {"key": "max_message_length", "type": "int", "min": 1, "default": 10000, "category": "limits"},
    {"key": "max_request_message_length", "type": "int", "min": 1, "default": 200, "category": "limits"},
    {"key": "min_search_length", "type": "int", "min": 1, "default": 2, "category": "limits"},
    {"key": "min_group_name_length", "type": "int", "min": 1, "default": 1, "category": "limits"},
    {"key": "max_group_name_length", "type": "int", "min": 1, "default": 50, "category": "limits"},
    {"key": "min_username_length", "type": "int", "min": 4, "default": 4, "category": "limits"},
    {"key": "min_password_length", "type": "int", "min": 1, "default": DEFAULT_MIN_PASSWORD_LENGTH, "category": "limits"},
    {"key": "max_sign_length", "type": "int", "min": 1, "allow_unlimited": True, "default": 100, "category": "limits"},
    {"key": "max_introduction_length", "type": "int", "min": 1, "allow_unlimited": True, "default": 500, "category": "limits"},
    {"key": "max_post_content_length", "type": "int", "min": 1, "allow_unlimited": True, "default": 20000, "category": "limits"},
    {"key": "groups_limit", "type": "int", "min": 1, "allow_unlimited": True, "default": 30, "category": "groups"},
    {"key": "single_group_max_people", "type": "int", "min": 1, "allow_unlimited": True, "default": 200, "category": "groups"},
    {"key": "max_sticker_packs_per_user", "type": "int", "min": 1, "allow_unlimited": True, "default": 24, "category": "sticker"},
    {"key": "max_stickers_per_pack", "type": "int", "min": 1, "allow_unlimited": True, "default": 24, "category": "sticker"},
    {"key": "daily_sticker_pack_creation_limit", "type": "int", "min": 1, "allow_unlimited": True, "default": -1, "category": "sticker"},
    {"key": "max_sticker_size", "type": "int", "min": 1, "allow_unlimited": True, "default": 1048576, "category": "sticker"},
    {"key": "smtp_host", "type": "str", "default": "", "category": "smtp"},
    {"key": "smtp_port", "type": "int", "min": 1, "default": 465, "category": "smtp"},
    {"key": "smtp_use_ssl", "type": "bool", "default": True, "category": "smtp"},
    {"key": "reverse_proxy_enabled", "type": "bool", "default": False, "category": "network"},
    {"key": "proxy_count", "type": "int", "min": 0, "default": 1, "category": "network"},
    {"key": "trusted_proxy_cidrs", "type": "str", "default": "127.0.0.1/32,::1/128", "category": "network"},
    {"key": "transport_encryption_mode", "type": "enum", "options": ["required", "optional"], "default": "required", "category": "security"},
    {"key": "ws_auth_concurrency", "type": "int", "min": 1, "default": 16, "category": "limits"},
    {"key": "ws_auth_rate_limit", "type": "int", "min": 0, "allow_unlimited": True, "default": 60, "category": "limits"},
    {"key": "ws_auth_fail_rate_limit", "type": "int", "min": 0, "allow_unlimited": True, "default": 10, "category": "limits"},
    {"key": "ws_auth_anon_fail_rate_limit", "type": "int", "min": 0, "allow_unlimited": True, "default": 30, "category": "limits"},
    {"key": "ws_msg_rate_limit", "type": "int", "min": 0, "allow_unlimited": True, "default": 10, "category": "limits"},
    {"key": "http_login_fail_rate_limit", "type": "int", "min": 0, "allow_unlimited": True, "default": 10, "category": "limits"},
    {"key": "http_login_anon_fail_rate_limit", "type": "int", "min": 0, "allow_unlimited": True, "default": 30, "category": "limits"},
    {"key": "ws_hotpath_merged", "type": "bool", "default": True, "category": "general"},
    {"key": "ws_permessage_deflate", "type": "bool", "default": False, "category": "general"},
    {"key": "edge_bridge_port", "type": "int", "min": 0, "default": 0, "category": "network"},
    {"key": "edge_bridge_secret", "type": "str", "default": "", "category": "network"},
    {"key": "hot_cache_ttl_seconds", "type": "int", "min": 0, "allow_unlimited": True, "default": 30, "category": "general"},
    {"key": "allow_register", "type": "bool", "default": True, "category": "security"},
    {"key": "invite_fail_rate_limit", "type": "int", "min": 0, "default": 10, "category": "limits"},
    {"key": "legal", "type": "object", "default": default_legal(), "category": "compliance"},
    {"key": "registration_mode", "type": "enum", "options": list(REGISTRATION_MODES), "default": DEFAULT_REGISTRATION_MODE, "category": "security"},
    {"key": "community_mode", "type": "enum", "options": list(COMMUNITY_MODES), "default": DEFAULT_COMMUNITY_MODE, "category": "community"},
    {"key": "group_create_policy", "type": "enum", "options": list(GROUP_CREATE_POLICIES), "default": DEFAULT_GROUP_CREATE_POLICY, "category": "community"},
    {"key": "external_auth_url", "type": "str", "default": "", "category": "security"},
    {"key": "platform_auth_enabled", "type": "bool", "default": False, "category": "security"},
    {"key": "platform_auth_issuer", "type": "str", "default": "", "category": "security"},
    {"key": "platform_auth_allow_ips", "type": "str", "default": "127.0.0.1,::1", "category": "security"},
    {"key": "platform_auth_shared_token", "type": "str", "default": "", "category": "security"},
    {"key": "features", "type": "object", "default": FEATURE_DEFAULTS, "category": "features"},
    {"key": "theme", "type": "object", "default": default_theme(), "category": "appearance"},
]


def get_settings_spec():
    return copy.deepcopy(SETTINGS_SPEC)


def normalize_default_join_targets(raw):
    if raw is None:
        return []
    if isinstance(raw, str):
        raw = raw.replace(',', ' ').split()
    if not isinstance(raw, list):
        raise ValueError("default_join_targets must be a list")
    targets = []
    for value in raw:
        target = str(value).strip().upper()
        if not re.fullmatch(r"[UG][1-9][0-9]*", target):
            raise ValueError("invalid default join target")
        if target not in targets:
            targets.append(target)
    return targets


# ---- 客户端布局协议 Layout v1 ----
# 区块清单唯一来源：docs/api/layout-blocks.json
_LAYOUT_MANIFEST_PATH = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "docs", "api", "layout-blocks.json"
)
_layout_manifest_cache = None


def layout_manifest():
    global _layout_manifest_cache
    if _layout_manifest_cache is None:
        with open(_LAYOUT_MANIFEST_PATH, "r", encoding="utf-8") as handle:
            _layout_manifest_cache = json.load(handle)
    return _layout_manifest_cache


LAYOUT_SCHEMA = 1
DEFAULT_LAYOUT_VERSION = 1
LAYOUT_BRANCHES = ("chat", "announcement", "forum", "account", "admin")
LAYOUT_HOME_VALUES = ("chat", "announcement", "forum", "account")
LAYOUT_VISIBLE_TO = ("all", "member", "admin", "root")
LAYOUT_APP_BAR_ITEMS = ("brand", "title", "search", "account")
LAYOUT_BLOCK_ID_RE = re.compile(r"^[a-z0-9_-]{1,48}\Z")
LAYOUT_STYLE_ID_RE = re.compile(r"^[a-z0-9_-]{1,48}\Z")


class LayoutValidationError(ValueError):
    """布局字段校验错误，带出错字段路径（用于精确回显到管理端）。"""

    def __init__(self, field, message="invalid layout value"):
        super().__init__("{}: {}".format(field, message) if field else message)
        self.field = field
        self.message = message


def default_layout():
    manifest = layout_manifest()
    size_order = list(manifest["size_classes"])
    pages = {}
    for page, spec in manifest["pages"].items():
        allowed = set(spec.get("sizes", [])) | set(spec.get("reserved_sizes", []))
        pages[page] = {size: None for size in size_order if size in allowed}
    return {
        "schema": LAYOUT_SCHEMA,
        "shell": copy.deepcopy(manifest["defaults"]["shell"]),
        "background": copy.deepcopy(manifest["defaults"]["background"]),
        "styles": [],
        "icons": {},
        "pages": pages,
    }


def normalize_layout_version(value):
    if isinstance(value, bool) or not isinstance(value, int):
        return DEFAULT_LAYOUT_VERSION
    if not (1 <= value <= (1 << 62)):
        return DEFAULT_LAYOUT_VERSION
    return value


def _layout_is_int(value):
    return isinstance(value, int) and not isinstance(value, bool)


def _layout_is_number(value):
    return (isinstance(value, (int, float)) and not isinstance(value, bool)
            and math.isfinite(value))


def _layout_text(field, value, max_length, allow_newlines=False):
    if not isinstance(value, str):
        raise LayoutValidationError(field, "must be a string")
    if allow_newlines:
        value = value.replace("\r\n", "\n").replace("\r", "\n")
    value = value.strip()
    if len(value) > max_length:
        raise LayoutValidationError(field, "too long (max {})".format(max_length))
    for char in value:
        code = ord(char)
        if 0xd800 <= code <= 0xdfff:
            raise LayoutValidationError(field, "invalid Unicode character")
        if code == 0x7f or (code < 0x20 and not (
                allow_newlines and char in ("\n", "\t"))):
            raise LayoutValidationError(field, "contains control characters")
    return value


def _layout_url(field, value, max_length=None, bitmap_only=False):
    if max_length is None:
        max_length = layout_manifest()["limits"]["max_url"]
    try:
        url = _theme_url(field, value, max_length)
    except ThemeValidationError as exc:
        raise LayoutValidationError(exc.field, exc.message)
    if bitmap_only and url:
        path = urlsplit(url).path.lower()
        if path.endswith(".svg"):
            raise LayoutValidationError(field, "must be a bitmap image (png/jpeg/webp/gif)")
    return url


def _layout_color(field, value):
    if not isinstance(value, str) or not THEME_COLOR_RE.match(value):
        raise LayoutValidationError(field, "must be #RRGGBB")
    return value


def _layout_int_range(field, value, minimum, maximum):
    if not _layout_is_int(value):
        raise LayoutValidationError(field, "must be an integer")
    if not (minimum <= value <= maximum):
        raise LayoutValidationError(field, "must be between {} and {}".format(minimum, maximum))
    return value


def _layout_branch_list(field, value, require_all=False):
    if not isinstance(value, list):
        raise LayoutValidationError(field, "must be an array")
    out = []
    for index, item in enumerate(value):
        if not isinstance(item, str) or item not in LAYOUT_BRANCHES:
            raise LayoutValidationError("{}[{}]".format(field, index), "unknown branch")
        if item in out:
            raise LayoutValidationError("{}[{}]".format(field, index), "duplicate branch")
        out.append(item)
    if require_all and len(out) != len(LAYOUT_BRANCHES):
        raise LayoutValidationError(field, "must list all branches")
    return out


def _layout_app_bar_items(field, value):
    if not isinstance(value, list):
        raise LayoutValidationError(field, "must be an array")
    out = []
    for index, item in enumerate(value):
        if not isinstance(item, str) or item not in LAYOUT_APP_BAR_ITEMS:
            raise LayoutValidationError("{}[{}]".format(field, index), "unknown app bar item")
        if item in out:
            raise LayoutValidationError("{}[{}]".format(field, index), "duplicate app bar item")
        out.append(item)
    return out


def _validate_shell(raw, base):
    manifest = layout_manifest()
    defaults = manifest["defaults"]["shell"]
    out = copy.deepcopy(base if isinstance(base, dict) else defaults)
    if raw is None:
        return copy.deepcopy(defaults)
    if not isinstance(raw, dict):
        raise LayoutValidationError("shell", "must be an object")
    for key, value in raw.items():
        if key not in ("home", "nav", "app_bar"):
            raise LayoutValidationError("shell.{}".format(key), "unknown field")
        field = "shell.{}".format(key)
        if key == "home":
            if value is None:
                out["home"] = defaults["home"]
            elif not isinstance(value, str) or value not in LAYOUT_BRANCHES:
                raise LayoutValidationError(field, "unknown home branch")
            elif value == "admin":
                raise LayoutValidationError(field, "admin cannot be the home branch")
            else:
                out["home"] = value
        elif key == "nav":
            if value is None:
                out["nav"] = copy.deepcopy(defaults["nav"])
                continue
            if not isinstance(value, dict):
                raise LayoutValidationError(field, "must be an object")
            nav = copy.deepcopy(out.get("nav") if isinstance(out.get("nav"), dict)
                                 else defaults["nav"])
            for nkey, nval in value.items():
                nfield = "{}.{}".format(field, nkey)
                if nkey == "order":
                    nav["order"] = (copy.deepcopy(defaults["nav"]["order"])
                                    if nval is None else _layout_branch_list(nfield, nval, True))
                elif nkey == "hidden":
                    nav["hidden"] = ([] if nval is None
                                     else _layout_branch_list(nfield, nval, False))
                elif nkey == "compact_style":
                    if nval is None:
                        nav["compact_style"] = defaults["nav"]["compact_style"]
                    elif nval not in ("bar",):
                        raise LayoutValidationError(nfield, "must be bar")
                    else:
                        nav["compact_style"] = nval
                elif nkey == "label_mode":
                    if nval is None:
                        nav["label_mode"] = defaults["nav"]["label_mode"]
                    elif nval not in ("always", "selected", "never"):
                        raise LayoutValidationError(nfield, "must be always, selected or never")
                    else:
                        nav["label_mode"] = nval
                elif nkey == "expanded_style":
                    if nval is None:
                        nav["expanded_style"] = defaults["nav"]["expanded_style"]
                    elif nval not in ("rail", "drawer"):
                        raise LayoutValidationError(nfield, "must be rail or drawer")
                    else:
                        nav["expanded_style"] = nval
                else:
                    raise LayoutValidationError(nfield, "unknown field")
            out["nav"] = nav
        else:
            if value is None:
                out["app_bar"] = copy.deepcopy(defaults["app_bar"])
                continue
            if not isinstance(value, dict):
                raise LayoutValidationError(field, "must be an object")
            bar = copy.deepcopy(out.get("app_bar") if isinstance(out.get("app_bar"), dict)
                                else defaults["app_bar"])
            for bkey, bval in value.items():
                bfield = "{}.{}".format(field, bkey)
                if bkey == "mode":
                    if bval is None:
                        bar["mode"] = defaults["app_bar"]["mode"]
                    elif bval not in ("pinned", "floating", "static", "hidden"):
                        raise LayoutValidationError(
                            bfield, "must be pinned, floating, static or hidden")
                    else:
                        bar["mode"] = bval
                elif bkey == "height":
                    if bval is None:
                        bar["height"] = defaults["app_bar"]["height"]
                    elif bval not in ("compact", "normal", "tall"):
                        raise LayoutValidationError(bfield, "must be compact, normal or tall")
                    else:
                        bar["height"] = bval
                elif bkey == "opacity":
                    bar["opacity"] = (defaults["app_bar"]["opacity"] if bval is None
                                      else _layout_int_range(bfield, bval, 20, 100))
                elif bkey == "blur":
                    bar["blur"] = (defaults["app_bar"]["blur"] if bval is None
                                   else _layout_int_range(bfield, bval, 0, 36))
                elif bkey == "border":
                    if bval is None:
                        bar["border"] = defaults["app_bar"]["border"]
                    elif not isinstance(bval, bool):
                        raise LayoutValidationError(bfield, "must be a boolean")
                    else:
                        bar["border"] = bval
                elif bkey == "items":
                    bar["items"] = (copy.deepcopy(defaults["app_bar"]["items"])
                                    if bval is None else _layout_app_bar_items(bfield, bval))
                elif bkey == "hidden_items":
                    bar["hidden_items"] = ([] if bval is None
                                           else _layout_app_bar_items(bfield, bval))
                else:
                    raise LayoutValidationError(bfield, "unknown field")
            out["app_bar"] = bar
    return out


def _normalize_shell(raw):
    defaults = layout_manifest()["defaults"]["shell"]
    out = copy.deepcopy(defaults)
    if not isinstance(raw, dict):
        return out
    for key in ("home", "nav", "app_bar"):
        if key not in raw:
            continue
        if key == "home":
            try:
                out = _validate_shell({"home": raw[key]}, out)
            except LayoutValidationError:
                pass
            continue
        value = raw[key]
        if value is None:
            try:
                out = _validate_shell({key: None}, out)
            except LayoutValidationError:
                pass
            continue
        if not isinstance(value, dict):
            continue
        for subkey, subvalue in value.items():
            try:
                out = _validate_shell({key: {subkey: subvalue}}, out)
            except LayoutValidationError:
                pass
    return out


def _validate_background(raw, base):
    manifest = layout_manifest()
    defaults = manifest["defaults"]["background"]
    out = copy.deepcopy(base if isinstance(base, dict) else defaults)
    if raw is None:
        return copy.deepcopy(defaults)
    if not isinstance(raw, dict):
        raise LayoutValidationError("background", "must be an object")
    for key, value in raw.items():
        field = "background.{}".format(key)
        if key == "image_url":
            out["image_url"] = "" if value is None else _layout_url(field, value)
        elif key == "fit":
            if value is None:
                out["fit"] = defaults["fit"]
            elif value not in ("cover", "contain", "repeat"):
                raise LayoutValidationError(field, "must be cover, contain or repeat")
            else:
                out["fit"] = value
        elif key == "dim":
            out["dim"] = defaults["dim"] if value is None else _layout_int_range(field, value, 0, 100)
        elif key == "blur":
            out["blur"] = defaults["blur"] if value is None else _layout_int_range(field, value, 0, 36)
        elif key == "scale":
            out["scale"] = defaults["scale"] if value is None else _layout_int_range(field, value, 10, 400)
        else:
            raise LayoutValidationError(field, "unknown field")
    return out


def _normalize_background(raw):
    defaults = layout_manifest()["defaults"]["background"]
    out = copy.deepcopy(defaults)
    if not isinstance(raw, dict):
        return out
    for key in ("image_url", "fit", "dim", "blur", "scale"):
        if key not in raw:
            continue
        try:
            out = _validate_background({key: raw[key]}, out)
        except LayoutValidationError:
            pass
    return out


def _default_style(style_id=""):
    return {
        "id": style_id,
        "name": "",
        "bg": "#FFFFFF",
        "accent": "#000000",
        "opacity": 100,
        "blur": 0,
        "radius": None,
        "border": None,
        "shadow": "none",
        "frame": None,
    }


def _validate_style_border(field, value, base=None):
    if value is None:
        return None
    if not isinstance(value, dict):
        raise LayoutValidationError(field, "must be an object or null")
    out = copy.deepcopy(base) if isinstance(base, dict) else {
        "color": "#FFFFFF", "width": 1, "opacity": 100}
    for key, val in value.items():
        kfield = "{}.{}".format(field, key)
        if key == "color":
            out["color"] = _layout_color(kfield, val)
        elif key == "width":
            if not _layout_is_number(val) or not (0 <= val <= 4):
                raise LayoutValidationError(kfield, "must be between 0 and 4")
            out["width"] = val
        elif key == "opacity":
            out["opacity"] = _layout_int_range(kfield, val, 0, 100)
        else:
            raise LayoutValidationError(kfield, "unknown field")
    return out


def _validate_style_frame(field, value, base=None):
    if value is None:
        return None
    if not isinstance(value, dict):
        raise LayoutValidationError(field, "must be an object or null")
    out = copy.deepcopy(base) if isinstance(base, dict) else {
        "image_url": "", "slice": 28, "width": 18, "fill": False}
    for key, val in value.items():
        kfield = "{}.{}".format(field, key)
        if key == "image_url":
            if not isinstance(val, str) or not val.strip():
                raise LayoutValidationError(kfield, "must be a non-empty url")
            out["image_url"] = _layout_url(kfield, val, bitmap_only=True)
        elif key == "slice":
            out["slice"] = _layout_int_range(kfield, val, 1, 64)
        elif key == "width":
            out["width"] = _layout_int_range(kfield, val, 0, 64)
        elif key == "fill":
            if not isinstance(val, bool):
                raise LayoutValidationError(kfield, "must be a boolean")
            out["fill"] = val
        else:
            raise LayoutValidationError(kfield, "unknown field")
    if not out.get("image_url"):
        raise LayoutValidationError(field + ".image_url", "missing required field")
    return out


def _validate_style(field, raw, base=None):
    manifest = layout_manifest()
    limits = manifest["limits"]
    if not isinstance(raw, dict):
        raise LayoutValidationError(field, "must be an object")
    out = copy.deepcopy(base) if isinstance(base, dict) else _default_style()
    for key, value in raw.items():
        kfield = "{}.{}".format(field, key)
        if key == "id":
            if not isinstance(value, str) or not LAYOUT_STYLE_ID_RE.match(value):
                raise LayoutValidationError(kfield, "invalid style id")
            out["id"] = value
        elif key == "name":
            out["name"] = ("" if value is None
                           else _layout_text(kfield, value, limits["max_styles_name"]))
        elif key in ("bg", "accent"):
            out[key] = _layout_color(kfield, value)
        elif key == "opacity":
            out["opacity"] = _layout_int_range(kfield, value, 10, 100)
        elif key == "blur":
            out["blur"] = _layout_int_range(kfield, value, 0, 36)
        elif key == "radius":
            out["radius"] = (None if value is None
                             else _layout_int_range(kfield, value, 0, 40))
        elif key == "border":
            out["border"] = _validate_style_border(kfield, value, out.get("border"))
        elif key == "frame":
            out["frame"] = _validate_style_frame(kfield, value, out.get("frame"))
        elif key == "shadow":
            if value is None:
                out["shadow"] = "none"
            elif value in ("none", "soft", "lifted"):
                out["shadow"] = value
            else:
                raise LayoutValidationError(kfield, "must be none, soft or lifted")
        else:
            raise LayoutValidationError(kfield, "unknown field")
    if not out.get("id"):
        raise LayoutValidationError(field + ".id", "missing required field")
    return out


def _normalize_style(field, raw, base):
    manifest = layout_manifest()
    limits = manifest["limits"]
    out = copy.deepcopy(base)
    if not isinstance(raw, dict):
        return out
    for key, value in raw.items():
        kfield = "{}.{}".format(field, key)
        try:
            if key == "name":
                out["name"] = ("" if value is None
                               else _layout_text(kfield, value, limits["max_styles_name"]))
            elif key in ("bg", "accent"):
                out[key] = _layout_color(kfield, value)
            elif key == "opacity":
                out["opacity"] = _layout_int_range(kfield, value, 10, 100)
            elif key == "blur":
                out["blur"] = _layout_int_range(kfield, value, 0, 36)
            elif key == "radius":
                out["radius"] = (None if value is None
                                 else _layout_int_range(kfield, value, 0, 40))
            elif key == "border":
                out["border"] = _validate_style_border(kfield, value, out.get("border"))
            elif key == "frame":
                out["frame"] = _validate_style_frame(kfield, value, out.get("frame"))
            elif key == "shadow":
                if value is None:
                    out["shadow"] = "none"
                elif value in ("none", "soft", "lifted"):
                    out["shadow"] = value
        except LayoutValidationError:
            pass
    return out


def _normalize_styles(raw_styles):
    limits = layout_manifest()["limits"]
    out = []
    seen = set()
    limit = limits["max_styles"]
    for index, item in enumerate(raw_styles):
        if len(out) >= limit:
            break
        if index >= limit * 4:
            break
        if not isinstance(item, dict):
            continue
        sid = item.get("id")
        if (not isinstance(sid, str) or not LAYOUT_STYLE_ID_RE.match(sid)
                or sid in seen):
            continue
        base = _default_style(sid)
        cleaned = _normalize_style("styles[{}]".format(index), item, base)
        cleaned["id"] = sid
        seen.add(sid)
        out.append(cleaned)
    return out


def _merge_styles(current_styles, raw_styles):
    limits = layout_manifest()["limits"]
    if raw_styles is None:
        return []
    if not isinstance(raw_styles, list):
        raise LayoutValidationError("styles", "must be an array")
    if len(raw_styles) > limits["max_styles"]:
        raise LayoutValidationError(
            "styles", "too many styles (max {})".format(limits["max_styles"]))
    existing = {}
    for item in current_styles or []:
        if isinstance(item, dict) and isinstance(item.get("id"), str):
            existing[item["id"]] = item
    out = []
    seen = set()
    for index, item in enumerate(raw_styles):
        field = "styles[{}]".format(index)
        if not isinstance(item, dict):
            raise LayoutValidationError(field, "must be an object")
        sid = item.get("id")
        if not isinstance(sid, str) or not LAYOUT_STYLE_ID_RE.match(sid):
            raise LayoutValidationError("{}.id".format(field), "invalid style id")
        if sid in seen:
            raise LayoutValidationError("{}.id".format(field), "duplicate style id")
        seen.add(sid)
        out.append(_validate_style(field, item, existing.get(sid)))
    return out


def _param_default(schema):
    ptype = schema.get("type")
    if ptype == "string":
        return schema.get("default", "")
    if ptype == "int":
        return schema.get("default", schema.get("min", 0))
    if ptype == "bool":
        return schema.get("default", False)
    if ptype == "enum":
        return schema.get("default", schema["values"][0])
    if ptype == "style_ref":
        return schema.get("default", "")
    if ptype == "array":
        return copy.deepcopy(schema.get("default", []))
    if ptype == "object":
        return {key: _param_default(sub)
                for key, sub in schema.get("fields", {}).items()}
    return None


def _validate_param_value(field, schema, value, style_ids):
    ptype = schema.get("type")
    if ptype == "string":
        if not isinstance(value, str):
            raise LayoutValidationError(field, "must be a string")
        if "max_length" in schema:
            value = _layout_text(field, value, schema["max_length"],
                                 bool(schema.get("multiline")))
        pattern = schema.get("pattern")
        if pattern and not re.fullmatch(pattern, value):
            raise LayoutValidationError(field, "invalid format")
        return value
    if ptype == "int":
        if not _layout_is_int(value):
            raise LayoutValidationError(field, "must be an integer")
        if "min" in schema and value < schema["min"]:
            raise LayoutValidationError(field, "must be >= {}".format(schema["min"]))
        if "max" in schema and value > schema["max"]:
            raise LayoutValidationError(field, "must be <= {}".format(schema["max"]))
        return value
    if ptype == "bool":
        if not isinstance(value, bool):
            raise LayoutValidationError(field, "must be a boolean")
        return value
    if ptype == "enum":
        if value not in schema.get("values", []):
            raise LayoutValidationError(
                field, "must be one of: " + ", ".join(schema.get("values", [])))
        return value
    if ptype == "style_ref":
        if not isinstance(value, str):
            raise LayoutValidationError(field, "must be a string")
        if value == "":
            return ""
        if value not in style_ids:
            raise LayoutValidationError(field, "unknown style reference")
        return value
    if ptype == "array":
        if not isinstance(value, list):
            raise LayoutValidationError(field, "must be an array")
        max_items = schema.get("max_items", 64)
        if len(value) > max_items:
            raise LayoutValidationError(field, "too many items (max {})".format(max_items))
        out = []
        for index, item in enumerate(value):
            item_field = "{}[{}]".format(field, index)
            item_value = _validate_param_value(item_field, schema["items"], item, style_ids)
            if schema.get("unique") and item_value in out:
                raise LayoutValidationError(item_field, "duplicate item")
            out.append(item_value)
        return out
    if ptype == "object":
        if not isinstance(value, dict):
            raise LayoutValidationError(field, "must be an object")
        fields = schema.get("fields", {})
        out = {key: _param_default(sub) for key, sub in fields.items()}
        for key, sub_value in value.items():
            if key not in fields:
                raise LayoutValidationError("{}.{}".format(field, key), "unknown field")
            out[key] = _validate_param_value(
                "{}.{}".format(field, key), fields[key], sub_value, style_ids)
        return out
    raise LayoutValidationError(field, "unsupported parameter schema")


def _normalize_param_value(field, schema, value, style_ids):
    ptype = schema.get("type")
    if ptype == "object":
        if not isinstance(value, dict):
            return _param_default(schema)
        fields = schema.get("fields", {})
        out = {key: _param_default(sub) for key, sub in fields.items()}
        for key, sub_value in value.items():
            if key in fields:
                out[key] = _normalize_param_value(
                    "{}.{}".format(field, key), fields[key], sub_value, style_ids)
        return out
    try:
        return _validate_param_value(field, schema, value, style_ids)
    except LayoutValidationError:
        return _param_default(schema)


def _validate_params(field, block_spec, raw, style_ids):
    schema = block_spec.get("params") or {}
    out = {key: _param_default(sub) for key, sub in schema.items()}
    if raw is None:
        raw = {}
    if not isinstance(raw, dict):
        raise LayoutValidationError(field, "must be an object")
    for key, value in raw.items():
        if key not in schema:
            raise LayoutValidationError("{}.{}".format(field, key), "unknown field")
        out[key] = _validate_param_value(
            "{}.{}".format(field, key), schema[key], value, style_ids)
    locked = block_spec.get("locked_entries")
    if locked and isinstance(out.get("hidden"), list):
        for item in out["hidden"]:
            if item in locked:
                raise LayoutValidationError(
                    "{}.hidden".format(field),
                    "locked entry cannot be hidden: {}".format(item))
    return out


def _normalize_params(field, block_spec, raw, style_ids):
    schema = block_spec.get("params") or {}
    out = {key: _param_default(sub) for key, sub in schema.items()}
    if not isinstance(raw, dict):
        raw = {}
    for key, value in raw.items():
        if key not in schema:
            continue
        out[key] = _normalize_param_value(
            "{}.{}".format(field, key), schema[key], value, style_ids)
    locked = block_spec.get("locked_entries")
    if locked and isinstance(out.get("hidden"), list):
        out["hidden"] = [item for item in out["hidden"]
                         if isinstance(item, str) and item not in locked]
    return out


def _validate_block(field, raw, size, mode, design_width, spec, style_ids, seen_ids):
    manifest = layout_manifest()
    limits = manifest["limits"]
    if not isinstance(raw, dict):
        raise LayoutValidationError(field, "must be an object")
    common_keys = {"id", "type", "span", "variant", "style", "accent", "bg",
                   "opacity", "blur", "borderless", "visible_to", "title",
                   "params", "overlap"}
    allowed_keys = common_keys | ({"x", "y", "w", "h", "z", "rotate"}
                                  if mode == "free" else set())
    for key in raw:
        if key not in allowed_keys:
            raise LayoutValidationError("{}.{}".format(field, key), "unknown field")
    block_id = raw.get("id")
    if not isinstance(block_id, str) or not LAYOUT_BLOCK_ID_RE.match(block_id):
        raise LayoutValidationError(field + ".id", "invalid block id")
    if block_id in seen_ids:
        raise LayoutValidationError(field + ".id", "duplicate block id")
    seen_ids.add(block_id)
    span = raw.get("span", spec.get("default_span", 12))
    if not _layout_is_int(span) or not (1 <= span <= 12):
        raise LayoutValidationError(field + ".span", "must be an integer between 1 and 12")
    if size == "compact":
        span = 12
    variants = spec.get("variants") or []
    if variants:
        variant = raw.get("variant", variants[0])
        if variant is None:
            variant = variants[0]
        if variant not in variants:
            raise LayoutValidationError(
                field + ".variant", "must be one of: " + ", ".join(variants))
    else:
        variant = raw.get("variant", "")
        if variant is None:
            variant = ""
        if variant != "":
            raise LayoutValidationError(field + ".variant", "unknown variant")
    style = raw.get("style", "")
    if style is None:
        style = ""
    if not isinstance(style, str):
        raise LayoutValidationError(field + ".style", "must be a string")
    if style and style not in style_ids:
        raise LayoutValidationError(field + ".style", "unknown style reference")
    accent = raw.get("accent", "")
    if accent is None:
        accent = ""
    if accent != "":
        accent = _layout_color(field + ".accent", accent)
    bg = raw.get("bg", "")
    if bg is None:
        bg = ""
    if bg != "":
        bg = _layout_color(field + ".bg", bg)
    opacity = raw.get("opacity")
    if opacity is not None:
        opacity = _layout_int_range(field + ".opacity", opacity, 10, 100)
    blur = raw.get("blur")
    if blur is not None:
        blur = _layout_int_range(field + ".blur", blur, 0, 36)
    borderless = raw.get("borderless", False)
    if not isinstance(borderless, bool):
        raise LayoutValidationError(field + ".borderless", "must be a boolean")
    visible_to = raw.get("visible_to", spec.get("default_visible_to", "all"))
    if visible_to is None:
        visible_to = spec.get("default_visible_to", "all")
    if visible_to not in LAYOUT_VISIBLE_TO:
        raise LayoutValidationError(field + ".visible_to", "invalid visibility")
    title = raw.get("title", "")
    if title is None:
        title = ""
    title = _layout_text(field + ".title", title, limits["max_title"])
    params = _validate_params(field + ".params", spec, raw.get("params", {}), style_ids)
    overlap = raw.get("overlap", False)
    if not isinstance(overlap, bool):
        raise LayoutValidationError(field + ".overlap", "must be a boolean")
    if overlap and (mode != "free" or not spec.get("allow_overlap")):
        raise LayoutValidationError(field + ".overlap", "overlap is not allowed for this block")
    result = {
        "id": block_id,
        "type": raw.get("type"),
        "span": span,
        "variant": variant,
        "style": style,
        "accent": accent,
        "bg": bg,
        "opacity": opacity,
        "blur": blur,
        "borderless": borderless,
        "visible_to": visible_to,
        "title": title,
        "params": params,
        "overlap": overlap,
    }
    if mode == "free":
        for coord in ("x", "y", "w", "h"):
            if coord not in raw:
                raise LayoutValidationError("{}.{}".format(field, coord), "missing required field")
        x = raw["x"]
        y = raw["y"]
        w = raw["w"]
        h = raw["h"]
        for name, value in (("x", x), ("y", y), ("w", w), ("h", h)):
            if not _layout_is_number(value):
                raise LayoutValidationError("{}.{}".format(field, name), "must be a number")
        if not (0 <= x <= 100):
            raise LayoutValidationError(field + ".x", "must be between 0 and 100")
        if y < 0:
            raise LayoutValidationError(field + ".y", "must be >= 0")
        if not (0 < w <= 100):
            raise LayoutValidationError(field + ".w", "must be between 0 and 100")
        if h <= 0:
            raise LayoutValidationError(field + ".h", "must be > 0")
        if x + w > 100 + 1e-9:
            raise LayoutValidationError(field + ".w", "x + w must not exceed 100")
        if y + h > limits["max_free_canvas_height"] + 1e-9:
            raise LayoutValidationError(field + ".h", "y + h exceeds max canvas height")
        min_size = spec.get("min_size") or {}
        min_w = min_size.get("w", 0)
        min_h = min_size.get("h", 0)
        w_px = design_width * w / 100.0
        if w_px + 1e-9 < min_w:
            raise LayoutValidationError(field + ".w", "below minimum width {}".format(min_w))
        if h + 1e-9 < min_h:
            raise LayoutValidationError(field + ".h", "below minimum height {}".format(min_h))
        if (size == "compact" and spec.get("full_width_on_compact")
                and abs(w - 100) > 1e-6):
            raise LayoutValidationError(field + ".w", "must be 100 on compact")
        z = raw.get("z", 1)
        if not _layout_is_int(z) or not (1 <= z <= 999):
            raise LayoutValidationError(field + ".z", "must be an integer between 1 and 999")
        rotate = raw.get("rotate", 0)
        if not _layout_is_number(rotate) or not (-180 <= rotate <= 180):
            raise LayoutValidationError(field + ".rotate", "must be between -180 and 180")
        result.update({"x": x, "y": y, "w": w, "h": h, "z": z, "rotate": rotate})
    return result


def _normalize_block(field, raw, size, mode, design_width, block_type, spec,
                     style_ids, seen_ids, index):
    limits = layout_manifest()["limits"]

    def safe(getter, validator, default):
        try:
            return validator(getter())
        except LayoutValidationError:
            return default

    raw_id = raw.get("id")
    block_id = raw_id if (isinstance(raw_id, str) and LAYOUT_BLOCK_ID_RE.match(raw_id)) else None
    if block_id is None or block_id in seen_ids:
        base = block_type
        candidate = "{}-{}".format(base, index)
        while candidate in seen_ids:
            candidate = "{}-x".format(candidate)
        block_id = candidate[:48]
        while block_id in seen_ids:
            block_id = (block_id + "x")[:48]
    seen_ids.add(block_id)
    span = safe(lambda: raw.get("span", spec.get("default_span", 12)),
                lambda v: _layout_int_range("span", v, 1, 12),
                spec.get("default_span", 12))
    if size == "compact":
        span = 12
    variants = spec.get("variants") or []
    if variants:
        variant = raw.get("variant", variants[0])
        if variant not in variants:
            variant = variants[0]
    else:
        variant = ""
    style = raw.get("style", "")
    if not isinstance(style, str) or (style and style not in style_ids):
        style = ""
    accent = raw.get("accent", "")
    if not isinstance(accent, str) or (accent and not THEME_COLOR_RE.match(accent)):
        accent = ""
    bg = raw.get("bg", "")
    if not isinstance(bg, str) or (bg and not THEME_COLOR_RE.match(bg)):
        bg = ""
    opacity = safe(lambda: raw.get("opacity"),
                   lambda v: v if v is None else _layout_int_range("opacity", v, 10, 100),
                   None)
    blur = safe(lambda: raw.get("blur"),
                lambda v: v if v is None else _layout_int_range("blur", v, 0, 36),
                None)
    borderless = raw.get("borderless", False)
    if not isinstance(borderless, bool):
        borderless = False
    visible_to = raw.get("visible_to", spec.get("default_visible_to", "all"))
    if visible_to not in LAYOUT_VISIBLE_TO:
        visible_to = spec.get("default_visible_to", "all")
    title = safe(lambda: raw.get("title", ""),
                 lambda v: "" if v is None else _layout_text("title", v, limits["max_title"]),
                 "")
    params = _normalize_params(field + ".params", spec, raw.get("params", {}), style_ids)
    overlap = raw.get("overlap", False)
    if not isinstance(overlap, bool):
        overlap = False
    if overlap and (mode != "free" or not spec.get("allow_overlap")):
        overlap = False
    result = {
        "id": block_id,
        "type": block_type,
        "span": span,
        "variant": variant,
        "style": style,
        "accent": accent,
        "bg": bg,
        "opacity": opacity,
        "blur": blur,
        "borderless": borderless,
        "visible_to": visible_to,
        "title": title,
        "params": params,
        "overlap": overlap,
    }
    if mode == "free":
        min_size = spec.get("min_size") or {}
        min_w = min_size.get("w", 0)
        min_h = min_size.get("h", 0)
        default_h = spec.get("default_height", max(min_h, 120))
        x = safe(lambda: raw.get("x", 0),
                 lambda v: v if _layout_is_number(v) and 0 <= v <= 100 else 0, 0)
        y = safe(lambda: raw.get("y", 0),
                 lambda v: v if _layout_is_number(v) and v >= 0 else 0, 0)
        w = safe(lambda: raw.get("w", 100),
                 lambda v: v if _layout_is_number(v) and 0 < v <= 100 else 100, 100)
        h = safe(lambda: raw.get("h", default_h),
                 lambda v: v if _layout_is_number(v) and v > 0 else default_h, default_h)
        if h < min_h:
            h = min_h
        needed_w = (min_w * 100.0 / design_width) if design_width else 0
        if w < needed_w:
            w = min(100.0, needed_w)
        if size == "compact" and spec.get("full_width_on_compact"):
            x, w = 0, 100
        if x + w > 100 + 1e-9:
            w = max(0.01, 100 - x)
        max_h = limits["max_free_canvas_height"]
        if y + h > max_h:
            h = max(min_h, max_h - y)
            if y + h > max_h:
                y = 0
                h = min(max_h, max(min_h, default_h))
        z = safe(lambda: raw.get("z", 1),
                 lambda v: v if _layout_is_int(v) and 1 <= v <= 999 else 1, 1)
        rotate = safe(lambda: raw.get("rotate", 0),
                      lambda v: v if _layout_is_number(v) and -180 <= v <= 180 else 0, 0)
        result.update({"x": x, "y": y, "w": w, "h": h, "z": z, "rotate": rotate})
    return result


def _validate_page_size(field, raw, page, size, style_ids):
    manifest = layout_manifest()
    page_spec = manifest["pages"][page]
    limits = manifest["limits"]
    if not isinstance(raw, dict):
        raise LayoutValidationError(field, "must be an object or null")
    for key in raw:
        if key != "slots":
            raise LayoutValidationError("{}.{}".format(field, key), "unknown field")
    if "slots" not in raw or not isinstance(raw["slots"], dict):
        raise LayoutValidationError(field + ".slots", "must be an object")
    slots_raw = raw["slots"]
    for slot_name in slots_raw:
        if slot_name not in page_spec["slots"]:
            raise LayoutValidationError("{}.slots.{}".format(field, slot_name), "unknown slot")
        slot_spec = page_spec["slots"][slot_name]
        if size not in slot_spec.get("sizes", []):
            raise LayoutValidationError(
                "{}.slots.{}".format(field, slot_name), "slot is not available for this size")
    out_slots = {}
    seen_ids = set()
    total = 0
    max_blocks = limits["max_blocks_per_page_size"]
    for slot_name, slot_raw in slots_raw.items():
        slot_spec = page_spec["slots"][slot_name]
        sfield = "{}.slots.{}".format(field, slot_name)
        if isinstance(slot_raw, list):
            mode = "grid"
            blocks_raw = slot_raw
            design_width = None
            block_path = lambda index: "{}[{}]".format(sfield, index)
        elif isinstance(slot_raw, dict):
            for key in slot_raw:
                if key not in ("mode", "blocks", "design_width"):
                    raise LayoutValidationError("{}.{}".format(sfield, key), "unknown field")
            mode = slot_raw.get("mode", "grid")
            block_path = lambda index: "{}.blocks[{}]".format(sfield, index)
            if mode not in ("grid", "free"):
                raise LayoutValidationError(sfield + ".mode", "must be grid or free")
            blocks_raw = slot_raw.get("blocks")
            if not isinstance(blocks_raw, list):
                raise LayoutValidationError(sfield + ".blocks", "must be an array")
            if mode == "grid":
                if "design_width" in slot_raw:
                    raise LayoutValidationError(
                        sfield + ".design_width", "only allowed in free mode")
                design_width = None
            else:
                design_width = slot_raw.get(
                    "design_width", manifest["sizes"][size]["default_design_width"])
                if not _layout_is_int(design_width):
                    raise LayoutValidationError(sfield + ".design_width", "must be an integer")
                if not (limits["min_free_design_width"] <= design_width
                        <= limits["max_free_design_width"]):
                    raise LayoutValidationError(
                        sfield + ".design_width", "must be between {} and {}".format(
                            limits["min_free_design_width"], limits["max_free_design_width"]))
        else:
            raise LayoutValidationError(sfield, "must be an array or object")
        blocks = []
        for index, block_raw in enumerate(blocks_raw):
            if total >= max_blocks:
                raise LayoutValidationError(
                    sfield, "too many blocks (max {})".format(max_blocks))
            bfield = block_path(index)
            if not isinstance(block_raw, dict):
                raise LayoutValidationError(bfield, "must be an object")
            btype = block_raw.get("type")
            if not isinstance(btype, str) or btype not in manifest["blocks"]:
                raise LayoutValidationError(bfield + ".type", "unknown block type")
            if btype not in slot_spec["blocks"]:
                raise LayoutValidationError(
                    bfield + ".type", "block type is not allowed in this slot")
            block = _validate_block(
                bfield, block_raw, size, mode, design_width,
                manifest["blocks"][btype], style_ids, seen_ids)
            blocks.append(block)
            total += 1
        if mode == "grid":
            out_slots[slot_name] = {"mode": "grid", "blocks": blocks}
        else:
            out_slots[slot_name] = {
                "mode": "free", "design_width": design_width, "blocks": blocks}
    for slot_name, slot_spec in page_spec["slots"].items():
        for required_type in slot_spec.get("required", []):
            slot_out = out_slots.get(slot_name)
            types = [block["type"] for block in slot_out["blocks"]] if slot_out else []
            if required_type not in types:
                raise LayoutValidationError(
                    "{}.slots.{}".format(field, slot_name),
                    "missing required block: {}".format(required_type))
    return {"slots": out_slots}


def _normalize_page_size(field, raw, page, size, style_ids):
    manifest = layout_manifest()
    page_spec = manifest["pages"][page]
    limits = manifest["limits"]
    try:
        return _validate_page_size(field, raw, page, size, style_ids)
    except LayoutValidationError:
        pass
    if not isinstance(raw, dict):
        return None
    slots_raw = raw.get("slots")
    if not isinstance(slots_raw, dict):
        return None
    out_slots = {}
    seen_ids = set()
    total = 0
    max_blocks = limits["max_blocks_per_page_size"]
    for slot_name, slot_raw in slots_raw.items():
        slot_spec = page_spec["slots"].get(slot_name)
        if not slot_spec or size not in slot_spec.get("sizes", []):
            continue
        sfield = "{}.slots.{}".format(field, slot_name)
        if isinstance(slot_raw, list):
            mode = "grid"
            blocks_raw = slot_raw
            design_width = None
            block_path = lambda index: "{}[{}]".format(sfield, index)
        elif isinstance(slot_raw, dict):
            mode = slot_raw.get("mode", "grid")
            if mode not in ("grid", "free"):
                mode = "grid"
            block_path = lambda index: "{}.blocks[{}]".format(sfield, index)
            blocks_raw = slot_raw.get("blocks")
            if not isinstance(blocks_raw, list):
                blocks_raw = []
            design_width = slot_raw.get("design_width")
            if mode == "free":
                default_width = manifest["sizes"][size]["default_design_width"]
                if not _layout_is_int(design_width):
                    design_width = default_width
                design_width = max(limits["min_free_design_width"],
                                   min(limits["max_free_design_width"], design_width))
        else:
            continue
        blocks = []
        for index, block_raw in enumerate(blocks_raw):
            if total >= max_blocks:
                break
            if not isinstance(block_raw, dict):
                continue
            btype = block_raw.get("type")
            if not isinstance(btype, str) or btype not in manifest["blocks"]:
                continue
            if btype not in slot_spec["blocks"]:
                continue
            bfield = block_path(index)
            block = _normalize_block(
                bfield, block_raw, size, mode, design_width, btype,
                manifest["blocks"][btype], style_ids, seen_ids, index)
            blocks.append(block)
            total += 1
        if mode == "grid":
            out_slots[slot_name] = {"mode": "grid", "blocks": blocks}
        else:
            out_slots[slot_name] = {
                "mode": "free", "design_width": design_width, "blocks": blocks}
    for slot_name, slot_spec in page_spec["slots"].items():
        for required_type in slot_spec.get("required", []):
            slot_out = out_slots.get(slot_name)
            types = [block["type"] for block in slot_out["blocks"]] if slot_out else []
            if required_type not in types:
                return None
    if not out_slots:
        return None
    return {"slots": out_slots}


def _normalize_icons(raw):
    manifest = layout_manifest()
    allowed = set(manifest.get("icon_slots", []))
    out = {}
    if not isinstance(raw, dict):
        return out
    for key, val in raw.items():
        if not isinstance(key, str) or key not in allowed:
            continue
        if not isinstance(val, str) or not val.strip():
            continue
        try:
            url = _layout_url("icons.{}".format(key), val, bitmap_only=True)
        except LayoutValidationError:
            continue
        if url:
            out[key] = url
    return out


def _validate_icons(raw, base):
    manifest = layout_manifest()
    allowed = set(manifest.get("icon_slots", []))
    max_icons = int(manifest.get("limits", {}).get("max_icons", 32))
    if raw is None:
        return {}
    if not isinstance(raw, dict):
        raise LayoutValidationError("icons", "must be an object or null")
    out = copy.deepcopy(base) if isinstance(base, dict) else {}
    for key, val in raw.items():
        kfield = "icons.{}".format(key)
        if not isinstance(key, str) or key not in allowed:
            raise LayoutValidationError(kfield, "unknown icon slot")
        if val is None or (isinstance(val, str) and not val.strip()):
            out.pop(key, None)
            continue
        if not isinstance(val, str):
            raise LayoutValidationError(kfield, "must be a bitmap url string or null")
        out[key] = _layout_url(kfield, val, bitmap_only=True)
    if len(out) > max_icons:
        raise LayoutValidationError("icons", "too many icons")
    return out


def normalize_layout(raw):
    """读取侧：缺失/损坏/非法值逐字段回落默认，不抛异常。"""
    out = default_layout()
    try:
        if not isinstance(raw, dict):
            return out
        schema = raw.get("schema")
        if _layout_is_int(schema) and 1 <= schema <= (1 << 62):
            out["schema"] = schema
        if "shell" in raw:
            out["shell"] = _normalize_shell(raw.get("shell"))
        if "background" in raw:
            out["background"] = _normalize_background(raw.get("background"))
        raw_styles = raw.get("styles")
        out["styles"] = _normalize_styles(raw_styles) if isinstance(raw_styles, list) else []
        raw_icons = raw.get("icons")
        out["icons"] = _normalize_icons(raw_icons) if isinstance(raw_icons, dict) else {}
        style_ids = {style["id"] for style in out["styles"]}
        raw_pages = raw.get("pages")
        if isinstance(raw_pages, dict):
            for page in out["pages"]:
                page_raw = raw_pages.get(page)
                if not isinstance(page_raw, dict):
                    continue
                for size in out["pages"][page]:
                    if size not in page_raw or page_raw[size] is None:
                        continue
                    cleaned = _normalize_page_size(
                        "pages.{}.{}".format(page, size), page_raw[size], page, size, style_ids)
                    if cleaned is not None:
                        out["pages"][page][size] = cleaned
    except Exception:
        return default_layout()
    return out


def _reject_layout_custom_css(node, path):
    if isinstance(node, dict):
        for key, value in node.items():
            child = "{}.{}".format(path, key) if path else str(key)
            normalized = str(key).replace("_", "").lower()
            if normalized in ("customcss", "globalcustomcss"):
                raise LayoutValidationError(child, "custom CSS is not supported")
            _reject_layout_custom_css(value, child)
    elif isinstance(node, list):
        for index, item in enumerate(node):
            _reject_layout_custom_css(item, "{}[{}]".format(path, index))


def validate_layout(raw, current=None):
    """校验并合并 layout 配置，返回完整字典；非法抛 LayoutValidationError。"""
    manifest = layout_manifest()
    limits = manifest["limits"]
    if raw is None:
        return default_layout()
    if not isinstance(raw, dict):
        raise LayoutValidationError("", "layout must be an object")
    _reject_layout_custom_css(raw, "")
    for key in raw:
        if key not in ("schema", "shell", "background", "styles", "icons", "pages"):
            raise LayoutValidationError(str(key), "unknown field")
    base = normalize_layout(current)
    schema = raw.get("schema", LAYOUT_SCHEMA)
    if schema is None:
        schema = LAYOUT_SCHEMA
    if not _layout_is_int(schema) or schema != LAYOUT_SCHEMA:
        raise LayoutValidationError("schema", "unsupported layout schema")
    shell = base["shell"]
    if "shell" in raw:
        shell = _validate_shell(raw.get("shell"), base["shell"])
    background = base["background"]
    if "background" in raw:
        background = _validate_background(raw.get("background"), base["background"])
    if "styles" in raw:
        styles = _merge_styles(base["styles"], raw.get("styles"))
    else:
        styles = copy.deepcopy(base["styles"])
    if "icons" in raw:
        icons = _validate_icons(raw.get("icons"), base.get("icons"))
    else:
        icons = copy.deepcopy(base.get("icons", {}))
    style_ids = {style["id"] for style in styles if isinstance(style, dict) and "id" in style}
    pages = copy.deepcopy(base["pages"])
    if "pages" in raw:
        pages_raw = raw.get("pages")
        if pages_raw is None:
            pages = default_layout()["pages"]
        elif not isinstance(pages_raw, dict):
            raise LayoutValidationError("pages", "must be an object or null")
        else:
            for page, page_raw in pages_raw.items():
                if page not in manifest["pages"]:
                    raise LayoutValidationError("pages.{}".format(page), "unknown page")
                if page_raw is None:
                    pages[page] = {size: None for size in pages[page]}
                    continue
                if not isinstance(page_raw, dict):
                    raise LayoutValidationError(
                        "pages.{}".format(page), "must be an object or null")
                for size, size_raw in page_raw.items():
                    if size not in pages[page]:
                        raise LayoutValidationError(
                            "pages.{}.{}".format(page, size), "unknown size class")
                    if size_raw is None:
                        pages[page][size] = None
                        continue
                    if page == "admin" and size == "compact":
                        raise LayoutValidationError(
                            "pages.admin.compact", "admin compact layout is reserved")
                    pages[page][size] = _validate_page_size(
                        "pages.{}.{}".format(page, size), size_raw, page, size, style_ids)
    result = {
        "schema": schema,
        "shell": shell,
        "background": background,
        "styles": styles,
        "icons": icons,
        "pages": pages,
    }
    try:
        encoded = json.dumps(
            result, ensure_ascii=False, separators=(",", ":"), allow_nan=False
        ).encode("utf-8")
    except (TypeError, ValueError):
        raise LayoutValidationError("", "layout is not serializable")
    if len(encoded) > limits["max_bytes"]:
        raise LayoutValidationError("", "layout exceeds 256KB")
    return result
