import copy
import json
import math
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
