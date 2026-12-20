"""Standalone TouchFish directory. No dependency on a community database."""

import re
import time
from collections.abc import Callable
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from flask import Flask, jsonify, request

import community_license

from .protocol import public_key_b64, sign_record, signing_bytes
from .store import DirectoryStore

__all__ = ["DirectoryStore", "create_app", "public_key_b64", "sign_record", "signing_bytes"]


_CODE = re.compile(r"[0-9A-HJKMNP-TV-Z]{8,10}", re.ASCII | re.IGNORECASE)


def create_app(
    db_path: Path,
    signing_key: Ed25519PrivateKey,
    *,
    listing_allowed: Callable[[dict], bool] | None = None,
) -> Flask:
    """Default to offline license checks for listing, never for resolution."""
    if listing_allowed is None:
        listing_allowed = community_license.listing_allowed
    if not isinstance(signing_key, Ed25519PrivateKey):
        raise ValueError("expected an Ed25519 directory signing key")
    store = DirectoryStore(db_path)
    app = Flask(__name__, static_folder=None)

    @app.after_request
    def no_cache(response):
        response.headers["Cache-Control"] = "no-store"
        return response

    @app.get("/directory/resolve/<code>")
    def resolve(code):
        if not _CODE.fullmatch(code):
            return jsonify(error="invalid_code"), 400
        row = store.resolve(code.upper())
        if row is None:
            return jsonify(error="not_found"), 404
        return jsonify(sign_record(row, signing_key, int(time.time())))

    @app.get("/directory/list")
    def list_communities():
        after = request.args.get("after", "")
        if after and not _CODE.fullmatch(after):
            return jsonify(error="invalid_cursor"), 400
        try:
            rows, cursor = store.listed(after.upper(), listing_allowed)
        except Exception:
            # A failed local policy must not expose even a partial page.
            app.logger.exception("directory listing unavailable")
            return jsonify(error="listing_unavailable"), 503
        now = int(time.time())
        return jsonify(records=[sign_record(r, signing_key, now) for r in rows], next_after=cursor)

    return app
