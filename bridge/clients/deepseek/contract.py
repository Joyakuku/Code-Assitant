"""DSH plugin v2 wire checks. Only the plugin understands native events."""
import re

from bridge.clients.errors import BridgeUnavailable, ResumePreflightBlocked
from bridge.clients.file_mentions import display_file_mentions
from bridge.features.accounts.draft_identity import draft_identity
from bridge.features.sessions import sketch
from bridge.features.sessions.create import ArchiveNotSent

VERSION = 2
DIGEST = re.compile('[a-f0-9]{64}')
STAMP = re.compile('[a-f0-9]{24}')
LOCKED_ACTIONS = {'send', 'stop', 'respond', 'resume', 'settings', 'access', 'work-mode',
                  'goal', 'compact', 'continue', 'queue-action', 'stop-task'}
ACTIONS = {
    'send': 'send', 'settings': 'models', 'access': 'permissions', 'work-mode': 'plan',
    'goal': 'goal', 'compact': 'compact', 'stop-task': 'tasks', 'archive': 'archive',
    'rename': 'rename', 'organization': 'organization', 'fork': 'fork', 'resume': 'resume',
    'queue-action': 'queue', 'create': 'create', 'continue': 'continue',
    'respond': 'respond', 'stop': 'stop',
}
CAPABILITIES = set(ACTIONS.values()) | {
    'manualModels', 'manualEffort', 'effort', 'attachments', 'projectReferences',
    'skills', 'steer', 'unarchive', 'watch', 'optimisticLock', 'sketch',
    'goalEdit', 'goalPause', 'goalResume', 'goalPauseStops',
}


def require(valid):
    if not valid:
        raise BridgeUnavailable('DSH 插件返回的接入契约无效，请核对插件及运行实例')


def rows(value):
    require(isinstance(value, list) and all(isinstance(item, dict) for item in value))
    return value


def identifier(value):
    return isinstance(value, str) and 0 < len(value) <= 512


def revision(value):
    require(isinstance(value, str) and (not value or DIGEST.fullmatch(value)))
    return value


def capabilities(value, maximum=None):
    require(isinstance(value, dict))
    require(all(type(value[key]) is bool for key in CAPABILITIES.intersection(value)))
    return {key: value.get(key) is True and (maximum is None or maximum.get(key) is True)
            for key in CAPABILITIES}


def check_envelope(value, envelope, sid, action):
    require(type(value.get('contractVersion')) is int and value.pop('contractVersion') == VERSION)
    require(value.pop('instanceId', None) == envelope['instanceId'])
    require(value.get('generation') == envelope['generation'])
    if action != 'web-watch':
        del value['generation']
    if action != 'status':
        require('sid' in value and value.pop('sid') == sid)
    require('records' not in value and 'error' not in value)


def check_status(value, locked):
    require(value.get('connected') is True)
    caps = value.get('capabilities')
    require(isinstance(caps, dict) and caps.get('optimisticLock') is locked)
    value['capabilities'] = capabilities(caps)
    value['projectDirectories'] = value.get('projectDirectories') is True and caps.get('create') is True
    value['createModels'] = value.get('createModels') is True and value['projectDirectories'] and caps.get('models') is True
    if not caps.get('watch'):
        value.pop('webProtocol', None)
    return revision(value.pop('catalogRevision', None))


def _check_web(session):
    state = session['web']
    require(isinstance(state, dict) and isinstance(state.get('version'), str)
            and STAMP.fullmatch(state['version']) and type(state.get('live')) is bool
            and type(state.get('idle')) is bool and 'preview' not in state)
    forms, versions = rows(state.get('forms')), rows(state.get('versions'))
    requests = session['requests']
    require(len(forms) == len(versions) == len(requests))
    for raw, form, version in zip(requests, forms, versions):
        require(type(raw.get('needsInput')) is bool and isinstance(raw.get('input'), dict))
        question = raw['needsInput']
        require(identifier(raw.get('id')) and raw['id'] == form.get('id') == version.get('id')
                and form.get('method') == ('tool/requestUserInput' if question else 'dsh/approval')
                and isinstance(form.get('params'), dict) and form.get('supported') is True
                and isinstance(version.get('version'), str) and STAMP.fullmatch(version['version'])
                and version.get('decisions') == ['accept', 'decline']
                and set(version) == {'id', 'version', 'decisions'})
        if question:
            original = rows(raw['input'].get('questions'))
            expected = []
            for item in original:
                text, detail = item.get('question'), item.get('detail')
                require(identifier(item.get('id')) and isinstance(text, str)
                        and (detail is None or isinstance(detail, str)))
                expected.append({**item, 'question': text + ('\n' + detail if detail else '')})
            require(form['params'] == {**raw['input'], 'questions': expected})
            if raw.get('sketchCreated') and state.get('sketchV1') is True:
                version.update(sketch.grant(form, version['version'], session.get('model'), raw['sketchCreated']))
        else:
            require(form['params'] == {**raw['input'], 'tool': raw.get('tool')})
    session['notFullyIdle'] = not state['idle']


def _check_message(message):
    require(identifier(message.get('id')) and isinstance(message.get('text'), str)
            and message.get('role') in ('assistant', 'user', 'activity', 'reasoning'))
    for field in ('activityInputLength', 'activityOutputOffset'):
        if field in message:
            require(type(message[field]) is int and 0 <= message[field] <= len(message['text']))
    for attachment in rows(message.get('attachments', [])):
        source = attachment.get('_nativeImage')
        require(attachment.get('type') == 'image' and isinstance(source, dict)
                and set(attachment) <= {'type', 'name', '_nativeImage'}
                and set(source) == {'seq', 'part'}
                and all(type(index) is int and index >= 0 for index in source.values()))
    display_file_mentions(message)


