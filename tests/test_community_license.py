"""Exercise the offline gate without any production keys or network access."""
import base64
import hashlib
import json
from pathlib import Path
import socket
import subprocess
import sys
import time
from types import SimpleNamespace

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

import pytest

import community_license as licensing
from community_harness import Harness


@pytest.fixture(autouse=True)
def offline(monkeypatch):
    def forbidden(*args, **kwargs):
        pytest.fail("the license gate must never use DNS or sockets")

    monkeypatch.setattr(socket, "getaddrinfo", forbidden)
    monkeypatch.setattr(socket.socket, "connect", forbidden)
    monkeypatch.delenv("TOUCHFISH_LICENSE_PUBLIC_KEY", raising=False)


def test_community_is_the_safe_default():
    for name in ("chat", "forum", "basic_theme"):
        assert licensing.has_feature(name) is True
    for name in ("ai_summary", "directory_listing", "theme_presets", "future_feature", ""):
        assert licensing.has_feature(name) is False


def sign(key, payload):
    # Independent of the issuer CLI: defines the wire contract.
    message = b"TouchFish/license/v1\0" + json.dumps(
        payload, sort_keys=True, separators=(",", ":")
    ).encode("ascii")
    signature = base64.b64encode(key.sign(message)).decode("ascii")
    return {"payload": payload, "signature": signature}


@pytest.fixture
def issued(monkeypatch, tmp_path):
    key = Ed25519PrivateKey.generate()
    public = tmp_path / "issuer.pem"
    public.write_bytes(key.public_key().public_bytes(
        serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo
    ))
    monkeypatch.setenv("TOUCHFISH_LICENSE_PUBLIC_KEY", str(public))
    instance = b"fixture instance public key"
    payload = {
        "version": "V5", "edition": "Pro", "issuer": "测试发行方",
        "expires_at": int(time.time()) + 600,
        "instance_fingerprint": hashlib.sha256(instance).hexdigest(),
        "listing_origin": "https://fish.example",
    }
    path = tmp_path / "res" / "7001" / "license.json"
    path.parent.mkdir(parents=True)
    path.write_text(json.dumps(sign(key, payload)), encoding="utf-8")
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(licensing, "_default", None, raising=False)
    licensing.bind(7001, instance)
    return SimpleNamespace(path=path, key=key, public=public, payload=payload)


def test_default_directory_checks_live_proof_without_gating_resolution(issued, tmp_path, monkeypatch):
    from directory_service import DirectoryStore, create_app

    vector = Path(__file__).resolve().parents[1] / "docs/api/directory-v1.json"
    record = json.loads(vector.read_text("utf-8"))["record"]
    fields = {k: record[k] for k in ("name", "icon", "base_url", "public_key", "api_min_version")}
    db = tmp_path / "directory.db"
    store = DirectoryStore(db)
    code = store.register(**fields, listed=True)
    store.approve(code)
    client = create_app(db, Ed25519PrivateKey.generate()).test_client()
    proofs = tmp_path / "proofs"
    proofs.mkdir()
    monkeypatch.setenv("TOUCHFISH_DIRECTORY_LICENSES", str(proofs))
    assert client.get("/directory/list").json["records"] == []
    fingerprint = hashlib.sha256(fields["public_key"].encode("ascii")).hexdigest()
    payload = dict(issued.payload, instance_fingerprint=fingerprint, listing_origin=fields["base_url"])
    proof = proofs / f"{fingerprint}.json"
    proof.write_text(json.dumps(sign(issued.key, payload)), encoding="utf-8")
    assert [row["code"] for row in client.get("/directory/list").json["records"]] == [code]
    proof.unlink()
    assert client.get("/directory/list").json["records"] == []
    assert client.get(f"/directory/resolve/{code}").json["code"] == code


def test_pro_uses_only_the_pinned_issuer_and_live_instance(issued):
    for name in ("ai_summary", "directory_listing", "theme_presets", "chat"):
        assert licensing.has_feature(name) is True
    assert licensing.has_feature("future_feature") is False
    licensing.bind(7001, b"another instance")
    assert licensing.has_feature("theme_presets") is False


def test_expiry_exact_boundary_then_renewal_without_restart(issued, monkeypatch):
    deadline = issued.payload["expires_at"]
    monkeypatch.setattr(licensing, "time", SimpleNamespace(time=lambda: deadline - 1))
    assert licensing.has_feature("ai_summary") is True
    monkeypatch.setattr(licensing, "time", SimpleNamespace(time=lambda: deadline))
    for name in ("ai_summary", "directory_listing", "theme_presets"):
        assert licensing.has_feature(name) is False
    assert licensing.has_feature("chat") is True
    renewed = dict(issued.payload, expires_at=deadline + 3600)
    issued.path.write_text(json.dumps(sign(issued.key, renewed)), encoding="utf-8")
    assert licensing.has_feature("ai_summary") is True
    issued.path.unlink()
    assert licensing.has_feature("ai_summary") is False


