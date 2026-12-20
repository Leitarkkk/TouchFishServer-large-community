import json
import sqlite3

import pytest

from community_harness import Harness
from db.dialect import MySQLDialect, PostgreSQLDialect
from db.group import GroupDb


def test_legacy_migration_preserves_pending_and_is_idempotent(tmp_path):
    path = str(tmp_path / 'legacy.db')
    with sqlite3.connect(path) as con:
        con.execute("""CREATE TABLE join_requests (
            rid INTEGER PRIMARY KEY AUTOINCREMENT, gid INTEGER, uid INTEGER,
            inviter_uid INTEGER, status TEXT, request_time REAL)""")
        con.execute("INSERT INTO join_requests VALUES(7, 8, 9, 0, 'pending', 1)")
    con.close()
    for _ in range(2):
        with GroupDb(path, 1) as groups:
            assert groups.query('SELECT rid, answers_json FROM join_requests') == [(7, None)]
            assert groups.query('SELECT scope,target_id,prompt,answer_digest,match_mode FROM request_questions') == []
            assert groups.query('SELECT cid,uid,attempts,expires_at,consumed FROM join_challenges') == []
            assert groups.get_join_requests(8)[0]['rid'] == 7


@pytest.fixture
def h():
    app = Harness()
    try:
        app.owner = credentials(app, 'owner')
        app.guest = credentials(app, 'guest')
        app.gid = app.groups.create_group(app.owner['uid'], 'example', '', '')
        yield app
    finally:
        app.close()


def credentials(h, name):
    uid, pwd = h.make_user(name)
    return {'uid': uid, 'password': pwd}


ITEMS = [{'prompt': ' 海洋 ', 'answer': 'PacificOcean'},
         {'prompt': 'Colour?', 'answer': 'BlÜe', 'match_mode': 'ignore_case'}]


def edit(h, items=ITEMS, **kwargs):
    return h.post('/group/questions/update', {
        **h.owner, 'gid': h.gid, 'questions': items, **kwargs,
    })


def test_only_admin_can_replace_reorder_edit_delete_without_echoing_answers(h):
    query = {'gid': h.gid, **h.owner}
    assert edit(h, **h.guest)['error'] == 'PERMISSION_DENIED'
    assert h.post('/group/questions', {**query, **h.guest})['error'] == 'PERMISSION_DENIED'
    saved = edit(h)['questions']
    assert h.post('/group/questions', query)['questions'] == saved
    assert [q['prompt'] for q in saved] == ['海洋', 'Colour?']
    assert all(set(q) == {'qid', 'prompt', 'match_mode'} for q in saved)
    stored = h.groups.query('SELECT answer_digest FROM request_questions ORDER BY sort_order')
    assert all(len(row[0]) == 64 for row in stored)
    assert 'PacificOcean' not in str(stored)
    changed = [dict(saved[1], prompt='Updated?'), dict(saved[0], answer='Changed')]
    reordered = edit(h, changed)['questions']
    assert [q['prompt'] for q in reordered] == ['Updated?', '海洋']
    assert h.groups.query('SELECT answer_digest FROM request_questions WHERE sort_order=0') == [stored[1]]
    for invalid in (ITEMS * 3, [dict(ITEMS[0], prompt='x' * 201)], [{'prompt': 'empty'}],
                    [dict(saved[0], match_mode='ignore_case')], [dict(saved[0], qid='bad')],
                    [saved[0], saved[0]], [dict(ITEMS[0], match_mode='regex')], None):
        assert edit(h, invalid)['error'] == 'VALIDATION_INVALID_REQUEST'
        assert h.post('/group/questions', query)['questions'] == reordered
    assert edit(h, [])['questions'] == []


@pytest.mark.parametrize('dialect', [MySQLDialect, PostgreSQLDialect])
def test_challenge_ddl_uses_portable_keys_and_high_precision_expiry(dialect):
    from db.challenges import SCHEMA
    ddl = ' '.join(dialect().translate_sql(sql) for sql in SCHEMA)
    assert 'qid VARCHAR(32) PRIMARY KEY' in ddl
    assert 'expires_at DOUBLE' in ddl
    assert 'scope VARCHAR(8)' in ddl


def test_text_server_secret_and_byte_secret_interoperate(h):
    from db.challenges import Questions
    from jwt_tool import load_secret
    key = load_secret(h.port_api)
    Questions(h.groups, key).replace('group', h.gid, ITEMS)
    assert len(Questions(h.groups, key.encode()).list('group', h.gid)) == 2
