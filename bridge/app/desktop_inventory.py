"""Read the running gateway's published native inventory without waking clients."""
import time


_NATIVE = ('codex', 'deepseek', 'claude', 'zcode', 'antigravity')
_CONNECTION = frozenset((
    'idle', 'starting', 'connecting', 'connected', 'disconnected',
    'needs-initialization', 'error', 'timeout',
))
SETUP_REQUIRED = (
    'restart-required', 'recovery-required', 'needs-first-launch', 'needs-initialization',
    'needs-permission', 'needs-trust', 'needs-developer-mode', 'needs-unlock', 'needs-desktop',
    'needs-screen-saver', 'owner-conflict', 'unsupported', 'not-installed', 'unconfigured',
    'session-access', 'history-only',
)
_SETUP = frozenset((
    *SETUP_REQUIRED, 'ready', 'recovered', 'connected', 'not-scanned', 'discovered',
    'starting', 'connecting', 'needs-retry', 'failed', 'timeout', 'not-connected',
))


def _object(value):
    return value if type(value) is dict else {}


def _flag(value):
    return value if type(value) is bool else None


def _code(value, allowed):
    return value if type(value) is str and value in allowed else 'unknown'


def _one(rows, name):
    matches = [item for item in rows if type(item) is dict and item.get('id') == name]
    return matches[0] if len(matches) == 1 else {}


def _native(name, row):
    # The outer Codex row ORs all WSL targets into the native flags. Claude
    # keeps native transport state, but its enabled/configured flags also mix in WSL.
    if name == 'codex':
        if 'entries' in row:
            entries = row['entries']
            native = _one(entries, 'desktop') if type(entries) is list else {}
            return native if native.get('kind') == 'desktop' else {}
        if any(key in row for key in ('desktopEnabled', 'nativeConnected', 'nativeInstalled', 'nativeConfigured')):
            return dict(enabled=row.get('desktopEnabled'), installed=row.get('nativeInstalled'),
                        connected=row.get('nativeConnected'), running=row.get('nativeRunning'),
                        configured=row.get('nativeConfigured'))
    if name == 'claude' and ('nativeEnabled' in row or row.get('entries')):
        return {**row, 'enabled': row.get('nativeEnabled'),
                'configured': None if row.get('entries') else row.get('configured')}
    return row


def _project(name, row, config, fresh):
    discovered = _object(_object(config.get('discovered')).get(name))
    selected = _object(config.get('enabled'))
    manual = name == 'deepseek' and bool(config.get('deepseekManualBinding'))
    if not row and name in ('zcode', 'antigravity'):
        explicit = 'zcodePrototype' if name == 'zcode' else 'antigravityHome'
        if discovered.get('installed') is not True and not config.get(explicit):
            return None
    row = _native(name, row)
    if name == 'deepseek':
        bound = row.get('bindingMode') == 'manual' or row.get('webProfile') is True
        if manual and not bound:
            row = {}  # Never transfer a managed installation's state to a manual binding.
        manual = manual or bound
    enabled = _flag(selected.get(name, row.get('enabled')))
    installed = _flag(row.get('installed', None if manual else discovered.get('installed')))
    previous = _flag(row.get('connected'))
    if previous and (enabled is not True or installed is not True):
        previous = None
    connected = previous if fresh else None
    phase = _code(row.get('connectionState'), _CONNECTION) if fresh else 'unknown'
    setup = _code(row.get('setupStatus'), _SETUP) if fresh else 'unknown'
    if phase == 'connected' and connected is not True:
        phase = 'unknown'
    if setup == 'connected' and connected is not True:
        setup = 'unknown'
    return dict(id=name, installed=installed, enabled=enabled, connected=connected,
                lastConnected=previous, connectionState=phase, setupStatus=setup,
                configured=_flag(row.get('configured')) if fresh else None,
                running=_flag(row.get('running')) if fresh and not manual and name != 'antigravity' else None,
                webProfile=name == 'deepseek' and row.get('webProfile') is True, manual=manual)


def _available(manager):
    return (manager is not None and manager.gateway_running is True and manager.instance is None
            and not manager.settings_unavailable and not manager.closed.is_set())


def _empty(state):
    return dict(state=state, rows=[], ageSeconds=None)


def snapshot(manager):
    """Return only fixed codes and flags, even when the original row contains private errors."""
    if not _available(manager):
        return _empty('unavailable')
    # Match DesktopSessions.clients lock order. An operation holding either
    # lock must never block the local control loop or expose a partial update.
    locked = manager.client_lock.acquire(blocking=False)
    try:
        if not manager.client_snapshot_lock.acquire(blocking=False):
            return _empty('pending')
        try:
            published = manager.client_snapshot
            pending = not locked or manager.client_refreshing
            failed = manager.client_refresh_error
        finally:
            manager.client_snapshot_lock.release()
        config = _object(manager.config) if locked else {}
        cached = manager.client_cache if locked else None
        stamp = cached[0] if type(cached) is tuple and len(cached) == 2 and type(cached[1]) is dict else None
        now = time.monotonic()
        age = now - stamp if type(stamp) in (float, int) and 0 <= stamp <= now else None
        clients = _object(published).get('clients')
        if type(clients) is not list or published.get('gatewayRunning') is not True:
            failed = failed or published is not None
            clients, age = [], None
        else:
            pending = pending or published.get('pending') is True
            failed = failed or 'refreshError' in published
        # Keep the same two lifetimes as DesktopSessions.clients_status.
        limit = 1 if any(_object(row).get('connectionState') in ('starting', 'connecting')
                         for row in clients) else 15
        if pending:
            state = 'pending'
        elif failed:
            state = 'failed'
        elif not clients:
            state = 'empty'
        else:
            state = 'fresh' if age is not None and age < limit else 'stale'
        # Explicit invalidation (unlike normal expiry) can mean that a profile
        # or binding changed. Never label its successor with the old result.
        if age is None:
            clients = []
        result = dict(state=state, rows=[], ageSeconds=int(age) if age is not None else None)
        for name in _NATIVE:
            source = _one(clients, name)
            row = _project(name, source, config, state == 'fresh')
            if not row:
                continue
            result['rows'].append(row)
            # A startup snapshot expires after one second, before the next
            # visible check. Preserve only a hint for an already requested,
            # bounded verification. It is neither live evidence nor a trigger.
            if (state in ('fresh', 'stale') and age is not None and age < 15
                    and name in ('claude', 'deepseek', 'zcode') and not row['manual']
                    and row['enabled'] is True and row['installed'] is True and row['lastConnected'] is False
                    and source.get('connectionState') in ('starting', 'connecting')
                    and source.get('setupStatus') not in (*SETUP_REQUIRED, 'failed', 'timeout')):
                result['followUp'] = True
        if not _available(manager):
            return _empty('unavailable')
        return result
    finally:
        if locked:
            manager.client_lock.release()


def check(manager):
    """Join at most one existing refresh. clients_status can start discovery and persist settings."""
    if not _available(manager):
        return _empty('unavailable')
    if not manager.client_snapshot_lock.acquire(blocking=False):
        return _empty('pending')
    try:
        done = manager.client_refresh_done if manager.client_refreshing else None
    finally:
        manager.client_snapshot_lock.release()
    if done is not None:
        done.wait(.8)
    return snapshot(manager)
