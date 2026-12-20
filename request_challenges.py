"""Question management and self-service group/friend admission routes."""
from db.challenges import Questions, RequestError


GROUP = ('chat', 'group_chat')
FRIEND = ('chat', 'friend_request')


def _valid_id(value):
    return type(value) is int and 0 <= value <= 2147483647


def register(api, groups, secret, verify_user):
    questions = Questions(groups, secret)

    def manage(req, scope, write=False):
        uid = req.get('uid')
        if not _valid_id(uid) or not verify_user(uid, req.get('password', '')):
            return {'error': 'auth_failed'}
        target = req.get('gid') if scope == 'group' else req.get('target_id', uid)
        if not _valid_id(target):
            return {'error': 'invalid_request'}
        if scope == 'group' and not groups.is_admin(target, uid):
            return {'error': 'forbidden'}
        if scope == 'friend' and target != uid:
            return {'error': 'forbidden'}
        try:
            if write:
                items = questions.replace(scope, target, req.get('questions'))
            else:
                items = questions.list(scope, target)
            return {'questions': items}
        except RequestError as exc:
            return {'error': str(exc)}

    @api('/group/questions', methods=['POST'], feature=GROUP)
    def group_questions(req):
        return manage(req, 'group')

    @api('/group/questions/update', methods=['POST'], feature=GROUP)
    def update_group_questions(req):
        return manage(req, 'group', True)
