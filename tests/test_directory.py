import base64
import json
import os
import re
import sqlite3
import subprocess
import sys
from contextlib import closing
from pathlib import Path

import pytest
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

from directory_service import (
    DirectoryStore,
    create_app,
    public_key_b64,
    sign_record,
    signing_bytes,
)
from directory_service.__main__ import load_key

VECTOR = json.loads((Path(__file__).parents[1] / "docs/api/directory-v1.json").read_text("utf-8"))
RECORD = VECTOR["record"]
FIELDS = {k: RECORD[k] for k in ("name", "icon", "base_url", "public_key", "api_min_version")}
KEY = Ed25519PrivateKey.from_private_bytes(bytes(range(32)))  # Fixed test key only.


def test_shared_signature_vector():
    record = sign_record({"code": RECORD["code"], **FIELDS}, KEY, RECORD["issued_at"])
    assert public_key_b64(KEY) == VECTOR["directory_key"]
    assert signing_bytes(record) == VECTOR["signed_utf8"].encode("utf-8")
    assert record == RECORD
    replacement = Ed25519PrivateKey.from_private_bytes(bytes(reversed(range(32))))
    assert public_key_b64(replacement) == VECTOR["rotated_directory_key"]
    rotated = sign_record(record, replacement, record["issued_at"])
    assert rotated == {**record, "signature": VECTOR["rotated_signature"]}


def test_resolution_requires_explicit_approval_and_survives_restart(tmp_path):
    db = tmp_path / "directory.db"
    store = DirectoryStore(db)
    code = store.register(**FIELDS)
    client = create_app(db, KEY).test_client()
    path = f"/directory/resolve/{code}"
    assert client.get(path).status_code == 404
    store.approve(code)
    result = client.get(path)
    assert result.status_code == 200
    assert result.headers["Cache-Control"] == "no-store"
    assert result.json == sign_record({**FIELDS, "code": code}, KEY, result.json["issued_at"])
    assert client.post(path).status_code == 405
    assert client.get("/info").status_code == 404
    DirectoryStore(db).offline(code)
    assert client.get(path).status_code == 404


def test_code_generation_retries_conflicts_even_when_offline(tmp_path, monkeypatch):
    store = DirectoryStore(tmp_path / "directory.db")
    original = store.register(**FIELDS)
    assert re.fullmatch("[0-9A-HJKMNP-TV-Z]{8,10}", original)
    store.offline(original)
    attempts = iter((original, original, "A2BZC4D5"))
    monkeypatch.setattr("directory_service.store.generate_code", lambda: next(attempts))
    assert store.register(**FIELDS) == "A2BZC4D5"
    monkeypatch.setattr("directory_service.store.generate_code", lambda: original)
    with pytest.raises(RuntimeError, match="collision"):
        store.register(**FIELDS)
    assert store.resolve(original) is None


def test_dedicated_storage_refuses_unrelated_tables(tmp_path):
    path = tmp_path / "directory.db"
    DirectoryStore(path).register(**FIELDS)
    with closing(sqlite3.connect(path)) as db:
        assert db.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall() == [
            ("communities",)
        ]
        assert {row[1] for row in db.execute("PRAGMA table_info(communities)")} == {
            "code",
            *FIELDS,
            "state",
            "listed",
        }
    other = tmp_path / "chat.db"
    with closing(sqlite3.connect(other)) as db:
        db.execute("CREATE TABLE messages (id INTEGER)")
        with pytest.raises(ValueError, match="dedicated"):
            DirectoryStore(other)
        assert db.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall() == [
            ("messages",)
        ]


def test_listing_requires_opt_in_and_approval_then_checks_policy(tmp_path):
    path = tmp_path / "directory.db"
    store = DirectoryStore(path)
    client = create_app(path, KEY, listing_allowed=lambda _: True).test_client()
    hidden = store.register(**FIELDS)
    store.approve(hidden)
    listed = store.register(**FIELDS, listed=True)
    assert client.get("/directory/list").json == {"records": [], "next_after": None}
    store.approve(listed)
    result = client.get("/directory/list").json
    assert len(result["records"]) == 1
    row = result["records"][0]
    assert row["code"] == listed
    assert set(row) == set(RECORD)
    assert client.get("/directory/list?after=" + listed).json["records"] == []
    assert client.get("/directory/list?after=invalid").status_code == 400
    assert client.get("/directory/resolve/ABC").status_code == 400
    assert client.get("/directory/resolve/12345678").status_code == 404
    assert client.get("/directory/resolve/" + hidden.lower()).json["code"] == hidden
    seen = []
    gated = create_app(path, KEY, listing_allowed=lambda r: seen.append(r) or False).test_client()
    assert gated.get("/directory/list").json["records"] == []
    assert seen == [{"code": listed, **FIELDS}]
    assert gated.get("/directory/resolve/" + listed).status_code == 200
    store.offline(listed)
    assert client.get("/directory/list").json["records"] == []


def test_list_cursor_is_stable_and_bounded(tmp_path, monkeypatch):
    path = tmp_path / "directory.db"
    store = DirectoryStore(path)
    monkeypatch.setattr("directory_service.store.PAGE_SIZE", 2)
    codes = [store.register(**FIELDS, listed=True) for _ in range(3)]
    for code in codes:
        store.approve(code)
    client = create_app(path, KEY, listing_allowed=lambda _: True).test_client()
    page = client.get("/directory/list").json
    assert len(page["records"]) == 2
    end = client.get("/directory/list?after=" + page["next_after"]).json
    assert end["next_after"] is None
    assert [r["code"] for r in page["records"] + end["records"]] == sorted(codes)


