"""Passive native history projection. Only the adapter owns credentials and activation."""
import base64
import json
import secrets
import threading
import time
from collections import OrderedDict
from pathlib import Path

from bridge.clients.deepseek import web as dsh_web
from bridge.clients.errors import BridgeUnavailable
from bridge.features.sessions import sync as history_sync
from bridge.features.sessions.timeline import Timeline


def turns(messages, session):
    # Native adapters may expose only one loaded window. Do not invent an
    # older source cursor or connect/resume a writer to obtain one.
    turns = []
    boundary = 'history'
    for index, message in enumerate(messages):
        if message.get('turnId') and message['turnId'] != 'history':
            boundary = message['turnId']
        elif (message.get('role') == 'user' and message.get('interaction') not in ('response', 'steer', 'supplement')
              and message.get('kind') != 'steeringUserMessage'
              and (not turns or not turns[-1]['messages'] or
                   message.get('eventId') != turns[-1]['messages'][-1].get('eventId') or not message.get('eventId'))):
            boundary = 'user:' + str(message.get('id', index))
        if not turns or turns[-1]['id'] != boundary:
            turns.append({'id': boundary, 'messages': [], 'actionable': False,
                          'status': message.get('turnStatus'),
                          'completionKnown': message.get('turnCompletionKnown') is not False and
                          message.get('turnStatus') in ('completed', 'interrupted', 'failed')})
        if message.get('turnStatus'):
            turns[-1]['status'] = message['turnStatus']
            turns[-1]['completionKnown'] = (message.get('turnCompletionKnown') is not False and
                                           message['turnStatus'] in ('completed', 'interrupted', 'failed'))
        normalized = dict(message, kind=message.get('kind') or message.get('type') or message.get('role', 'unknown'))
        turns[-1]['messages'].append(normalized)
        for source, target in (('turnStartedAt', 'startedAt'), ('turnCompletedAt', 'completedAt')):
            if message.get(source) is not None:
                turns[-1][target] = message[source]
    if turns and not turns[-1].get('status'):
        turns[-1]['status'] = session.get('turnStatus') or ('inProgress' if session.get('status') == 'active' else 'unknown')
    for turn in turns:
        if not turn.get('status'):
            turn['status'] = 'unknown'
    return turns



def _source_revision(provider, page):
    history = page.get('history') or {}
    revision = history.get('revision')
    if isinstance(revision, (str, int)) and not isinstance(revision, bool) and revision != '':
        return 'native', revision
    before = history.get('before')
    # Claude CLI local and remote cursors bind every page to the transcript
    # file's identity and modification stamp. Desktop UUID cursors do not.
    if provider == 'claude' and isinstance(before, str) and len(before) <= 1024 and '.' not in before:
        try:
            origin, fingerprint, end = json.loads(base64.urlsafe_b64decode(before + '=' * (-len(before) % 4)))
            if (isinstance(origin, str) and isinstance(fingerprint, list) and len(fingerprint) == 5
                    and all(type(value) is int for value in fingerprint) and type(end) is int and end > 0):
                return 'claude-file', origin, tuple(fingerprint)
        except (ValueError, TypeError):
            pass
    return None


def _transcript_revision(provider, adapter, sid):
    # Antigravity's detail reader reconciles exactly these two local log
    # files. A summary DB or a renderer's unverified path is insufficient.
    if provider != 'antigravity' or adapter is None:
        return None
    try:
        raw = adapter.record_path(sid)
        path = Path(raw) if raw else None
    except (OSError, ValueError, KeyError, BridgeUnavailable):
        return None
    if path is None or not path.is_absolute() or path.name != 'transcript.jsonl':
        return None
    compact = history_sync.watch_file(path)
    if compact is None:
        return None
    return 'antigravity-files', str(path), compact, history_sync.watch_file(
        path.with_name('transcript_full.jsonl'))


_CONTROL_FIELDS = ('status', 'turnStatus', 'requests', 'connected', 'queue', 'access', 'model',
                   'effort', 'web', 'goal', 'permissionMode', *history_sync.CONTEXT_FIELDS)


def _owner(page):
    session = page.get('session') or {}
    return (page.get('draftAccountIdentity'), session.get('draftAccountIdentity'),
            *(session.get(key) for key in ('id', 'cwd', 'owner', 'provider', 'auth', 'backend')),
            (session.get('access') or {}).get('runtime'))


def _fingerprint(page):
    # A plugin can switch accounts without changing the sid or the last 40 rows.
    # Include all the control fields used by project(), not just turn status.
    session = page.get('session') or {}
    return history_sync.digest([page.get('history'), page.get('messages', []), _owner(page),
                                [session.get(key) for key in _CONTROL_FIELDS]])


