"""Read existing projections only. No session acquisition, recovery or control."""
import re
import time

from bridge.api.passive_read import read_page
from bridge.clients.errors import BridgeUnavailable, TemporaryReadFailure
from bridge.features.sessions import sync
from bridge.features.sessions.temporary_session import TemporarySession

ID = r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}'


class Unavailable(ValueError):
    """Foreground verification is required, but local reading remains allowed."""


def _enabled(manager, entry):
    try:
        manager.require_enabled(entry)
    except BridgeUnavailable:
        raise Unavailable() from None
    except ValueError:
        raise PermissionError('接入权限已变化') from None


def _resolve(server, spec):
    sid, host, entry = spec['id'], spec['host'], spec['entry']
    manager = server.desktop_sessions
    parent = spec.get('parent')
    if spec['provider'] == 'deepseek':
        if host != 'local' or parent or entry and not re.fullmatch(r'deepseek:[0-9a-f]{32}', entry):
            raise ValueError('无效的后台接入')
        if entry and manager:
            _enabled(manager, entry)
            with manager.instances.lock:
                manager = manager.instances.children.get(entry)
        if manager is None:
            raise Unavailable()
        _enabled(manager, 'deepseek')
        with manager.read_lock:
            adapter = manager.adapters.get('deepseek')
            if adapter is None or manager.closed.is_set() or manager.binding_changes['deepseek']:
                raise Unavailable()
            return manager, adapter, manager.binding_epochs['deepseek']
    if spec['provider'] != 'codex' or not re.fullmatch(ID, sid):
        raise ValueError('无效的后台会话')
    if parent and (not re.fullmatch(ID, parent) or server.auth.config.get('mode') == 'none'):
        raise PermissionError('侧聊需要核验主聊天和登录权限')
    target = server.bridge
    if host == 'local' and not entry:
        if manager:
            _enabled(manager, 'codex')
    elif re.fullmatch(r'codex:[0-9a-f]{32}', host) and entry in ('', host) and manager:
        _enabled(manager, host)
        with target.entries.lock:
            target = target.entries.bridges.get(host)
    else:
        raise Unavailable()
    if target is None or target.closed.is_set() or not target.local or not target.observation_enabled():
        raise Unavailable()
    members = server.mobile_tasks.members(target)
    if parent and (parent not in members or members[parent]):
        raise PermissionError('主聊天已不可用')
    temporary = target.side_chats.find(sid)
    if temporary:
        if not parent or parent != temporary.parent:
            raise PermissionError('侧聊归属已变化')
        with temporary.condition:
            if temporary.closed or not temporary.ready or temporary.error:
                raise Unavailable()
        session, generation = temporary, None
    else:
        if sid not in members:
            raise KeyError(sid)
        if (members[sid] or None) != parent:
            raise PermissionError('聊天归属已变化')
        with target.lock:
            session = target.live.get(sid)
        if session is None:
            raise Unavailable()
        with session.condition:
            if not session.origin_verified or not session.connected:
                raise Unavailable()
            attached = session.attached_parent or {}
            if attached.get('id') != parent or parent and not attached.get('available'):
                raise PermissionError('侧聊归属已变化')
            generation = (session.control_scope, session.connection_epoch, session.owner,
                          target.accounts.index.get('activeId') if target.accounts else None)
    return target, session, generation


def _verify(server, spec, bound):
    target, session, generation = _resolve(server, spec)
    if target is not bound[0] or session is not bound[1] or generation != bound[2]:
        raise Unavailable()


def source(server, spec):
    bound = _resolve(server, spec)
    target, session, generation = bound
    if spec['provider'] == 'deepseek':
        watch = target.sync_watch_source('deepseek', spec['id'])
        if watch is None:
            raise Unavailable()
        probe = watch[0]
    elif generation is None:
        probe = lambda: session.sequence
    else:
        probe = lambda: (session.sequence, target.store.history_revision(spec['id']))

    def changed():
        _verify(server, spec, bound)
        if spec['provider'] == 'codex':
            # Renew only the existing observed owner. The all-task observer
            # never leases idle sessions or starts a replacement executor.
            with target.lock:
                if generation is not None and target.live.get(spec['id']) is not session:
                    raise Unavailable()
                session.touched = time.monotonic()
        return probe()

    return changed, None, 2


