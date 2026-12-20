"""邀请码存储（TF-001）。

只保存邀请码的 HMAC（code_hash）与前 N 位明文前缀（code_prefix，仅用于列表展示），
不保存明文。表在三种方言（SQLite / MySQL / PostgreSQL）下均走统一 DDL，由
db.dialect 翻译；老库升级时 CREATE TABLE IF NOT EXISTS 即可，registration_mode
缺省为 open（见 config_utils.SETTINGS_SPEC）。
"""
from db.tool import Db


class InviteDb(Db):
    def __init__(self, path: str, port_api: int, dialect=None):
        super().__init__(path, port_api, -1, dialect=dialect)
        self._ensure_table()

    def _ensure_table(self):
        self.execute("""
CREATE TABLE IF NOT EXISTS invite_codes (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    code_hash   TEXT    NOT NULL UNIQUE,
    code_prefix TEXT    NOT NULL,
    created_by  INTEGER NOT NULL,
    created_at  REAL    NOT NULL,
    expires_at  REAL,
    max_uses    INTEGER NOT NULL DEFAULT 1,
    used_count  INTEGER NOT NULL DEFAULT 0,
    bound_gid   INTEGER,
    note        TEXT,
    revoked     INTEGER NOT NULL DEFAULT 0,
    CHECK (max_uses >= 1 AND used_count >= 0 AND used_count <= max_uses)
)
""")
        self.execute(
            "CREATE UNIQUE INDEX IF NOT EXISTS idx_invite_codes_code_hash "
            "ON invite_codes (code_hash)"
        )