def detail(value, sid, maximum, catalog, instance, credential):
    session = value.get('session')
    require(isinstance(session, dict) and session.get('id') == sid and value.get('connected') is True)
    require(isinstance(session.get('model'), str) and isinstance(session.get('cwd'), str)
            and session.get('connectionState') in ('ready', 'detached', 'closed', 'unknown')
            and session.get('status') in ('active', 'idle', 'unknown', 'waiting')
            and type(session.get('runtimeKnown')) is bool)
    # The session and history are forwarded to mobile clients. Internal proofs
    # are consumed only at the envelope level.
    require(set(value) <= {'session', 'connected', 'capabilities', 'steps', 'messages', 'turns',
                           'history', 'ownerRevision', 'catalogRevision', 'readOnly', 'notice'})
    require({'ownerRevision', 'catalogRevision', 'draftAccountIdentity', 'records'}.isdisjoint(session))
    rows(session.get('requests'))
    rows(value.get('steps'))
    history = value.get('history')
    require(isinstance(history, dict) and type(history.get('hasMore')) is bool
            and (not history['hasMore'] or identifier(history.get('before'))))
    for message in rows(value.get('messages')):
        _check_message(message)
    for turn in rows(value.get('turns')):
        require(identifier(turn.get('turnId')) and type(turn.get('sequence')) is int
                and turn['sequence'] >= 0 and turn.get('status') in
                ('inProgress', 'completed', 'interrupted', 'failed'))
    require(value.get('capabilities') == session.get('capabilities'))
    caps = capabilities(value.get('capabilities'), maximum)
    caps['optimisticLock'] = maximum['optimisticLock']
    owner = revision(value.pop('ownerRevision', None))
    require(revision(value.pop('catalogRevision', None)) == catalog)
    if 'web' in session:
        require(maximum['optimisticLock'])
        _check_web(session)
    if (not owner or not catalog or not session['cwd'] or '/' not in session['model']
            or maximum['optimisticLock'] and not session.get('web')):
        value['readOnly'] = True
    if value.get('readOnly') or session.get('readOnly'):
        owner = ''
        caps['send'] = False
    value['draftAccountIdentity'] = draft_identity('deepseek', 'bridge-v2', instance, credential, owner) if owner else ''
    value['capabilities'] = session['capabilities'] = caps
    return owner


def mutating(action, body):
    if action == 'access':
        return 'mode' in body
    if action == 'organization':
        return body.get('operation') == 'set-project'
    return action in ACTIONS


def prepare(action, body, status, catalog, page, owner, expected_account):
    if not catalog:
        raise ResumePreflightBlocked('DSH 模型目录尚未确认')
    proof = {'expectedCatalogRevision': catalog}
    if action == 'create':
        if 'model' in body and not status['createModels']:
            raise ResumePreflightBlocked('当前 DSH 接入不支持预设新会话模型')
        if not status['capabilities']['create']:
            raise ResumePreflightBlocked('当前 DSH 接入不支持新建会话')
        return proof
    session, caps = page['session'], page['capabilities']
    if not owner or expected_account is not None and page['draftAccountIdentity'] != expected_account:
        raise ResumePreflightBlocked('DSH 会话账号已变化，请重新核对')
    if caps['optimisticLock'] and action in LOCKED_ACTIONS:
        if (not session.get('web') or body.get('webVersion') != session['web']['version']
                or body.get('webCwd') != session['cwd'] or body.get('webModel') != session['model']):
            raise ResumePreflightBlocked('DSH 会话版本已变化，请刷新')
    required = {ACTIONS[action]}
    if action == 'send':
        if body.get('mode', 'send') not in ('send', 'queue', 'steer'):
            raise ResumePreflightBlocked('DSH 发送方式无效')
        required.add(body.get('mode', 'send'))
        if body.get('resolvedImages'):
            required.add('attachments')
        if body.get('plugins'):
            required.add('skills')
        if (session['connectionState'] != 'ready' or not session['runtimeKnown']
                or session.get('archived') or body.get('mode', 'send') == 'send' and
                (session['status'] != 'idle' or session['requests'] or session.get('notFullyIdle'))):
            raise ResumePreflightBlocked('DSH 会话尚未就绪')
    if not all(caps.get(key) for key in required):
        raise ResumePreflightBlocked('当前 DSH 会话不支持此操作')
    return {**proof, 'ownerRevision': owner, 'expectedCwd': session['cwd'], 'expectedModel': session['model']}


def result(action, value, sid, body, maximum):
    if action == 'list':
        for session in rows(value.get('sessions')):
            require(identifier(session.get('id')))
            session['capabilities'] = capabilities(session.get('capabilities'), maximum)
    elif action == 'projects':
        rows(value.get('projects'))
    elif action == 'web-watch':
        require(maximum['watch'] and identifier(value.get('version')))
    elif mutating(action, body):
        if action == 'archive' and value.get('archiveNotSent') is True:
            raise ArchiveNotSent(value.get('message') or '原生客户端拒绝归档，操作未发送')
        if action in ('organization', 'rename') and value.get('notSent') is True:
            return
        if action in ('fork', 'create'):
            created = value.get('result')
            require(value.get('status') == 'ready' and isinstance(created, dict)
                    and identifier(created.get('id')) and created['id'] != sid)
        elif action == 'resume':
            require(value.get('status') == 'ready')
        elif action in ('rename', 'organization'):
            require(value.get('status') == 'confirmed')
        elif action == 'send':
            require(value.get('status') in ('queued', 'accepted'))
        else:
            require(value.get('status') == 'accepted')