def project(batches, newest, more, complete):
    session = newest.get('session') or {}
    history = newest.get('history') or {}
    messages = [message for batch in reversed(batches) for message in batch]
    timeline = Timeline()
    timeline.update({'sequence': len(batches) - 1, 'turns': turns(messages, session),
                     'historyWindowMore': more, 'syncSourceComplete': complete,
                     'syncPartialHead': not complete,
                     'syncSourceRevision': history.get('revision') or history.get('before'),
                     'syncControl': {key: session.get(key) for key in _CONTROL_FIELDS},
                     **{key: session[key] for key in history_sync.CONTEXT_FIELDS if key in session}},
                    conversation=True, retain_attachments=True)
    order_origin = len(timeline.rows)
    for row in timeline.rows:
        row['order'] -= order_origin
    for row in timeline.conversation_rows:
        if row.get('kind') == 'processPage':
            row['order'] -= order_origin
    return timeline


def _require_current(manager, provider, adapter, binding):
    # Caller holds read_lock. A late page must not populate the next binding.
    if (getattr(manager, 'binding_changes', {}).get(provider)
            or manager.binding_epochs[provider] != binding
            or getattr(manager, 'adapters', {}).get(provider) is not adapter):
        raise BridgeUnavailable('客户端状态已变化，请重试')
    if getattr(manager, 'closed', None) is not None and manager.closed.is_set():
        raise BridgeUnavailable('客户端连接已关闭')


_RESUME_WINDOWS = 32
_RESUME_SECONDS = 45
_SCAN_TTL = 75


def _continuation(manager, scope, token, now):
    # Under read_lock. Only a matching reader may consume a single-use token.
    entry = manager.history_scans.get(token)
    for shelf in (manager.history_scans, manager.history_views):
        for key, row in tuple(shelf.items()):
            if row['expires'] <= now:
                shelf.pop(key)
    if token and (not entry or entry['scope'] != scope):
        return None, {'pending': True, 'scanReset': True}
    if entry:
        if entry['expires'] <= now:
            expired = 'scanExhausted' if entry.get('resumeWindow') else 'scanReset'
            return None, {'pending': True, expired: True}
        manager.history_scans.pop(token)
    return entry, None