def _display(row):
    value = {key: field for key, field in row.items()
             if key not in ('editMessageId', 'forkMessageId', 'revertMessageId', 'revertStepIndex')}
    if 'attachments' in value:
        value['attachments'] = [{key: item[key] for key in ('type', 'name', 'mime') if key in item}
                                for item in value['attachments']]
    return dict(value, editable=False, forkable=False)


def _readonly(result):
    if 'meta' not in result:
        return result
    value = dict(result, files=[], readOnly=True)
    value.pop('noPendingRequests', None)
    for field in ('rows', 'index'):
        value[field] = [_display(row) for row in result.get(field, [])]
    for name in ('meta', 'session'):
        if name not in result:
            continue
        row = dict(result[name])
        # A passive reader needs to distinguish an empty request list from
        # an unknown one without receiving the forms or any control grants.
        if (name == 'meta' and row.get('requests') == [] and row.get('status') == 'idle'
                and row.get('connected') is True and row.get('connectionState') != 'awaiting'
                and not any(row.get(k) for k in ('loadingHistory', 'activating', 'connecting'))
                and result.get('sourceVersion') and not result.get('pendingFinal')):
            value['noPendingRequests'] = True
        access = row.get('access') or {}
        row['access'] = {key: False if key.startswith('can') and key != 'canUseSideChat' else flag
                         for key, flag in access.items()}
        row['access']['readOnly'] = True
        for key in ('actions', 'capabilities', 'sideControl', 'stopVersion', 'composerVersion', 'approvalVersions',
                    'uploadVersion', 'notificationRead', 'requests', 'web', 'submissions', 'queue', 'queued'):
            row.pop(key, None)
        value[name] = row
    return value


def read(server, path, query):
    query = dict(query)
    if (query.pop('background', None) != ['1'] or {'side', 'waitMs', 'fileIndex'} & query.keys()
            or any(len(values) != 1 or not values[0] for key, values in query.items()
                   if key in ('host', 'entry', 'sessionId', 'parent'))):
        raise ValueError('无效的后台同步范围')
    match = re.fullmatch('/api/sessions/(' + ID + ')/sync', path)
    if match and 'sessionId' not in query:
        sid, provider = match[1], 'codex'
    elif path == '/api/desktop-sessions/deepseek/sync' and 'sessionId' in query:
        sid, provider = query['sessionId'][0], 'deepseek'
        if not re.fullmatch(r'[^\x00-\x1f\x7f]{1,512}', sid):
            raise ValueError('无效的后台会话')
    else:
        raise Unavailable()
    spec = {'provider': provider, 'host': query.get('host', ['local'])[0],
            'entry': query.get('entry', [''])[0], 'id': sid, 'parent': query.pop('parent', [None])[0]}
    mode, options = sync.parse_query(query)
    if mode not in ('recent', 'watch', 'body') or provider == 'codex' and 'scan' in options:
        raise ValueError('无效的后台同步方式')
    bound = _resolve(server, spec)
    target, session, generation = bound
    if provider == 'deepseek':
        try:
            result = read_page(target.history_sync, provider, sid, mode, options, background_adapter=session)
        except TemporaryReadFailure:
            raise
        except BridgeUnavailable:
            raise Unavailable() from None
    else:
        reader = TemporarySession(target, session) if generation is None else target
        result = read_page(reader.timeline_read, sid, 'sync', sync_mode=mode,
                           _background_session=session, **options)
        if mode == 'recent' and generation is not None:
            # Account evidence can involve disk IO. Never acquire the account
            # lock while holding a live session condition.
            result['meta']['draftAccountIdentity'] = target._draft_account_identity(result['meta'])
    if mode in ('recent', 'watch'):
        # An idle hint can arrive before the last answer or even before the
        # corresponding turn. An older version must never certify completion.
        turn, ready = result.pop('_backgroundTail', (None, False))
        native = target.store.latest_task_turn(sid) if provider == 'codex' and generation is not None else None
        if not ready or native and (native[0] != turn or native[1] not in (
                'completed', 'interrupted', 'failed', 'cancelled', 'canceled', 'stopped')):
            result.pop('version' if mode == 'watch' else 'sourceVersion', None)
            result['pendingFinal'] = True
            if mode == 'watch':
                result['notModified'] = False
    _verify(server, spec, bound)
    return _readonly(result)
