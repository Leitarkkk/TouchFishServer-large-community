"""Reports and decisions. IDs reference other stores; do not trust a client-supplied author."""
import time

from db.tool import Db


class ReportsDb(Db):
    def __init__(self, path, port_api, dialect=None):
        super().__init__(path, port_api, -1, dialect=dialect)
        self.execute("""
            CREATE TABLE IF NOT EXISTS reports (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                reporter_uid INTEGER,
                moderation_mid INTEGER UNIQUE,
                target_type VARCHAR(16) NOT NULL,
                target_id INTEGER NOT NULL,
                fid INTEGER,
                target_uid INTEGER NOT NULL,
                reason TEXT NOT NULL,
                status VARCHAR(16) NOT NULL,
                created_at REAL NOT NULL,
                handled_at REAL,
                action VARCHAR(16)
            )
        """)
        self.execute("CREATE INDEX IF NOT EXISTS idx_reports_owner ON reports (reporter_uid, id)")
        self.execute("CREATE INDEX IF NOT EXISTS idx_reports_queue ON reports (status, id)")
        self.execute("""
            CREATE TABLE IF NOT EXISTS audit_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                report_id INTEGER NOT NULL,
                actor_uid INTEGER NOT NULL,
                target_uid INTEGER NOT NULL,
                target_type VARCHAR(16) NOT NULL,
                target_id INTEGER NOT NULL,
                fid INTEGER,
                action VARCHAR(16) NOT NULL,
                reason TEXT NOT NULL,
                duration_seconds INTEGER,
                created_at REAL NOT NULL,
                outcome VARCHAR(16) NOT NULL,
                punishment_id INTEGER
            )
        """)
        self.execute("CREATE INDEX IF NOT EXISTS idx_audit_user_time "
                     "ON audit_logs (target_uid, created_at)")
        self.execute("CREATE INDEX IF NOT EXISTS idx_audit_time ON audit_logs (created_at)")

    def create(self, reporter_uid, target_type, target_id, target_uid, reason, fid=None):
        return self.execute(
            "INSERT INTO reports (reporter_uid, target_type, target_id, fid, target_uid, "
            "reason, status, created_at) VALUES (?, ?, ?, ?, ?, ?, 'pending', ?)",
            (reporter_uid, target_type, target_id, fid, target_uid, reason, time.time()),
        )

    def page(self, *, reporter_uid=None, status=None, limit=50, before_id=None):
        fields = "id, target_type, target_id, fid, reason, status, created_at, handled_at, action"
        clauses, params = [], []
        if reporter_uid is not None:
            clauses.append("reporter_uid = ?")
            params.append(reporter_uid)
        else:
            fields += ", reporter_uid, target_uid"
        if status:
            clauses.append("status = ?")
            params.append(status)
        items, cursor = self._page("reports", fields, clauses, params, limit, before_id)
        if reporter_uid is None:
            for item in items:
                item["source"] = "moderation" if item["reporter_uid"] is None else "user"
        return items, cursor

    def queue_review(self, mid, sender_uid, reason):
        # A crash between this commit and outbox acknowledgement can replay the job.
        self.execute(
            "INSERT OR IGNORE INTO reports (moderation_mid, target_type, target_id, target_uid, "
            "reason, status, created_at) VALUES (?, 'message', ?, ?, ?, 'pending', ?)",
            (mid, mid, sender_uid, reason, time.time()),
        )

    def _page(self, table, fields, clauses, params, limit, before_id):
        if before_id is not None:
            clauses.append("id < ?")
            params.append(before_id)
        where = " WHERE " + " AND ".join(clauses) if clauses else ""
        rows = self.query(
            "SELECT " + fields + " FROM " + table + where + " ORDER BY id DESC LIMIT ?",
            (*params, limit + 1),
        )
        items = [dict(zip(fields.split(", "), row)) for row in rows[:limit]]
        return items, items[-1]["id"] if len(rows) > limit else None

    def target(self, report_id):
        rows = self.query("SELECT target_type, target_id, fid, target_uid FROM reports WHERE id = ?",
                          (report_id,))
        return rows[0] if rows else None

    def claim(self, report_id, actor_uid, action, reason, duration):
        # The content/penalty stores may be separate SQLite files. Commit the
        # exclusive claim and intent BEFORE calling an irreversible action.
        def operation():
            with self.lock:
                self.cursor.execute(
                    "UPDATE reports SET status = 'processing' WHERE id = ? AND status = 'pending'",
                    (report_id,),
                )
                if self.cursor.rowcount != 1:
                    self.conn.rollback()
                    return None
                self.cursor.execute(
                    "INSERT INTO audit_logs (report_id, actor_uid, target_uid, target_type, "
                    "target_id, fid, action, reason, duration_seconds, created_at, outcome) "
                    "SELECT id, ?, target_uid, target_type, target_id, fid, ?, ?, ?, ?, 'processing' "
                    "FROM reports WHERE id = ?",
                    (actor_uid, action, reason, duration, time.time(), report_id),
                )
                audit_id = self.cursor.lastrowid
                self.conn.commit()
                return audit_id
        return self._execute_with_retry(operation, ambiguous_is_fatal=True)

    def finish(self, report_id, audit_id, action, outcome, punishment_id=None):
        def operation():
            with self.lock:
                self.cursor.execute(
                    "UPDATE audit_logs SET outcome = ?, punishment_id = ? "
                    "WHERE id = ? AND report_id = ? AND outcome = 'processing'",
                    (outcome, punishment_id, audit_id, report_id),
                )
                if self.cursor.rowcount != 1:
                    raise RuntimeError("report claim lost")
                if outcome == "success":
                    status = "dismissed" if action == "dismiss" else "resolved"
                    self.cursor.execute(
                        "UPDATE reports SET status = ?, action = ?, handled_at = ? WHERE id = ?",
                        (status, action, time.time(), report_id),
                    )
                elif outcome == "rejected":
                    self.cursor.execute("UPDATE reports SET status = 'pending' WHERE id = ?", (report_id,))
                # On an ambiguous exception leave the claim visible, never auto-replay.
                self.conn.commit()
        self._execute_with_retry(operation, ambiguous_is_fatal=True)

    def audit(self, *, target_uid=None, actor_uid=None, start=None, end=None,
              limit=50, before_id=None):
        fields = ("id, report_id, actor_uid, target_uid, target_type, target_id, fid, action, "
                  "reason, duration_seconds, created_at, outcome, punishment_id")
        clauses, params = [], []
        for condition, value in (("target_uid = ?", target_uid), ("actor_uid = ?", actor_uid),
                                 ("created_at >= ?", start), ("created_at < ?", end)):
            if value is not None:
                clauses.append(condition)
                params.append(value)
        return self._page("audit_logs", fields, clauses, params, limit, before_id)
