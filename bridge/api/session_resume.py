"""One authenticated, passive read of the exact foreground session."""
import hashlib
import json
import re

from bridge.api.passive_read import read_page
from bridge.clients.deepseek.adapter import read_budget
from bridge.clients.errors import TemporaryReadFailure
from bridge.features.sessions.sync import parse_query

_ENTRY = re.compile(r'(codex|deepseek)(?::[a-f0-9]{32})?')
_UUID = re.compile(r'[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}')
_DIGEST = re.compile(r'[a-f0-9]{64}')
_FIELDS = {'entry', 'host', 'id', 'gatewayId', 'identity', 'binding', 'known', 'anchor', 'limit'}


def binding_digest(entry, host, sid, meta):
    """Match Snapshot.binding, including absent values and the nested chat key."""
    def encode(value):
        return json.dumps(value, ensure_ascii=False, separators=(',', ':'))
    value = [encode([entry, host, sid]), meta.get('draftAccountIdentity'),
             *(meta.get(k) for k in ('cwd', 'owner', 'provider', 'auth')),
             (meta.get('access') or {}).get('runtime')]
    return hashlib.sha256(encode(value).encode()).hexdigest()


def _readable(row):
    return (not any(row.get(key) is True for key in ('temporary', 'archived', 'sideChat', 'orphanedSideChat'))
            and all(row.get(key) is None for key in ('attachedParent', 'attachedParentId', 'parentId'))
            and row.get('available') is not False and row.get('readable') is not False
            and (row.get('access') or {}).get('readable') is not False)


def stamp(server, spec):
    if spec['provider'] != 'codex' or spec['host'] != 'local' or spec['entry']:
        return None
    target = server.bridge.for_host('local')
    try:
        return target.continuity_stamp(spec['id'])
    except (AttributeError, KeyError, OSError, ValueError, RuntimeError):
        return None


def observed_page(handler, sid, read):
    spec = dict(kind='session', provider='codex', host='local', entry='', id=sid)
    server = handler.server
    before = stamp(server, spec)
    page = read()
    meta = page.get('meta') or {}
    if (before is None or page.get('pending') or page.get('reset') or meta.get('loadingHistory') or
            not _readable(meta) or meta.get('id') != sid or before != stamp(server, spec)):
        return page
    ticket = server.updates.remember(server.auth.key(handler.token()), spec, before)
    return {**page, 'continuity': ticket} if ticket else page


def resume(handler, body):
    window = isinstance(body, dict) and 'scanWindow' in body
    scan = {}
    if window:
        if (type(body['scanWindow']) is not int or body['scanWindow'] != 1
                or 'scan' in body and not isinstance(body['scan'], str)):
            raise ValueError('会话续页参数无效')
        if 'scan' in body:
            scan = {'scan': [body['scan']]}
        body = {k: v for k, v in body.items() if k not in ('scanWindow', 'scan')}
    observe = isinstance(body, dict) and 'continuity' in body
    if observe:
        if type(body['continuity']) is not int or body['continuity'] != 1:
            raise ValueError('会话接续参数无效')
        body = {k: v for k, v in body.items() if k != 'continuity'}
    if (not isinstance(body, dict) or set(body) != _FIELDS or
            any(not isinstance(body[k], str) for k in _FIELDS - {'known', 'limit'}) or
            type(body['limit']) is not int or body['limit'] != 50 or
            not isinstance(body['known'], list) or not all(isinstance(v, str) for v in body['known']) or
            not _DIGEST.fullmatch(body['binding']) or len(body['anchor']) > 128):
        raise ValueError('会话恢复参数无效')
    entry, host, sid = body['entry'], body['host'], body['id']
    match = _ENTRY.fullmatch(entry)
    if not match:
        raise ValueError('会话接入实例无效')
    deep = match[1] == 'deepseek'
    if (host != (entry if not deep and ':' in entry else 'local') or
            not sid.strip() or len(sid) > 512 or re.search(r'[\x00-\x1f\x7f]', sid) or
            not deep and not _UUID.fullmatch(sid)):
        raise ValueError('会话恢复目标无效')
    if window and (not deep or observe):
        raise ValueError('会话续页范围无效')
    _, options = parse_query({'mode': ['recent'], 'limit': ['50'], 'known': body['known'], **scan})
    server = handler.server
    manager = server.desktop_sessions

    def verify():
        auth = server.auth.session_sync
        if any(body[k] != auth[k] for k in ('gatewayId', 'identity')):
            raise PermissionError('网关身份已变化')
        enabled = manager.navigation_clients() if manager else ['codex']
        if enabled.count(entry) != 1:
            raise PermissionError('原接入已不可用')
        if manager:
            manager.require_enabled(entry)

    verify()
    target = {'entry': entry, 'host': host}
    try:
        if deep:
            # One deadline covers directory, detail, handshake and any coalesced waits.
            with read_budget(12):
                return _resume_page(handler, body, target, options, verify, True, observe, window)
        return _resume_page(handler, body, target, options, verify, False, observe, window)
    except PermissionError:
        raise
    except (KeyError, OSError, TemporaryReadFailure):
        verify()
        return {**target, 'status': 'preparing', 'reason': 'unavailable'}