def read(manager, provider, sid, mode, options, *, background_adapter=None, scan_scope=None):
    manager.require_enabled(provider)
    options = dict(options)
    transfer_attachments = options.pop('transfer', False)
    scan = options.pop('scan', None)
    # A scan continuation can only consume state created by the same operation.
    # Projection data has a separate content/owner proof and grants no access.
    kind = (transfer_attachments, background_adapter is not None)
    started = time.monotonic()
    with manager.read_lock:
        binding = manager.binding_epochs[provider]
        adapter = getattr(manager, 'adapters', {}).get(provider)
        _require_current(manager, provider, adapter, binding)
        if background_adapter is not None and (provider != 'deepseek' or adapter is not background_adapter):
            raise BridgeUnavailable('客户端状态已变化，请重试')
        identity = (provider, sid, binding, id(adapter))
        scope = (identity, mode, options, kind, scan_scope)
        if not hasattr(manager, 'history_views'):
            manager.history_views = OrderedDict()
        record, failure = _continuation(manager, scope, scan, time.monotonic())
        if failure:
            return failure
        cached = manager.history_views.get(identity)
        if cached and cached['kind'] != kind:
            cached = None

    # Resume is interactive. Never extend its original deadline on a continuation.
    # Bulk transfer and normal sync keep their independent idle expiry.
    resume = bool(scan_scope and scan_scope[0] == 'resume')
    window = (record['resumeWindow'] + 1 if record else 1) if resume else 0
    deadline = (record['expires'] if record else started + _RESUME_SECONDS) if resume else None
    native_options = {'historySync': True} if provider == 'zcode' else {}
    if provider == 'deepseek' and dsh_web.bound(adapter) and not transfer_attachments and mode in ('recent', 'watch'):
        native_options['webObserve'] = True
    # A single stable native tail shape lets subsequent process, body or
    # older requests independently revalidate the scan against its source.
    file_revision = _transcript_revision(provider, adapter, sid)

    def detail(params):
        if background_adapter is None:
            return manager.call(provider, 'detail', sid, params)
        # Never index a lazy adapter or refresh its control/model catalog.
        manager.require_enabled(provider)
        if dsh_web.bound(adapter):
            params['webObserve'] = True
        page = adapter.call('detail', sid, params)
        if (page.get('session') or {}).get('id') != sid:
            raise BridgeUnavailable('无法确认当前会话')
        return page

    newest = detail({'historyLimit': 40, **native_options})
    if adapter is None:
        with manager.read_lock:
            constructed = getattr(manager, 'adapters', {}).get(provider)
            if constructed is not None:
                if manager.binding_epochs[provider] != binding:
                    raise BridgeUnavailable('客户端状态已变化，请重试')
                if record:
                    return {'pending': True, 'scanReset': True}
                # The first authorized detail read may instantiate a
                # deferred adapter. Bind the new view to that adapter.
                adapter = constructed
                identity = (provider, sid, binding, id(adapter))
                scope = (identity, mode, options, kind, scan_scope)
                cached = None
    owner = _owner(newest)
    tail = _fingerprint(newest)
    revision = _source_revision(provider, newest) or file_revision
    native_history = newest.get('history') or {}
    if file_revision and 'revision' not in native_history:
        newest = {**newest, 'history': {**native_history, 'revision': history_sync.digest(file_revision)}}
    native_cursor = native_history.get('before') if native_history.get('hasMore') else None
    if record:
        if tail != record['tail'] or revision != record['revision']:
            return {'pending': True, 'scanReset': True}
        native_cursor, batches, seen, signatures, checkpoint, revision_bound = record['state']
    else:
        batches, seen, signatures, checkpoint = [], set(), [], 1
        revision_bound = revision is not None

    same_tail = cached and cached['tail'] == tail and cached['revision'] == revision
    timeline = None
    watch_timeline = None
    watch_version = None
    if mode == 'recent' and background_adapter is None:
        if record:
            watch_version = record['watch_version']
        elif same_tail:
            watch_version = cached['watch_version']
    if mode == 'watch' or mode == 'recent' and not watch_version:
        watch_timeline = project([newest.get('messages', [])], newest,
            bool(native_history.get('hasMore')),
            not native_history.get('hasMore') and native_history.get('complete', True))
        watch_version = history_sync.watch(watch_timeline)['version']
        if mode == 'watch':
            timeline = watch_timeline

    # A complete native transcript can have fewer than a page of primary
    # messages, even with thousands of process rows. There is no older page
    # to resolve in that case. Unversioned sources still prove every batch.
    proved_view = (same_tail and mode != 'watch' and
                   (cached['timeline'].meta.get('syncSourceComplete') or
                    not history_sync.needs_older(cached['timeline'], mode, options)))
    if proved_view and cached['revision_bound']:
        timeline = cached['timeline']

    if timeline is None:
        matches_view = bool(proved_view and tuple(signatures) == cached['signatures'][:len(signatures)])
        # Checkpoints grow geometrically while looking for an anchor.
        # A long turn is not projected again for every native 100-row page.
        budget = 5 if record else 6
        for step in range(budget):
            # Hand progress to the caller once a slow source has advanced.
            # Each resumed request earns at least one previously unseen page.
            if deadline is not None and time.monotonic() >= deadline:
                return {'pending': True, 'scanExhausted': True}
            if (step and provider == 'deepseek' and scan_scope is not None
                    and time.monotonic() - started >= 1.5):
                break
            if not batches:
                native = newest
                current_signature = tail
            else:
                try:
                    native = detail({'historyLimit': 100, 'historyBefore': native_cursor, **native_options})
                except BridgeUnavailable:
                    raise
                except ValueError:
                    if scan:
                        return {'pending': True, 'scanReset': True}
                    raise
                if provider == 'deepseek' and _owner(native) != owner:
                    return {'pending': True, 'scanReset': True}
                current_signature = _fingerprint(native)
            native_history = native.get('history') or {}
            observed_revision = (file_revision if revision == file_revision else
                                 _source_revision(provider, native))
            if revision is not None and observed_revision is not None and observed_revision != revision:
                return {'pending': True, 'scanReset': True}
            if observed_revision is None and revision and revision[0] != 'claude-file':
                revision_bound = False
            batches.append(native.get('messages', []))
            signatures.append(current_signature)
            more = bool(native_history.get('hasMore'))
            native_cursor = native_history.get('before') if more else None
            complete = not more and native_history.get('complete', True)
            stalled = not native_cursor or native_cursor in seen
            if native_cursor:
                seen.add(native_cursor)
            if matches_view:
                position = len(signatures) - 1
                matches_view = (position < len(cached['signatures']) and
                                current_signature == cached['signatures'][position])
                if matches_view and len(signatures) == len(cached['signatures']):
                    # An unversioned source must reproduce all contributing
                    # native pages before its existing projection is reused.
                    timeline = cached['timeline']
                    break
            if not more or stalled or len(batches) >= checkpoint and not matches_view:
                candidate = (watch_timeline if watch_timeline is not None and len(batches) == 1 else
                             project(batches, newest, more, complete))
                if not more or stalled or not history_sync.needs_older(candidate, mode, options):
                    timeline = candidate
                    break
                checkpoint = len(batches) * 2
        if timeline is None:
            if file_revision and _transcript_revision(provider, adapter, sid) != file_revision:
                return {'pending': True, 'scanReset': True}
            token = secrets.token_hex(16)
            with manager.read_lock:
                _require_current(manager, provider, adapter, binding)
                if resume and (window >= _RESUME_WINDOWS or time.monotonic() >= deadline):
                    return {'pending': True, 'scanExhausted': True}
                manager.history_scans[token] = {
                    'scope': scope, 'expires': deadline if resume else time.monotonic() + _SCAN_TTL,
                    'resumeWindow': window,
                    'tail': tail, 'revision': revision, 'watch_version': watch_version,
                    'state': (native_cursor, batches, seen, signatures, checkpoint, revision_bound),
                }
                while len(manager.history_scans) > 8:
                    manager.history_scans.popitem(last=False)
            return {'pending': True, 'scan': token}

    if file_revision and _transcript_revision(provider, adapter, sid) != file_revision:
        return {'pending': True, 'scanReset': True}
    with manager.read_lock:
        _require_current(manager, provider, adapter, binding)
        if mode != 'watch':
            view = cached if cached and timeline is cached['timeline'] else {
                'timeline': timeline, 'revision': revision, 'tail': tail,
                'kind': kind, 'watch_version': watch_version,
                'revision_bound': revision_bound, 'signatures': tuple(signatures), 'lock': threading.RLock()}
            manager.history_views[identity] = {**view, 'expires': time.monotonic() + 45,
                                               'watch_version': watch_version or view['watch_version']}
            manager.history_views.move_to_end(identity)
            while len(manager.history_views) > 4:
                manager.history_views.popitem(last=False)
        else:
            view = None
    if view:
        with view['lock']:
            result = history_sync.read(timeline, mode, **options,
                                       **({'from_start': True} if transfer_attachments and mode == 'process' else {}))
    else:
        result = history_sync.read(timeline, mode, **options)
    with manager.read_lock:
        _require_current(manager, provider, adapter, binding)
    if mode == 'recent':
        result['sourceVersion'] = watch_version
    if background_adapter is not None:
        if mode in ('recent', 'watch'):
            result['_backgroundTail'] = history_sync.background_tail(watch_timeline)
        if mode == 'recent':
            account = manager._draft_account_identity(provider, sid, newest, selected_adapter=adapter)
            session = dict(newest['session'], draftAccountIdentity=account,
                           connected=newest.get('connected') is True)
            result.update(session=session, draftAccountIdentity=account, connected=session['connected'])
    else:
        result = _foreground(result, provider, adapter, mode, timeline, newest, transfer_attachments)
    # Resolving a workspace path or a background account may block on disk.
    manager.require_enabled(provider)
    with manager.read_lock:
        _require_current(manager, provider, adapter, binding)
    return result


