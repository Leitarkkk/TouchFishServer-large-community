"""邀请码生成 / 规范化 / HMAC 摘要（TF-006）。

明文只在创建时返回一次；库里只存 HMAC-SHA256(code) 与前缀。HMAC 密钥由服务端
JWT 秘密派生（域分离），因此轮换该秘密会使已发放的邀请码失效。
"""
import hashlib
import hmac
import secrets

# Crockford Base32：去掉 I L O U，避免抄写歧义
CROCKFORD_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
CODE_LENGTH = 10
PREFIX_LENGTH = 4

_TRANSLATE = str.maketrans({"I": "1", "L": "1", "O": "0"})
_DOMAIN = b"touchfish/invite-code/v1"


def generate_code() -> str:
    return "".join(secrets.choice(CROCKFORD_ALPHABET) for _ in range(CODE_LENGTH))


def normalize_code(raw):
    """去空白/连字符、转大写、按 Crockford 规则归并易混字符；非法返回 None。"""
    if not isinstance(raw, str):
        return None
    code = raw.strip().upper().replace("-", "").replace(" ", "").translate(_TRANSLATE)
    if len(code) != CODE_LENGTH or any(ch not in CROCKFORD_ALPHABET for ch in code):
        return None
    return code


def _key(server_secret) -> bytes:
    if isinstance(server_secret, str):
        server_secret = server_secret.encode("utf-8")
    return hmac.new(server_secret, _DOMAIN, hashlib.sha256).digest()


def hash_code(server_secret, code: str) -> str:
    return hmac.new(_key(server_secret), code.encode("ascii"), hashlib.sha256).hexdigest()


def code_prefix(code: str) -> str:
    return code[:PREFIX_LENGTH]
