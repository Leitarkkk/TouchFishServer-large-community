import sqlite3

import pytest

import db
from db.dialect import MySQLDialect, PostgreSQLDialect
from db.invite import InviteDb
from community_harness import Harness

EXPECTED_COLUMNS = {
    "id", "code_hash", "code_prefix", "created_by", "created_at", "expires_at",
    "max_uses", "used_count", "bound_gid", "note", "revoked",
}


def _insert(conn, code_hash):
    conn.execute(
        "INSERT INTO invite_codes (code_hash, code_prefix, created_by, created_at, max_uses, used_count, note, revoked)"
        " VALUES (?, 'ABCD', 1, 0, 1, 0, '', 0)", (code_hash,))
    conn.commit()


def test_sqlite_schema_has_required_columns_and_unique_hash(tmp_path):
    path = str(tmp_path / "invite.db")
    store = InviteDb(path, 0)
    try:
        conn = sqlite3.connect(path)
        cols = {row[1] for row in conn.execute("PRAGMA table_info(invite_codes)")}
        assert cols == EXPECTED_COLUMNS
        _insert(conn, "h1")
        with pytest.raises(sqlite3.IntegrityError):
            _insert(conn, "h1")
        _insert(conn, "h2")
        indexes = {row[1]: row[2] for row in conn.execute("PRAGMA index_list(invite_codes)")}
        assert indexes["idx_invite_codes_code_hash"] == 1  # unique
        conn.close()
    finally:
        store.close_all()


def test_migration_is_idempotent_and_keeps_rows(tmp_path):
    path = str(tmp_path / "invite.db")
    store = InviteDb(path, 0)
    conn = sqlite3.connect(path)
    _insert(conn, "keep")
    conn.close()
    store.close_all()
    again = InviteDb(path, 0)
    try:
        assert again.query("SELECT code_hash FROM invite_codes") == [("keep",)]
    finally:
        again.close_all()


@pytest.mark.parametrize("dialect_cls", [MySQLDialect, PostgreSQLDialect])
def test_ddl_translates_for_mysql_and_postgres(dialect_cls):
    ddl = []

    class Capture(InviteDb):
        def __init__(self):
            pass

        def execute(self, command, parameters=None):
            ddl.append(command)

    Capture()._ensure_table()
    dialect = dialect_cls()
    translated = [dialect.prepare_sql(sql)[0] for sql in ddl]
    create = translated[0].upper()
    assert "INVITE_CODES" in create
    if dialect_cls is MySQLDialect:
        assert "AUTO_INCREMENT" in create
        assert "VARCHAR(255)" in create
        assert "DOUBLE" in create
        assert "UNIQUE INDEX" in translated[1].upper()
    else:
        assert "SERIAL" in create or "GENERATED" in create
        assert "DOUBLE PRECISION" in create
        assert "UNIQUE INDEX" in translated[1].upper()


@pytest.mark.parametrize("dialect_cls", [MySQLDialect, PostgreSQLDialect])
def test_timestamp_translation_preserves_string_values(dialect_cls):
    dialect = dialect_cls()
    ddl, _ = dialect.prepare_sql(
        "CREATE TABLE example (created_at REAL, status VARCHAR(12) DEFAULT 'real')")
    assert "DOUBLE" in ddl and "DEFAULT 'real'" in ddl
    query, _ = dialect.prepare_sql("SELECT 'real', 'text real' FROM example")
    assert "SELECT 'real', 'text real'" in query


def test_legacy_database_defaults_to_open_registration():
    h = Harness()  # 没有 registration_mode 的旧配置
    try:
        info = h.client.get("/info").get_json()
        assert info["registration_mode"] == "open"
        assert "invite_codes" in {
            row[0] for row in h.invites.query("SELECT name FROM sqlite_master WHERE type='table'")
        }
    finally:
        h.close()


def test_registration_mode_settings_roundtrip_and_validation():
    h = Harness()
    try:
        uid, pwd = h.make_user("root_user", stat="root")
        res = h.post("/auth/server_settings/update", {"uid": uid, "password": pwd, "registration_mode": "invite"})
        assert res["registration_mode"] == "invite"
        assert h.client.get("/info").get_json()["registration_mode"] == "invite"
        bad = h.post("/auth/server_settings/update", {"uid": uid, "password": pwd, "registration_mode": "closed"})
        assert bad["error"] == "VALIDATION_INVALID_REQUEST"
        assert h.config()["registration_mode"] == "invite"
    finally:
        h.close()
