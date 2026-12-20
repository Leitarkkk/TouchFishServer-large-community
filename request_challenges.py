"""Question management and self-service group/friend admission routes."""
import json

from db.challenges import Questions, RequestError
from error_codes import legacy_bool_text


GROUP = ('chat', 'group_chat')
FRIEND = ('chat', 'friend_request')


def _error(code):
    return json.dumps({'success': False, 'error': code})


def _valid_id(value):
    return type(value) is int and 0 <= value <= 2147483647


def register(api, groups, secret, verify_user, get_user_row, read_config,
             notify_users, format_user_display, run_notification_side_effect,
             users, notifications, notify_user):
    questions = Questions(groups, secret)

    def manage(req, scope, write=False):
        uid = req.get('uid')
        if not _valid_id(uid) or not verify_user(uid, req.get('password', '')):
            return _error('auth_failed')
        target = req.get('gid') if scope == 'group' else req.get('target_id', uid)
        if not _valid_id(target):
            return _error('invalid_request')
        if scope == 'group' and not groups.is_admin(target, uid):
            return _error('forbidden')
        if scope == 'friend' and target != uid:
            return _error('forbidden')
        try:
            if write:
                items = questions.replace(scope, target, req.get('questions'))
            else:
                items = questions.list(scope, target)
            return {'questions': items}
        except RequestError as exc:
            return _error(str(exc))

    @api('/group/questions', methods=['POST'], feature=GROUP)
    def group_questions(req):
        return manage(req, 'group')

    @api('/group/questions/update', methods=['POST'], feature=GROUP)
    def update_group_questions(req):
        return manage(req, 'group', True)

    @api('/group/join', methods=['POST'], feature=GROUP)
    def join_group(req):
        return group_admission(req, False)

    @api('/group/join/answer', methods=['POST'], feature=GROUP)
    def answer_group(req):
        return group_admission(req, True)

    def group_admission(req, answering):
        uid, gid = req.get('uid'), req.get('gid')
        if not _valid_id(gid):
            return _error('invalid_request')
        if not _valid_id(uid) or not verify_user(uid, req.get('password', '')):
            return _error('auth_failed')
        user_row = get_user_row(uid)
        if not user_row or user_row[4] in ('banned', 'pending'):
            return _error('banned')
        settings = groups.get_group_settings(gid)
        if not settings:
            return _error('not_found')
        if groups.is_member(gid, uid):
            return _error('conflict')
        cfg = read_config()
        max_len = cfg.get('max_request_message_length', 200)
        message = str(req.get('message', '') or '').strip()
        if max_len > 0 and len(message) > max_len:
            return _error('request_message_too_long')
        policy = settings['join_policy']
        if policy not in ('open', 'approval'):
            return _error('forbidden')
        limit = cfg.get('single_group_max_people', 200)
        if limit != -1 and groups.count_members(gid) >= limit:
            return _error('unavailable' if policy == 'open' else 'conflict')
        verdict = None
        try:
            if answering:
                verdict = questions.consume('group', gid, uid, req)
                message = verdict.message
            else:
                challenge = questions.issue('group', gid, uid, message)
                if challenge:
                    return challenge
        except RequestError as exc:
            return _error(str(exc))

        def notify_reviewers(event, title, text, **meta):
            run_notification_side_effect(event, lambda: notify_users(
                [settings['creater']] + groups.get_admin_uids(gid), event, title,
                text.format(format_user_display(uid), settings['groupname']),
                sender=uid, meta={'gid': gid, **meta}))

        auto_join = verdict.correct if verdict else policy == 'open'
        if auto_join:
            if not groups.add_member(gid, uid, resolve_pending=answering):
                return _error('unavailable')
            if answering:
                notify_reviewers('group.join.auto', '答题入群', '{} 已答对问题，加入群 {}。')
            return json.dumps({'pending': False})
        rid, created = groups.request_join(gid, uid, message=message,
                                           answers_json=verdict.answers_json if verdict else None)
        if created:
            notify_reviewers('group.join.request', '新的入群申请', '{} 申请加入群 {}。',
                             rid=rid, message=message)
        result = {'rid': rid, 'pending': True}
        if verdict:
            result['attempts_remaining'] = verdict.remaining
        return json.dumps(result)

    @api('/friend/questions', methods=['POST'], feature=FRIEND)
    def friend_questions(req):
        return manage(req, 'friend')

    @api('/friend/questions/update', methods=['POST'], feature=FRIEND)
    def update_friend_questions(req):
        return manage(req, 'friend', True)

    @api('/friend/add_friend', methods=['POST'], feature=FRIEND)
    def add_friend(req):
        return friend_admission(req, False)

    @api('/friend/answer', methods=['POST'], feature=FRIEND)
    def answer_friend(req):
        return friend_admission(req, True)

    def friend_admission(req, answering):
        uid, added = req.get('uid'), req.get('added')
        if not _valid_id(uid) or not verify_user(uid, req.get('password', '')):
            return _error('auth_failed')
        if not _valid_id(added):
            return _error('invalid_request')
        if not users.uid_query(added):
            return _error('not_found')
        message = str(req.get('req_word', '') or '').strip()
        max_len = read_config().get('max_request_message_length', 200)
        if max_len > 0 and len(message) > max_len:
            return _error('request_message_too_long')
        relationship = users.query_relationship(uid, added)
        if uid == added or (relationship and relationship[0][2] == 'friend'):
            return _error('conflict') if answering else legacy_bool_text(False)
        if relationship and (relationship[0][2] == 'blocked' or any(relationship[0][4:6])):
            return _error('friend_blocked')

        def clear_request(receiver, sender):
            run_notification_side_effect('friend.request.clear', lambda:
                notifications.delete_events_by_sender(receiver, 'friend.request', sender))

        try:
            if answering:
                verdict = questions.consume('friend', added, uid, req)
                if verdict.correct:
                    if not users.ensure_friend(uid, added):
                        return _error('friend_blocked')
                    clear_request(added, uid)
                    clear_request(uid, added)
                    notify_user(added, 'friend.accepted', '答题添加好友',
                                '{} 已答对问题，成为你的好友。'.format(format_user_display(uid)),
                                sender=uid)
                    return {'pending': False}
                message = verdict.message
            else:
                challenge = questions.issue('friend', added, uid, message)
                if challenge:
                    return challenge
        except RequestError as exc:
            return _error(str(exc))
        result = users.pending_friend(uid, added, uid, message=message)
        if result == 'blocked':
            return _error('friend_blocked')
        if result in ('created', 'flipped'):
            if result == 'flipped':
                clear_request(added, uid)
            notify_user(added, 'friend.request', '新的好友申请',
                        '{} 请求添加你为好友。'.format(format_user_display(uid)),
                        sender=uid, meta={'message': message})
        if answering:
            if not result:
                return _error('conflict')
            return {'pending': True, 'attempts_remaining': verdict.remaining}
        return legacy_bool_text(result is not None)