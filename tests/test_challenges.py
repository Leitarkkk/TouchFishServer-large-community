import json
import sqlite3
from types import SimpleNamespace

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
    events = []
    app = Harness(contact=SimpleNamespace(
        refresh_config=lambda: None,
        notify_users=lambda items, **_: events.extend(items) or [],
        notify_user=lambda uid, event, **_: events.append((uid, event))))
    app.events = events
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


def join(h, **kwargs):
    return h.post('/group/join', {**h.guest, 'gid': h.gid, **kwargs})


def answer(h, cid, answers=None, **kwargs):
    body = {**h.guest, 'gid': h.gid, 'cid': cid, **kwargs}
    if answers is not None:
        body['answers'] = answers
    return h.post('/group/join/answer', body)


CORRECT = [' PacificOcean ', 'blüe']


def test_correct_group_joins_and_notifies_owner_and_admin(h):
    admin = credentials(h, 'admin')
    h.groups.add_member(h.gid, admin['uid'])
    h.groups.add_admin(h.gid, admin['uid'])
    questions = edit(h, **admin)['questions']
    start = join(h, message='hello')
    assert start['questions'] == questions
    assert start['attempts_remaining'] == 5
    assert not h.groups.is_member(h.gid, h.guest['uid'])
    assert not h.groups.get_join_requests(h.gid)
    cid = start['challenge']
    row = h.groups.query('SELECT expires_at-created_at FROM join_challenges WHERE cid=?', (cid,))
    assert row == [(600.0,)]
    assert answer(h, cid, CORRECT)['pending'] is False
    assert h.groups.is_member(h.gid, h.guest['uid'])
    assert {uid for uid, event in h.events if event['event'] == 'group.join.auto'} == {
        admin['uid'], h.owner['uid']}
    assert 'PacificOcean' not in str(h.events)
    assert h.groups.remove_member(h.gid, h.guest['uid'])
    assert answer(h, cid, CORRECT)['error'] == 'CHALLENGE_INVALID'
    assert not h.groups.is_member(h.gid, h.guest['uid'])


def test_wrong_goes_to_manual_once_then_later_success_resolves_pending(h):
    edit(h)
    start = join(h, message='review me')
    wrong = ['pacificocean', 'blüe']
    result = answer(h, start['challenge'], wrong)
    assert result['pending'] and result['attempts_remaining'] == 4
    assert 'pacificocean' not in str(result)
    assert not h.groups.is_member(h.gid, h.guest['uid'])
    pending = h.post('/group/join_requests', {**h.owner, 'gid': h.gid})
    assert pending[0]['message'] == 'review me'
    assert 'answers_json' not in pending[0] and 'pacificocean' not in str(pending)
    stored = h.groups.query('SELECT answers_json FROM join_requests WHERE rid=?', (result['rid'],))[0][0]
    assert 'pacificocean' not in stored and len(json.loads(stored)) == 2
    assert h.groups.query('SELECT attempts,consumed FROM join_challenges') == [(1, 1)]
    assert answer(h, start['challenge'], CORRECT)['error'] == 'CHALLENGE_INVALID'
    retry = join(h)
    assert retry['attempts_remaining'] == 4
    assert answer(h, retry['challenge'], wrong)['rid'] == result['rid']
    assert [e['event'] for _, e in h.events] == ['group.join.request']
    assert answer(h, join(h)['challenge'], CORRECT)['pending'] is False
    assert not h.groups.get_join_requests(h.gid)


def test_explicit_manual_review_and_invite_policy_recheck(h):
    h.groups.update_settings(h.gid, join_policy='open')
    edit(h)
    start = join(h)
    result = answer(h, start['challenge'], manual=True)
    assert result['pending']
    assert not h.groups.is_member(h.gid, h.guest['uid'])
    assert h.groups.handle_join_request(result['rid'], True)
    assert h.groups.remove_member(h.gid, h.guest['uid'])
    cid = join(h)['challenge']
    h.groups.update_settings(h.gid, join_policy='invite')
    assert answer(h, cid, CORRECT)['error'] == 'PERMISSION_DENIED'
    assert join(h)['error'] == 'PERMISSION_DENIED'


