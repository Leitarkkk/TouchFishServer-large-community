"""Directory v1 wire format. Only explicit public fields are ever signed."""

import base64
import json
import re
from urllib.parse import urlsplit

from cryptography.exceptions import UnsupportedAlgorithm
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.asymmetric.rsa import RSAPublicKey

METADATA = ("name", "icon", "base_url", "public_key", "api_min_version")


def public_key_b64(key: Ed25519PrivateKey) -> str:
    return base64.b64encode(key.public_key().public_bytes_raw()).decode("ascii")


def signing_bytes(record: dict) -> bytes:
    fields = {k: record[k] for k in ("code", *METADATA, "issued_at")}
    body = json.dumps(fields, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return b"touchfish/directory/v1\n" + body.encode("utf-8")


def sign_record(row, key: Ed25519PrivateKey, issued_at: int) -> dict:
    record = {k: row[k] for k in ("code", *METADATA)}
    record["issued_at"] = issued_at
    record["signature"] = base64.b64encode(key.sign(signing_bytes(record))).decode("ascii")
    return record


def https_url(value: str, *, origin: bool) -> str:
    if (
        not isinstance(value, str)
        or len(value) > 2048
        or not re.fullmatch(
            r"https://(?:[A-Za-z0-9.-]+|\[[a-fA-F0-9:.]+\])(?::[1-9][0-9]{0,4})?(?:/[A-Za-z0-9._~/%+-]*)?",
            value,
        )
    ):
        raise ValueError("expected an HTTPS URL without credentials, query or fragment")
    url = urlsplit(value)  # also validates bracketed IPv6 literals
    if not url.hostname or not url.hostname.strip(".") or (url.port or 443) > 65535:
        raise ValueError("invalid HTTPS authority")
    if origin:
        if url.path not in ("", "/"):
            raise ValueError("base_url must be an origin")
        return value.rstrip("/")
    return value


def metadata(*, name, base_url, public_key, icon="", api_min_version=5, listed=False):
    if not isinstance(name, str) or not name.strip() or len(name) > 80 or not name.isprintable():
        raise ValueError("expected a printable community name (1–80 characters)")
    if type(api_min_version) is not int or not 1 <= api_min_version <= 65535:
        raise ValueError("invalid api_min_version")
    if type(listed) is not bool:
        raise ValueError("listed must be boolean")
    if not isinstance(public_key, str) or len(public_key) > 4096:
        raise ValueError("invalid public_key")
    try:
        key = serialization.load_pem_public_key(public_key.encode("ascii"))
    except (ValueError, UnsupportedAlgorithm) as exc:
        raise ValueError("invalid community PEM public key") from exc
    if not isinstance(key, RSAPublicKey) or not 2048 <= key.key_size <= 8192:
        raise ValueError("expected a TouchFish RSA public key (2048–8192 bits)")
    pem = key.public_bytes(
        serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo
    )
    return {
        "name": name,
        "icon": "" if icon == "" else https_url(icon, origin=False),
        "base_url": https_url(base_url, origin=True),
        "public_key": pem.decode("ascii"),
        "api_min_version": api_min_version,
        "listed": listed,
    }
