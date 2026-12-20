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
        self.execute("""
CREATE TABLE IF NOT EXISTS invite_pending_joins (
    uid INTEGER PRIMARY KEY,
    gid INTEGER NOT NULL
)
""")

    # 列顺序固定，新增列只能追加在末尾
    COLUMNS = (
        "id, code_hash, code_prefix, created_by, created_at, expires_at, "
        "max_uses, used_count, bound_gid, note, revoked"
    )

    def create(self, code_hash, code_prefix, created_by, created_at, *,
               expires_at=None, max_uses=1, bound_gid=None, note=""):
        """插入一条邀请码，返回 id；code_hash 冲突（极小概率）抛出 IntegrityError。"""
        self.execute(
            "INSERT INTO invite_codes (code_hash, code_prefix, created_by, created_at, "
            "expires_at, max_uses, used_count, bound_gid, note, revoked) "
            "VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, 0)",
            (code_hash, code_prefix, int(created_by), float(created_at), expires_at,
             int(max_uses), bound_gid, note or ""),
        )
        rows = self.query(
            "SELECT id FROM invite_codes WHERE code_hash = ?", (code_hash,))
        return rows[0][0]

    def get(self, invite_id):
        rows = self.query(
            "SELECT {} FROM invite_codes WHERE id = ?".format(self.COLUMNS), (int(invite_id),))
        return rows[0] if rows else None

    def get_by_hash(self, code_hash):
        rows = self.query(
            "SELECT {} FROM invite_codes WHERE code_hash = ?".format(self.COLUMNS), (code_hash,))
        return rows[0] if rows else None

    def list_codes(self, *, offset=0, limit=50):
        rows = self.query(
            "SELECT {} FROM invite_codes ORDER BY id DESC LIMIT ? OFFSET ?".format(self.COLUMNS),
            (int(limit), int(offset)),
        )
        total = self.query("SELECT COUNT(*) FROM invite_codes")[0][0]
        return rows, total

    def revoke(self, invite_id):
        """停用；返回是否存在（幂等）。后续核销都会检查 revoked=0，因此立即生效。"""
        target_id = int(invite_id)
        def operation():
            with self.lock:
                self.cursor.execute(
                    "SELECT 1 FROM invite_codes WHERE id = ?", (target_id,))
                if self.cursor.fetchone() is None:
                    self.conn.commit()
                    return False
                self.cursor.execute(
                    "UPDATE invite_codes SET revoked = 1 WHERE id = ?", (target_id,))
                self.conn.commit()
                return True
        return self._execute_with_retry(operation)

    def redeem(self, code_hash, now):
        """原子核销一次：单条 UPDATE ... WHERE used_count < max_uses，由数据库保证并发下不超发。

        成功返回邀请码行（used_count 已自增）；不存在/已停用/已过期/已用尽 统一返回 None。
        不使用自动重试模式下的模糊错误，避免重复自增。
        """
        def operation():
            with self.lock:
                self.cursor.execute(
                    "UPDATE invite_codes SET used_count = used_count + 1 "
                    "WHERE code_hash = ? AND revoked = 0 AND used_count < max_uses "
                    "AND (expires_at IS NULL OR expires_at > ?)",
                    (code_hash, float(now)),
                )
                if self.cursor.rowcount != 1:
                    self.conn.rollback()
                    return None
                # Read the row before committing: a failed read must not burn a use.
                self.cursor.execute(
                    "SELECT {} FROM invite_codes WHERE code_hash = ?".format(self.COLUMNS),
                    (code_hash,),
                )
                row = self.cursor.fetchone()
                if row is None:
                    self.conn.rollback()
                    return None
                self.conn.commit()
                return row
        return self._execute_with_retry(operation, ambiguous_is_fatal=True)

    def release(self, invite_id):
        """注册失败回滚一次核销（used_count 不会低于 0）。"""
        def operation():
            with self.lock:
                self.cursor.execute(
                    "UPDATE invite_codes SET used_count = used_count - 1 "
                    "WHERE id = ? AND used_count > 0", (int(invite_id),))
                self.conn.commit()
        # Replaying an uncertain decrement would release another user's slot.
        self._execute_with_retry(operation, ambiguous_is_fatal=True)

    def defer_bound_group(self, uid: int, gid: int):
        """待邮箱激活后自动入群的绑定群记录。"""
        self.execute(
            "INSERT OR REPLACE INTO invite_pending_joins (uid, gid) VALUES (?, ?)",
            (int(uid), int(gid)),
        )

    def pop_pending_bound_group(self, uid: int):
        """取出并删除待激活入群的群 ID；无记录返回 None。"""
        target_uid = int(uid)
        def operation():
            with self.lock:
                self.cursor.execute(
                    "SELECT gid FROM invite_pending_joins WHERE uid = ?",
                    (target_uid,),
                )
                row = self.cursor.fetchone()
                if row is None:
                    self.conn.commit()
                    return None
                self.cursor.execute(
                    "DELETE FROM invite_pending_joins WHERE uid = ?",
                    (target_uid,),
                )
                self.conn.commit()
                return int(row[0])
        return self._execute_with_retry(operation)