def test_five_hourly_even_with_fresh_challenges_and_edit(h):
    edit(h)
    for remaining in range(5, 0, -1):
        start = join(h)
        assert start['attempts_remaining'] == remaining
        assert answer(h, start['challenge'], ['x', 'y'])['pending']
    edit(h)
    assert join(h)['error'] == 'RATE_LIMITED' and h.last_status == 429
    assert join(h, **credentials(h, 'other'))['attempts_remaining'] == 5
    h.groups.execute('UPDATE join_challenges SET created_at=0, expires_at=600, used_at=1')
    assert join(h)['attempts_remaining'] == 5


def friend_edit(h, **kwargs):
    return h.post('/friend/questions/update', {**h.owner, 'questions': ITEMS, **kwargs})


def friend_start(h, **kwargs):
    return h.post('/friend/add_friend', {**h.guest, 'added': h.owner['uid'],
                                         'req_word': 'hello!', **kwargs})


def friend_answer(h, cid, answers, **kwargs):
    return h.post('/friend/answer', {**h.guest, 'added': h.owner['uid'], 'cid': cid,
                                     'answers': answers, **kwargs})


def test_friend_opt_in_wrong_pending_correct_friends_and_scoped_ownership(h):
    assert friend_edit(h, **h.guest, target_id=h.owner['uid'])['error'] == 'PERMISSION_DENIED'
    items = friend_edit(h)['questions']
    assert h.post('/friend/questions', h.owner)['questions'] == items
    assert h.post('/friend/questions', h.guest)['questions'] == []
    start = friend_start(h)
    assert start['questions'] == items and not h.users.list_pending_requests(h.owner['uid'])
    assert 'PacificOcean' not in str(start)
    assert friend_answer(h, start['challenge'], ['no', 'blüe'])['pending']
    assert h.users.list_pending_requests(h.owner['uid'])[0]['message'] == 'hello!'
    assert not h.users.is_friend(h.owner['uid'], h.guest['uid'])
    allowed = friend_answer(h, friend_start(h)['challenge'], CORRECT)
    assert allowed['pending'] is False
    assert h.users.is_friend(h.owner['uid'], h.guest['uid'])
    assert not h.users.list_pending_requests(h.owner['uid'])
    assert 'PacificOcean' not in str(h.events)


def test_friend_correct_without_previous_request_and_block_recheck(h):
    friend_edit(h)
    cid = friend_start(h)['challenge']
    owner, guest = h.owner['uid'], h.guest['uid']
    assert h.users.set_blocked(owner, guest, owner)
    assert friend_answer(h, cid, CORRECT)['error'] == 'FRIEND_BLOCKED'
    assert friend_start(h)['error'] == 'FRIEND_BLOCKED'
    assert not h.users.is_friend(owner, guest)
    assert h.users.unset_blocked(owner, guest, owner)
    assert friend_answer(h, friend_start(h)['challenge'], CORRECT)['pending'] is False
    assert h.users.is_friend(owner, guest)


def test_no_questions_preserves_legacy_group_and_friend_flows(h):
    assert join(h)['pending'] is True
    h.groups.update_settings(h.gid, join_policy='open')
    assert join(h) == {'pending': False}
    assert friend_start(h).endswith(b'True')
    assert h.users.list_pending_requests(h.owner['uid'])[0]['message'] == 'hello!'