@pytest.mark.parametrize("field,value", [
    ("edition", "Community"), ("issuer", "Another issuer"), ("version", "V6"),
    ("instance_fingerprint", "0" * 64), ("expires_at", 253402300799),
    ("listing_origin", "https://another.example"),
])
def test_tampered_fields_never_grant_pro(issued, field, value):
    doc = sign(issued.key, issued.payload)
    doc["payload"][field] = value
    issued.path.write_text(json.dumps(doc), encoding="utf-8")
    assert licensing.has_feature("ai_summary") is False
    assert licensing.has_feature("basic_theme") is True


def test_untrusted_or_missing_issuer_never_grants_pro(issued):
    forged = sign(Ed25519PrivateKey.generate(), issued.payload)
    issued.path.write_text(json.dumps(forged), encoding="utf-8")
    assert licensing.has_feature("theme_presets") is False
    issued.path.write_text(json.dumps(sign(issued.key, issued.payload)), encoding="utf-8")
    issued.public.write_bytes(b"not PEM")
    assert licensing.has_feature("theme_presets") is False
    issued.public.unlink()
    assert licensing.has_feature("theme_presets") is False


@pytest.mark.parametrize("change", [
    {"edition": "Unknown"}, {"version": "V4"}, {"issuer": ""}, {"issuer": "   "},
    {"issuer": "bad\nname"}, {"issuer": "\u202eevil"}, {"issuer": "x" * 81},
    {"issuer": []}, {"expires_at": True}, {"expires_at": 2500000000.0},
    {"expires_at": 253402300800}, {"listing_origin": "bad"},
    {"listing_origin": "https://user@fish.example"}, {"listing_origin": "https://fish.example/"},
    {"listing_origin": "https://fish.example:65536"}, {"listing_origin": "http://fish.example"},
    {"features": {"theme_presets": True}},
])
def test_even_signed_malformed_claims_do_not_enable_pro(issued, change):
    doc = sign(issued.key, {**issued.payload, **change})
    issued.path.write_text(json.dumps(doc), encoding="utf-8")
    assert licensing.has_feature("theme_presets") is False


@pytest.mark.parametrize("raw", [b"", b"{}", b"[", b"[" * 2000, b"x" * 4097, b"\xff"])
def test_corrupt_license_downgrades_without_crashing(issued, raw):
    issued.path.write_bytes(raw)
    assert licensing.has_feature("theme_presets") is False
    assert licensing.has_feature("forum") is True


def test_duplicate_claims_rejected_even_if_last_value_is_signed(issued):
    raw = issued.path.read_text(encoding="utf-8")
    issued.path.write_text(raw.replace('"edition":', '"edition": "Community", "edition":'),
                           encoding="utf-8")
    assert licensing.has_feature("theme_presets") is False


def test_listing_policy_matches_signed_origin_and_instance_not_directory_host(issued, monkeypatch):
    record = {"base_url": "https://fish.example", "public_key": "fixture instance public key"}
    licensing.bind(9000, b"independent directory server")
    monkeypatch.delenv("TOUCHFISH_DIRECTORY_LICENSES", raising=False)
    assert licensing.listing_allowed(record) is False
    proofs = issued.public.parent / "proofs"
    proofs.mkdir()
    monkeypatch.setenv("TOUCHFISH_DIRECTORY_LICENSES", str(proofs))
    assert licensing.listing_allowed(record) is False
    proof = proofs / (issued.payload["instance_fingerprint"] + ".json")
    proof.write_bytes(issued.path.read_bytes())
    assert licensing.listing_allowed(record) is True
    assert licensing.listing_allowed({**record, "base_url": "https://other.example"}) is False
    other = "other community public key"
    (proofs / (hashlib.sha256(other.encode()).hexdigest() + ".json")).write_bytes(proof.read_bytes())
    assert licensing.listing_allowed({**record, "public_key": other}) is False
    assert licensing.listing_allowed({}) is False
    for change in ({"expires_at": 1}, {"edition": "Community"}):
        proof.write_text(json.dumps(sign(issued.key, {**issued.payload, **change})), encoding="utf-8")
        assert licensing.listing_allowed(record) is False
    forged = sign(Ed25519PrivateKey.generate(), issued.payload)
    proof.write_text(json.dumps(forged), encoding="utf-8")
    assert licensing.listing_allowed(record) is False
    proof.write_bytes(issued.path.read_bytes())
    assert licensing.listing_allowed(record) is True
    monkeypatch.setattr(licensing, "time", SimpleNamespace(time=lambda: issued.payload["expires_at"]))
    assert licensing.listing_allowed(record) is False


