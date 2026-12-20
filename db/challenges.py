"""Shared storage for group and friend request questions in the group database."""

import hmac
import json
from dataclasses import dataclass
import re
import secrets
import time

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
        used_at REAL,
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


def remove_target(cur, scope, target):
    cur.execute('DELETE FROM request_questions WHERE scope = ? AND target_id = ?', (scope, target))
    cur.execute('DELETE FROM join_challenges WHERE scope = ? AND target_id = ?', (scope, target))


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


@dataclass(frozen=True)
class Verdict:
    correct: bool
    message: str
    answers_json: str | None
    remaining: int


MAX_HOURLY = 5
TTL = 600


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

    @staticmethod
    def _remaining(cur, scope, target, uid, now):
        # Issuance reserves a slot; count from submission if a nonce has been used.
        cur.execute('SELECT COUNT(*) FROM join_challenges WHERE scope = ? AND target_id = ? '
                    'AND uid = ? AND COALESCE(used_at, created_at) > ?',
                    (scope, target, uid, now - 3600))
        return max(0, MAX_HOURLY - cur.fetchone()[0])

    def issue(self, scope, target, uid, message):
        # No questions: keep the original admission path read-only until it writes.
        if not self.db.query('SELECT 1 FROM request_questions WHERE scope = ? AND target_id = ? LIMIT 1',
                             (scope, target)):
            return None

        def create(cur, rows):
            if not rows:
                # A concurrent replacement removed the observed rows while we waited.
                # Never turn that into an open admission; the client can start again.
                raise RequestError('challenge_invalid')
            now = time.time()
            cid = secrets.token_hex(32)
            expires = now + TTL
            remaining = self._remaining(cur, scope, target, uid, now)
            if not remaining:
                raise RequestError('rate_limited')
            cur.execute('DELETE FROM join_challenges WHERE created_at <= ?', (now - 3600 - TTL,))
            cur.execute('UPDATE join_challenges SET consumed = 1 WHERE scope = ? AND target_id = ? '
                        'AND uid = ? AND consumed = 0', (scope, target, uid))
            cur.execute('INSERT INTO join_challenges '
                        '(scope, target_id, uid, cid, created_at, expires_at, message) '
                        'VALUES (?, ?, ?, ?, ?, ?, ?)',
                        (scope, target, uid, cid, now, expires, message))
            return {'challenge': cid, 'expires_at': expires, 'attempts_remaining': remaining,
                    'questions': _public(rows)}

        return self._write(scope, target, create)

    def consume(self, scope, target, uid, req):
        cid = req.get('cid')
        if not isinstance(cid, str) or not re.fullmatch('[0-9a-f]{64}', cid):
            raise RequestError('challenge_invalid')

        def check(cur, rows):
            now = time.time()
            manual = req.get('manual', False)
            if type(manual) is not bool or (manual and 'answers' in req):
                raise RequestError('invalid_request')
            cur.execute('UPDATE join_challenges SET consumed = 1, used_at = ?, attempts = ? '
                        'WHERE cid = ? AND scope = ? AND target_id = ? AND uid = ? '
                        'AND consumed = 0 AND expires_at > ?',
                        (now, int(not manual), cid, scope, target, uid, now))
            if cur.rowcount != 1 or not rows:
                raise RequestError('challenge_invalid')
            cur.execute('SELECT message FROM join_challenges WHERE cid = ?', (cid,))
            message = cur.fetchone()[0]
            remaining = self._remaining(cur, scope, target, uid, now)
            if manual:
                return Verdict(False, message, None, remaining)
            answers = req.get('answers')
            if not isinstance(answers, list) or len(answers) != len(rows):
                raise RequestError('invalid_request')
            submitted = {qid: self._digest(qid, mode, value)
                         for (qid, _, mode, _), value in zip(rows, answers)}
            # Compare every answer. No partial scores, no plaintext in the audit record.
            matches = [hmac.compare_digest(submitted[qid], digest) for qid, _, _, digest in rows]
            return Verdict(all(matches), message, json.dumps(submitted), remaining)

        return self._write(scope, target, check)
