"""Shared storage for group and friend request questions in the group database."""

import hmac
import secrets

from db.dialect import SQLiteDialect

SCHEMA = (
    """CREATE TABLE IF NOT EXISTS request_questions (
        qid VARCHAR(32) PRIMARY KEY,
        scope VARCHAR(8) NOT NULL,
        target_id INTEGER NOT NULL,
        sort_order INTEGER NOT NULL,
        prompt VARCHAR(200) NOT NULL,
        answer_digest VARCHAR(64) NOT NULL,
        match_mode VARCHAR(16) NOT NULL,
        UNIQUE(scope, target_id, sort_order)
    )""",
    """CREATE TABLE IF NOT EXISTS join_challenges (
        cid VARCHAR(64) PRIMARY KEY,
        scope VARCHAR(8) NOT NULL,
        target_id INTEGER NOT NULL,
        uid INTEGER NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        expires_at REAL NOT NULL,
        consumed INTEGER NOT NULL DEFAULT 0,
        message TEXT NOT NULL
    )""",
    """CREATE INDEX IF NOT EXISTS idx_join_challenges_user
       ON join_challenges(scope, target_id, uid, created_at)""",
    "CREATE INDEX IF NOT EXISTS idx_join_challenges_created ON join_challenges(created_at)",
)


def migrate(db):
    for statement in SCHEMA:
        db.execute(statement)
    # The dialects map table_info to information_schema on MySQL/PostgreSQL.
    if not any(r[1] == 'answers_json' for r in db.query('PRAGMA table_info(join_requests)')):
        try:
            db.execute('ALTER TABLE join_requests ADD COLUMN answers_json TEXT')
        except db.dialect.DatabaseError:
            # A second worker can finish the same migration between discovery and ALTER.
            db.query('SELECT answers_json FROM join_requests WHERE 1 = 0')


class RequestError(Exception):
    pass


def _text(value, limit):
    if not isinstance(value, str) or not value.strip() or len(value) > limit or '\0' in value:
        raise RequestError('invalid_request')
    try:
        value.encode('utf-8')
    except UnicodeError:
        raise RequestError('invalid_request') from None
    return value.strip()


def _public(rows):
    return [{'qid': qid, 'prompt': prompt, 'match_mode': mode}
            for qid, prompt, mode, _ in rows]


class Questions:
    def __init__(self, db, secret):
        self.db = db
        # Domain separation from token signing. Use a stable server secret across workers.
        if isinstance(secret, str):
            secret = secret.encode()
        self.key = hmac.digest(secret, b'TouchFish/request-questions/v1', 'sha256')

    def _digest(self, qid, mode, value):
        value = _text(value, 200)
        if mode == 'ignore_case':
            value = value.casefold()
        return hmac.new(self.key, (qid + ':' + value).encode(), 'sha256').hexdigest()

    _query = ('SELECT qid, prompt, match_mode, answer_digest FROM request_questions '
              'WHERE scope = ? AND target_id = ? ORDER BY sort_order')

    def list(self, scope, target):
        return _public(self.db.query(self._query, (scope, target)))

    def _write(self, scope, target, action):
        # Serialize edits and nonce transitions for this question set across workers.
        db = self.db

        def operation():
            cur = db.cursor
            if isinstance(db.dialect, SQLiteDialect):
                cur.execute('BEGIN IMMEDIATE')
                cur.execute(self._query, (scope, target))
            else:
                cur.execute(self._query + ' FOR UPDATE', (scope, target))
            result = action(cur, cur.fetchall())
            db.conn.commit()
            return result

        with db.lock:
            return db._execute_with_retry(operation, ambiguous_is_fatal=True)

    def replace(self, scope, target, items):
        if not isinstance(items, list) or len(items) > 5:
            raise RequestError('invalid_request')

        def update(cur, rows):
            old = {qid: (mode, digest) for qid, _, mode, digest in rows}
            new = []
            for item in items:
                if not isinstance(item, dict):
                    raise RequestError('invalid_request')
                qid = item.get('qid')
                if 'qid' in item and (not isinstance(qid, str) or qid not in old):
                    raise RequestError('invalid_request')
                previous, digest = old.pop(qid, ('exact', None))
                mode = item.get('match_mode', previous)
                if mode not in ('exact', 'ignore_case'):
                    raise RequestError('invalid_request')
                prompt = _text(item.get('prompt'), 200)
                qid = qid or secrets.token_hex(16)
                if 'answer' in item:
                    digest = self._digest(qid, mode, item['answer'])
                elif digest is None or previous != mode:
                    raise RequestError('invalid_request')
                new.append((qid, prompt, mode, digest))
            cur.execute('UPDATE join_challenges SET consumed = 1 WHERE scope = ? AND target_id = ?',
                        (scope, target))
            cur.execute('DELETE FROM request_questions WHERE scope = ? AND target_id = ?',
                        (scope, target))
            for pos, row in enumerate(new):
                cur.execute('INSERT INTO request_questions '
                            '(scope, target_id, sort_order, qid, prompt, match_mode, answer_digest) '
                            'VALUES (?, ?, ?, ?, ?, ?, ?)', (scope, target, pos, *row))
            return _public(new)

        return self._write(scope, target, update)
