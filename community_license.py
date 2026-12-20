"""Offline TouchFish edition checks. See docs/community_license.md."""
import base64
import hashlib
import json
import os
import re
import time
from pathlib import Path
from urllib.parse import urlsplit

from cryptography.exceptions import InvalidSignature, UnsupportedAlgorithm
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from cryptography.hazmat.primitives.serialization import load_pem_public_key

VERSION = "V5"
_BASIC = {"chat", "forum", "basic_theme"}
_PRO = ("ai_summary", "directory_listing", "theme_presets")
_default: tuple[Path, str] | None = None


def bind(port_api: int, pub_pem: bytes | None, *, app=None) -> None:
    """Bind a Flask app or the standalone worker process to its startup key."""
    global _default
    source = None
    if isinstance(pub_pem, bytes) and pub_pem:
        source = (Path("res", str(port_api), "license.json").absolute(),
                  hashlib.sha256(pub_pem).hexdigest())
    if app is None:
        _default = source
    else:
        app.extensions["community_license"] = source


def signature_input(payload: dict) -> bytes:
    return b"TouchFish/license/v1\0" + json.dumps(
        payload, sort_keys=True, separators=(",", ":"), allow_nan=False
    ).encode("ascii")


def _read(path: Path) -> bytes:
    with path.open("rb") as stream:
        data = stream.read(4097)
    if len(data) > 4096:
        raise ValueError("license or key too large")
    return data


def _unique(pairs: list) -> dict:
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("duplicate field")
    return fields


def validate_payload(payload: dict) -> None:
    required = {"version", "edition", "issuer", "instance_fingerprint", "expires_at"}
    if not isinstance(payload, dict) or set(payload) not in (
        required, required | {"listing_origin"}
    ):
        raise ValueError("invalid license fields")
    if payload["version"] != VERSION or payload["edition"] not in ("Community", "Pro"):
        raise ValueError("unsupported version or edition")
    issuer = payload["issuer"]
    if (not isinstance(issuer, str) or not 1 <= len(issuer) <= 80
            or not issuer.isprintable() or issuer != issuer.strip()):
        raise ValueError("invalid issuer")
    if not re.fullmatch(r"[0-9a-f]{64}", payload["instance_fingerprint"]):
        raise ValueError("invalid instance fingerprint")
    if "listing_origin" in payload:
        origin = payload["listing_origin"]
        if (not isinstance(origin, str) or len(origin) > 2048 or not re.fullmatch(
            r"https://(?:[A-Za-z0-9.-]+|\[[a-fA-F0-9:.]+\])(?::[1-9][0-9]{0,4})?", origin
        )):
            raise ValueError("expected an HTTPS community origin, without a trailing slash")
        url = urlsplit(origin)
        if not url.hostname or not url.hostname.strip(".") or (url.port or 443) > 65535:
            raise ValueError("invalid listing origin")
    expiry = payload["expires_at"]
    if type(expiry) is not int or not time.time() < expiry <= 253402300799:
        raise ValueError("expired or invalid license")


def _verify(raw: bytes) -> dict:
    doc = json.loads(raw.decode("utf-8"), object_pairs_hook=_unique)
    if not isinstance(doc, dict) or set(doc) != {"payload", "signature"}:
        raise ValueError("invalid license envelope")
    payload = doc["payload"]
    validate_payload(payload)
    key = load_pem_public_key(_read(Path(os.environ["TOUCHFISH_LICENSE_PUBLIC_KEY"])))
    if not isinstance(key, Ed25519PublicKey):
        raise ValueError("expected Ed25519 issuer key")
    signature = base64.b64decode(doc["signature"], validate=True)
    if base64.b64encode(signature).decode("ascii") != doc["signature"]:
        raise ValueError("invalid signature encoding")
    key.verify(signature, signature_input(payload))
    return payload


_INVALID = (OSError, ValueError, TypeError, KeyError, RecursionError,
            InvalidSignature, UnsupportedAlgorithm)


def _current() -> dict | None:
    from flask import current_app, has_app_context

    source = (current_app.extensions.get("community_license")
              if has_app_context() else _default)
    if source is None:
        return None
    return _load(*source)


def _load(path: Path, fingerprint: str) -> dict | None:
    try:
        payload = _verify(_read(path))
        if payload["instance_fingerprint"] == fingerprint:
            return payload
    except _INVALID:
        pass
    return None


def _pro_enabled(payload: dict | None, name: str) -> bool:
    if not payload or payload["edition"] != "Pro":
        return False
    return name != "directory_listing" or "listing_origin" in payload


def has_feature(name: str) -> bool:
    """Call at point of use, never cache the result across requests or jobs."""
    if name not in _PRO:
        return name in _BASIC
    return _pro_enabled(_current(), name)


def public_info() -> dict:
    """Use one verified snapshot for all fields, never export the proof."""
    payload = _current() or {}
    return {
        "version": VERSION,
        "edition": payload.get("edition", "Community"),
        "issuer": payload.get("issuer"),
        "features": {name: _pro_enabled(payload, name) for name in _PRO},
    }


def listing_allowed(record: dict) -> bool:
    """M3 directory_service.create_app callback, independent of the local edition.

    Only the operator provisions issuer proofs, outside the metadata database.
    A copied RSA key alone cannot authorize a different community origin.
    """
    directory = os.environ.get("TOUCHFISH_DIRECTORY_LICENSES")
    if not directory or not isinstance(record, dict):
        return False
    pem = record.get("public_key")  # M3 supplies canonical ASCII SPKI PEM, including final LF.
    if not isinstance(pem, str) or not pem.isascii() or not 0 < len(pem) <= 4096:
        return False
    fingerprint = hashlib.sha256(pem.encode("ascii")).hexdigest()
    payload = _load(Path(directory) / f"{fingerprint}.json", fingerprint)
    return bool(payload and _pro_enabled(payload, "directory_listing")
                and payload["listing_origin"] == record.get("base_url"))