def test_nonce_rejects_other_users_targets_scope_expiry_and_stale_edits(h):
    edit(h)
    friend_edit(h)
    cid = join(h)['challenge']
    assert answer(h, cid, CORRECT, **credentials(h, 'other'))['error'] == 'CHALLENGE_INVALID'
    other = h.groups.create_group(h.owner['uid'], 'another', '', '')
    edit(h, gid=other)
    assert answer(h, cid, CORRECT, gid=other)['error'] == 'CHALLENGE_INVALID'
    assert friend_answer(h, cid, CORRECT)['error'] == 'CHALLENGE_INVALID'
    for malformed in [[], [True, False], CORRECT + ['extra'], [None, 'x'], {'a': 1}]:
        assert answer(h, cid, malformed)['error'] == 'VALIDATION_INVALID_REQUEST'
    h.groups.execute('UPDATE join_challenges SET expires_at=0 WHERE cid=?', (cid,))
    assert answer(h, cid, CORRECT)['error'] == 'CHALLENGE_INVALID'
    changed = join(h)['challenge']
    edit(h)
    assert answer(h, changed, CORRECT)['error'] == 'CHALLENGE_INVALID'
    assert not h.groups.get_join_requests(h.gid)
    assert not h.groups.is_member(h.gid, h.guest['uid'])


def test_concurrent_nonce_consumption_in_two_database_instances(h):
    from concurrent.futures import ThreadPoolExecutor
    from db.challenges import Questions, RequestError
    key = b'test-secret-01234567890123456789'
    edit(h)
    cid = join(h)['challenge']

    def attempt(db):
        try:
            result = Questions(db, key).consume('group', h.gid, h.guest['uid'],
                                                {'cid': cid, 'answers': CORRECT})
            return result.correct
        except RequestError as exc:
            assert str(exc) == 'challenge_invalid'
            return False

    with GroupDb(h.groups.path, h.port_api) as second, ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(attempt, [h.groups, second])) == [False, True]


def test_deleting_targets_cleans_up_questions_and_nonces(h):
    edit(h)
    join(h)
    friend_edit(h)
    friend_start(h)
    assert h.groups.delete_group(h.gid)
    for table in ('request_questions', 'join_challenges'):
        assert h.groups.query('SELECT scope FROM ' + table + ' GROUP BY scope') == [('friend',)]
    h.groups.remove_user_membership(h.owner['uid'])
    assert not h.groups.query('SELECT scope FROM request_questions')
    assert not h.groups.query('SELECT scope FROM join_challenges')


def test_defaults_keep_detailed_error_shape_and_readonly_covers_new_writes(h):
    blocked = join(h, **h.owner)
    assert blocked['error'] == 'CONFLICT' and blocked['success'] is False
    edit(h)
    friend_edit(h)
    cid = join(h)['challenge']
    friend_cid = friend_start(h)['challenge']
    h.punishments.create(h.guest['uid'], 'ban', 'readonly', h.owner['uid'])
    assert answer(h, cid, CORRECT)['error'] == 'account_readonly'
    assert friend_answer(h, friend_cid, CORRECT)['error'] == 'account_readonly'
    assert friend_edit(h, **h.guest)['error'] == 'account_readonly'
    h.punishments.create(h.owner['uid'], 'ban', 'readonly', h.owner['uid'])
    assert edit(h)['error'] == 'account_readonly'
    assert not h.groups.is_member(h.gid, h.guest['uid'])
    assert not h.users.is_friend(h.owner['uid'], h.guest['uid'])


def test_question_edit_mid_issue_never_falls_back_to_open_admission(h, monkeypatch):
    # Under READ COMMITTED a concurrent DELETE+INSERT may hide the locked old rows.
    from db.challenges import Questions
    edit(h)
    h.groups.update_settings(h.gid, join_policy='open')
    write = Questions._write

    def after_delete(self, scope, target, action):
        h.groups.execute('DELETE FROM request_questions')
        return write(self, scope, target, action)

    monkeypatch.setattr(Questions, '_write', after_delete)
    assert join(h)['error'] == 'CHALLENGE_INVALID'
    assert not h.groups.is_member(h.gid, h.guest['uid'])