def _directory(fetch, *args, **kwargs):
    # A failed filesystem probe is not a denial from the selected account.
    try:
        return fetch(*args, **kwargs)
    except PermissionError as exc:
        if exc.errno is None:
            raise
        raise TemporaryReadFailure('目录暂不可读') from exc


def _resume_page(handler, body, target, options, verify, deep, observe, window):
    server = handler.server
    manager = server.desktop_sessions
    entry, host, sid = target['entry'], target['host'], body['id']
    missing = {**target, 'status': 'missing'}
    preparing = {**target, 'status': 'preparing', 'reason': 'directory'}
    if deep:
        adapter = manager.resolve_instance('deepseek', entry, require_enabled=True) if ':' in entry else manager
        adapter.require_enabled('deepseek')
        directory = _directory(adapter.list_with_activity, 'deepseek')
        if (directory.get('pending') or directory.get('complete') is False or
                directory.get('connected') is False and directory.get('readOnly') is not True):
            return preparing
        members = [r for r in directory['sessions'] if r.get('id') == sid]
        def read():
            if not window:
                return adapter.history_sync('deepseek', sid, 'recent', options)
            scope = ('resume', server.auth.key(handler.token()), entry, body['binding'], body['anchor'])
            return adapter.history_sync('deepseek', sid, 'recent', options, scan_scope=scope)
        notification_host = 'desktop:' + entry
    else:
        # Use the same cumulative directory windows and pin order as Android.
        # No direct lookup outside the last authorized page.
        for offset in (0, 9900):
            directory = _directory(handler.host_directory,
                {'host': [host], 'member': [sid], 'order': ['recent'], 'offset': [str(offset)]},
                None, 'all', None, False, True, inventory=False)
            if not directory['complete']:
                return preparing
            members = directory['sessions']
            if members:
                break
        bridge = server.bridge.for_host(host)
        if bridge.host != host:
            raise PermissionError('主机已变化')
        def read():
            return bridge.timeline_read(sid, 'sync', sync_mode='recent', **options)
        notification_host = host
    if len(members) != 1 or not _readable(members[0]):
        verify()
        # A bounded member window cannot prove deletion.
        return {**missing, 'reason': 'revoked' if len(members) == 1 else 'absent'}
    member = members[0]
    if not deep and member.get('host', host) != host:
        raise PermissionError('会话主机已变化')
    if directory.get('readOnly') is True or (member.get('access') or {}).get('readOnly') is True:
        member = {**member, 'readOnly': True}
    fetch = lambda: handler.notification_page(lambda: read_page(read), notification_host, sid)
    page = observed_page(handler, sid, fetch) if observe and entry == 'codex' else fetch()
    verify()
    if deep and page.get('scanExhausted'):
        return {**preparing, 'reason': 'scan_exhausted' if window else 'reload'}
    if deep and (page.get('scanReset') or page.get('scan')):
        # Older clients already understand reload and continue through /sync.
        if not window:
            return {**preparing, 'reason': 'reload'}
        if page.get('scanReset'):
            return {**preparing, 'reason': 'scan_reset'}
        return {**preparing, 'reason': 'scan', 'scan': page['scan']}
    if page.get('pending') or page.get('scan'):
        return preparing
    if page.get('readable') is False:
        return {**missing, 'reason': 'revoked'}
    if page.get('reset'):
        return {**preparing, 'reason': 'reload'}
    meta = dict(page.get('meta') or {})
    if deep:
        meta.update(page.get('session') or {})
        if 'draftAccountIdentity' in page:
            meta['draftAccountIdentity'] = page['draftAccountIdentity']
    if meta.get('loadingHistory') and not meta.get('draftAccountIdentity') and _readable(meta):
        return preparing
    if (meta.get('id') != sid or not _readable(meta) or
            member.get('cwd') is not None and member['cwd'] != meta.get('cwd') or
            not deep and meta.get('host', host) != host or
            not _DIGEST.fullmatch(meta.get('draftAccountIdentity') or '')):
        return {**missing, 'reason': 'conflict'}
    if binding_digest(entry, host, sid, meta) != body['binding']:
        access = meta.get('access') or {}
        runtime = access.get('runtime')
        if (entry == 'codex' and access.get('source') == 'desktop' and runtime in (None, 'desktop') and
                meta.get('connected') is (runtime == 'desktop') and member.get('cwd') == meta.get('cwd') and
                meta.get('cwd') and meta.get('provider')):
            other = {**meta, 'access': {**access, 'runtime': None if runtime else 'desktop'}}
            if binding_digest(entry, host, sid, other) == body['binding']:
                # Force a fresh read. Never transfer the old delta, ticket or authority.
                return {**preparing, 'reason': 'reload'}
        return {**missing, 'reason': 'conflict'}
    if meta.get('loadingHistory'):
        return preparing
    anchor = body['anchor']
    located = not anchor or any(item.get('key') == anchor for item in page.get('index', page['rows']))
    handler._session_meter = (server.auth.key(handler.token()), entry if deep else 'codex', host, sid)
    return {**target, 'status': 'ready', 'member': member, 'page': page, 'anchorInPage': located}