@pytest.mark.parametrize(
    "field,value",
    [
        ("name", "  "),
        ("name", "A\nB"),
        ("name", "🐟" * 81),
        ("api_min_version", 0),
        ("api_min_version", True),
        ("api_min_version", "5"),
        ("base_url", "http://fish.example"),
        ("base_url", "https://user@fish.example"),
        ("base_url", "https://@fish.example"),
        ("base_url", "https://fish.example:0"),
        ("base_url", "https://fish.example:70000"),
        ("base_url", "https://fish.example?"),
        ("base_url", "https://fish.example#"),
        ("base_url", "https://fish.example/path"),
        ("base_url", "https://fish%2F.example"),
        ("base_url", "https://fish.example\n"),
        ("icon", "javascript:alert(1)"),
        ("icon", "https://a:***@fish.example/icon"),
        ("public_key", "not a public key"),
        ("public_key", VECTOR["directory_key"]),
        ("listed", "false"),
    ],
)
def test_rejects_bad_public_metadata(tmp_path, field, value):
    store = DirectoryStore(tmp_path / "directory.db")
    with pytest.raises(ValueError):
        store.register(**{**FIELDS, field: value})


def test_update_is_atomic_and_requires_reapproval(tmp_path):
    store = DirectoryStore(tmp_path / "directory.db")
    code = store.register(**FIELDS)
    store.approve(code)
    with pytest.raises(ValueError):
        store.update(code, name="uncommitted", public_key="not a key")
    assert store.resolve(code)["name"] == FIELDS["name"]
    with pytest.raises(ValueError):
        store.update(code, state="approved")
    with pytest.raises(ValueError):
        store.update("AAAAAAAA", name="invalid")
    store.update(code, base_url="https://new.example/", listed=True, icon="")
    assert store.resolve(code) is None
    store.approve(code)
    row = store.resolve(code)
    assert row["base_url"] == "https://new.example"
    assert row["icon"] == ""
    assert row["listed"] == 1
    assert row["name"] == FIELDS["name"]
    assert row["public_key"] == FIELDS["public_key"]


def test_cli_operator_lifecycle_and_key_rotation(tmp_path):
    db = tmp_path / "directory.db"
    first = tmp_path / "old.pem"
    second = tmp_path / "new.pem"
    server_pem = tmp_path / "server.pem"
    server_pem.write_text(FIELDS["public_key"], encoding="ascii")

    def cli(*args, ok=True):
        result = subprocess.run(
            [sys.executable, "-m", "directory_service", "--db", db, *args],
            cwd=Path(__file__).parents[1],
            capture_output=True,
            text=True,
            timeout=30,
        )
        assert (result.returncode == 0) == ok, result.stderr
        assert "Traceback" not in result.stderr
        return result.stdout.strip()

    old = cli("keygen", "--key", first)
    assert len(base64.b64decode(old, validate=True)) == 32
    assert cli("keygen", "--key", first, ok=False) == ""
    assert cli("public-key", "--key", first) == old
    if os.name == "posix":
        assert first.stat().st_mode & 0o777 == 0o600
    cli("public-key", "--key", server_pem, ok=False)
    new = cli("keygen", "--key", second)
    assert old != new
    code = cli(
        "register",
        "--name",
        FIELDS["name"],
        "--base-url",
        FIELDS["base_url"],
        "--public-key-file",
        server_pem,
        "--listed",
    )
    client = create_app(db, load_key(first), listing_allowed=lambda _: True).test_client()
    path = f"/directory/resolve/{code}"
    assert client.get(path).status_code == 404
    cli("approve", code)
    assert client.get("/directory/list").json["records"][0]["code"] == code
    cli("update", code, "--name", "Changed", "--no-listed")
    assert client.get(path).status_code == 404
    cli("approve", code)
    assert client.get("/directory/list").json["records"] == []
    row = client.get(path).json
    assert row["name"] == "Changed"
    assert row["public_key"] == FIELDS["public_key"]
    rotated = create_app(db, load_key(second)).test_client().get(path).json
    assert rotated["signature"] != row["signature"]
    assert rotated["public_key"] == row["public_key"]
    cli("offline", code)
    assert client.get(path).status_code == 404
    cli("approve", "00000000", ok=False)


def test_directory_requires_its_own_ed25519_signer(tmp_path):
    with pytest.raises(ValueError, match="Ed25519"):
        create_app(tmp_path / "directory.db", KEY.public_key())


def test_listing_policy_fails_closed_without_disabling_resolve(tmp_path):
    db = tmp_path / "directory.db"
    store = DirectoryStore(db)
    code = store.register(**FIELDS, listed=True)
    store.approve(code)
    client = create_app(db, KEY, listing_allowed=lambda _: "denied").test_client()
    assert client.get("/directory/list").json["records"] == []

    def unavailable(_):
        raise OSError("policy unavailable")

    client = create_app(db, KEY, listing_allowed=unavailable).test_client()
    response = client.get("/directory/list")
    assert response.status_code == 503
    assert response.json == {"error": "listing_unavailable"}
    assert client.get(f"/directory/resolve/{code}").status_code == 200