def _foreground(result, provider, adapter, mode, timeline, newest, transfer_attachments):
    if transfer_attachments:
        result['transferAttachments'] = {row['key']: timeline.source_attachments[row['key']]
                                         for row in result.get('rows', ()) if row['key'] in timeline.source_attachments}
        result['transferSourceComplete'] = timeline.meta.get('syncSourceComplete', False)
    if mode == 'watch' or result.get('notModified') and mode == 'body':
        return result
    from bridge.features.workspace.files import workspace_references
    session = newest.get('session') or {}
    if mode == 'body':
        result['files'] = workspace_references([{'role': 'assistant', 'text': result['text']}], session.get('cwd'), host_files=True)
        return result
    result['files'] = workspace_references(history_sync.reference_rows(timeline, result), session.get('cwd'), host_files=True)
    if mode == 'process':
        return result
    result['meta'].update({key: session[key] for key in history_sync.CONTEXT_FIELDS if key in session})
    control = {key: value for key, value in newest.items() if key not in ('messages', 'turns', 'files', 'history')}
    if provider == 'deepseek' and getattr(adapter, 'manual', False) is True:
        control['session'] = {**session, 'capabilities': newest['capabilities'],
            'historyComplete': not result.get('hasMore') and not newest.get('history', {}).get('hasMore'),
            'connected': newest.get('connected') is True, 'draftAccountIdentity': newest.get('draftAccountIdentity', '')}
        if dsh_web.bound(adapter) and session.get('web'):
            control['session'].update(requests=session['web']['forms'], approvalVersions=session['web']['versions'])
    return {**control, **result, 'history': {'before': result['before'], 'hasMore': result['hasMore']}}
