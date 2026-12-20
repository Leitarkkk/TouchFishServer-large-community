"""Offline TouchFish edition checks. See docs/community_license.md."""
import base64
import hashlib
import json
import os
import re
import time
from pathlib import Path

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
        required, required | {"directory_key_fingerprint"}
    ):
        raise ValueError("invalid license fields")
    if payload["version"] != VERSION or payload["edition"] not in ("Community", "Pro"):
        raise ValueError("unsupported version or edition")
    issuer = payload["issuer"]
    if (not isinstance(issuer, str) or not 1 <= len(issuer) <= 80
            or not issuer.isprintable() or issuer != issuer.strip()):
        raise ValueError("invalid issuer")
    for field in ("instance_fingerprint", "directory_key_fingerprint"):
        if field in payload and not re.fullmatch(r"[0-9a-f]{64}", payload[field]):
            raise ValueError(f"invalid {field}")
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
    return doc


_INVALID = (OSError, ValueError, TypeError, KeyError, RecursionError,
            InvalidSignature, UnsupportedAlgorithm)


def _current() -> dict | None:
    from flask import current_app, has_app_context

    source = (current_app.extensions.get("community_license")
              if has_app_context() else _default)
    if source is None:
        return None
    path, fingerprint = source
    try:
        doc = _verify(_read(path))
        if doc["payload"]["instance_fingerprint"] == fingerprint:
            return doc
    except _INVALID:
        pass
    return None


def _pro_enabled(doc: dict | None, name: str) -> bool:
    if not doc or doc["payload"]["edition"] != "Pro":
        return False
    return name != "directory_listing" or "directory_key_fingerprint" in doc["payload"]


def has_feature(name: str) -> bool:
    """Call at point of use, never cache the result across requests or jobs."""
    if name not in _PRO:
        return name in _BASIC
    return _pro_enabled(_current(), name)


def public_info() -> dict:
    """Use one verified snapshot for all fields, never export the proof."""
    doc = _current()
    payload = doc["payload"] if doc else {}
    return {
        "version": VERSION,
        "edition": payload.get("edition", "Community"),
        "issuer": payload.get("issuer"),
        "features": {name: _pro_enabled(doc, name) for name in _PRO},
    }


def directory_key_fingerprint(public_key: str) -> str:
    """Hash the canonical public key string used to authenticate M3 heartbeats."""
    if not isinstance(public_key, str) or not public_key or len(public_key) > 4096:
        raise ValueError("expected a directory public key")
    return hashlib.sha256(public_key.encode("utf-8")).hexdigest()


def _allows_directory(doc: dict, public_key: str) -> bool:
    return (_pro_enabled(doc, "directory_listing") and
            doc["payload"]["directory_key_fingerprint"] == directory_key_fingerprint(public_key))


def directory_proof(public_key: str) -> str | None:
    """For authenticated heartbeats only. Never include in public discovery."""
    doc = _current()
    try:
        if doc and _allows_directory(doc, public_key):
            return json.dumps(doc, separators=(",", ":"))
    except ValueError:
        pass
    return None


def verify_directory_proof(proof: str, public_key: str) -> bool:
    """Directory side: require an independently pinned issuer and a verified M3 key."""
    if not isinstance(proof, str) or len(proof) > 4096:
        return False
    try:
        return _allows_directory(_verify(proof.encode("ascii")), public_key)
    except _INVALID:
        return False