def test_directory_binding_is_optional_for_the_other_pro_features(issued):
    del issued.payload["listing_origin"]
    issued.path.write_text(json.dumps(sign(issued.key, issued.payload)), encoding="utf-8")
    assert licensing.has_feature("ai_summary") is True
    assert licensing.has_feature("directory_listing") is False


@pytest.mark.parametrize("edition", ["Pro", "Community"])
def test_offline_issuer_cli_round_trip(issued, edition):
    private = issued.public.with_name("test-signing.pem")
    private.write_bytes(issued.key.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()
    ))
    cli = Path(__file__).resolve().parents[1] / "issue_license.py"
    args = [sys.executable, str(cli), "--signing-key", str(private),
            "--issuer", issued.payload["issuer"], "--edition", edition,
            "--expires-at", str(issued.payload["expires_at"]),
            "--instance-fingerprint", issued.payload["instance_fingerprint"],
            "--listing-origin", issued.payload["listing_origin"]]
    result = subprocess.run(args, capture_output=True, check=False)
    assert result.returncode == 0, result.stderr
    assert json.loads(result.stdout) == sign(issued.key, dict(issued.payload, edition=edition))
    issued.path.write_bytes(result.stdout)
    assert licensing.has_feature("directory_listing") is (edition == "Pro")
    assert licensing.has_feature("theme_presets") is (edition == "Pro")
    assert licensing.has_feature("basic_theme") is True
    bad = subprocess.run(args + ["--expires-at", "1"], capture_output=True, check=False)
    assert bad.returncode != 0 and not bad.stdout


def test_public_and_root_info_track_live_license_without_exposing_proof(issued, monkeypatch):
    h = Harness(pub_pem=b"fixture instance public key")
    try:
        path = h.config_path.with_name("license.json")
        # A different process default must not bleed into an unlicensed Flask app.
        community = {"version": "V5", "edition": "Community", "issuer": None,
                     "features": {"ai_summary": False, "directory_listing": False,
                                  "theme_presets": False}}
        assert h.client.get("/info").get_json()["license"] == community
        path.write_bytes(issued.path.read_bytes())
        expected = {"version": "V5", "edition": "Pro", "issuer": issued.payload["issuer"],
                    "features": {"ai_summary": True, "directory_listing": True,
                                 "theme_presets": True}}
        current = h.client.get("/info")
        assert current.get_json()["license"] == expected
        assert "no-store" in current.headers["Cache-Control"]
        uid, password = h.make_user("owner", stat="root")
        auth = {"uid": uid, "password": password}
        assert h.post("/auth/server_settings/query", auth)["license"] == expected
        theme = {"colors": {"primary": "#876543"}}
        saved = h.post("/auth/server_settings/update", {**auth, "theme": theme})
        assert saved["license"] == expected
        assert "license" not in h.config()
        before = h.config_path.read_bytes()
        deadline = issued.payload["expires_at"]
        monkeypatch.setattr(licensing, "time", SimpleNamespace(time=lambda: deadline))
        assert h.client.get("/info").get_json()["license"] == community
        assert h.config_path.read_bytes() == before
        assert h.client.get("/client/theme").get_json()["theme"]["colors"]["primary"] == "#876543"
        updated = h.post("/auth/server_settings/update", {
            **auth, "license": expected, "theme": {"brand": {"app_name": "Still usable"}}
        })
        assert updated["license"] == community
        assert updated["theme"]["brand"]["app_name"] == "Still usable"
        assert updated["theme"]["colors"]["primary"] == "#876543"
        assert "license" not in h.config()
    finally:
        h.close()


def test_basic_paths_do_not_depend_on_license_io(issued, monkeypatch):
    def no_read(*args, **kwargs):
        pytest.fail("Community capabilities do not need the license file")

    monkeypatch.setattr(Path, "open", no_read)
    assert licensing.has_feature("chat") is True
    assert licensing.has_feature("forum") is True
    assert licensing.has_feature("basic_theme") is True
    assert licensing.has_feature("not-a-feature") is False


def test_expiry_does_not_block_existing_or_new_groups(issued, monkeypatch):
    h = Harness(pub_pem=b"fixture instance public key")
    try:
        h.config_path.with_name("license.json").write_bytes(issued.path.read_bytes())
        assert h.client.get("/info").get_json()["license"]["edition"] == "Pro"
        uid, password = h.make_user("member")
        auth = {"uid": uid, "password": password}
        before = h.post("/group/create_group", {**auth, "groupname": "Existing group"})
        deadline = issued.payload["expires_at"]
        monkeypatch.setattr(licensing, "time", SimpleNamespace(time=lambda: deadline))
        assert h.client.get("/info").get_json()["license"]["edition"] == "Community"
        after = h.post("/group/create_group", {**auth, "groupname": "New group"})
        assert after["gid"] != before["gid"]
        assert h.groups.query_gid(before["gid"])[0][2] == "Existing group"
    finally:
        h.close()
