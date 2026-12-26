"""Resolve fixed subscription topics to the same scopes as their read routes."""
import time

from bridge.api import background

from bridge.features.endpoints.registry import codex_list_hosts
from bridge.features.sessions.sync import watch_file
from bridge.features.network.updates import notification_revision
from bridge.features.sessions.temporary_session import TemporarySession


def _catalog_rows(rows):
    return [tuple(row.get(field) for field in ('id', 'host', 'title', 'name', 'cwd', 'recency',
            'archived', 'bridgePinned', 'status', 'turnId', 'turnStatus', 'connected', 'backend', 'source')) + (bool(row.get('requests')),)
            for row in rows]


def source_for(server, spec, owner):
    kind = spec['kind']
    if kind == 'tasks':
        return lambda: server.mobile_tasks.snapshot(server), None, 2
    if spec.get('background'):
        return background.source(server, spec)
    if kind == 'display-preferences':
        store = server.display_preferences
        return store.version, store.wait, 1
    if kind == 'quota-continuation':
        return server.bridge.accounts.monitor.continuation.public, None, 1
    if kind == 'notifications':
        notifications = server.notifications
        if notifications is None:
            raise ValueError('Notifications unavailable')
        return lambda: notification_revision(notifications), lambda old, delay: notifications.mobile.wait(old[0], delay), 1
    manager = server.desktop_sessions
    if kind == 'clients':
        if manager is None:
            return lambda: (), None, 15
        confirmed = None

        def clients():
            nonlocal confirmed
            value = manager.clients_status()
            if value.get('pending') and confirmed is not None:
                return confirmed
            if not value.get('pending'):
                confirmed = value
            return value

        return clients, None, 1

    def codex(host):
        if manager:
            manager.require_enabled(host if host.startswith(('wsl:', 'codex:')) else 'codex')
        return server.bridge.for_host(host)

    if kind == 'activity':
        def activity():
            return [row for host, ids in spec['hosts'].items() for row in codex(host).activity(ids)]
        return activity, None, 5

    provider, entry = spec['provider'], spec['entry']
    if provider != 'codex':
        if manager is None:
            raise ValueError('Desktop sessions unavailable')
        if entry:
            manager = manager.resolve_instance(provider, entry)
        manager.require_enabled(provider)

    if kind in ('list', 'local-list'):
        if provider != 'codex':
            def desktop_catalog():
                manager.require_enabled(provider)
                value = manager.list_with_activity(provider)
                return value.get('connected'), _catalog_rows(value.get('sessions', []))
            return desktop_catalog, None, 5

        next_remote = 0
        remote = ()

        def codex_catalog():
            nonlocal next_remote, remote
            root = server.bridge
            entries = getattr(root, 'entries', None)
            # The combined list can still display independent entries when the
            # default runtime is disabled. Preserve that catalogue's scope.
            if kind == 'local-list':
                target = codex('local')
            elif not entry and manager and not manager.enabled('codex'):
                target = None
            else:
                target = codex('local' if entry in ('', 'desktop') else entry)
            if target is not None and not getattr(target, 'local', False):
                if time.monotonic() >= next_remote:
                    remote = tuple(_catalog_rows(target.list(limit=500, archived=archived, pin_order=True))
                                   for archived in (False, True))
                    next_remote = time.monotonic() + 15
                return remote
            inventory = {}
            if kind == 'list' and not entry:
                inventory = codex_list_hosts(root.hosts.hosts(cached=True) if target else {},
                                             entries.hosts() if entries else {})
            paths = sorted(path for path in target.codex_home.glob('state_*.sqlite*')
                           if not path.name.endswith('-shm')) if target else []
            if target:
                paths.append(target.session_pins.path)
            stamps = tuple((str(path), watch_file(path)) for path in paths)
            # Remote providers do not expose catalogue change notifications.
            if not inventory:
                remote = ()
            elif time.monotonic() >= next_remote:
                remote = tuple(_catalog_rows(root.list(limit=500, archived=archived, pin_order=True))
                               for archived in (False, True))
                next_remote = time.monotonic() + 15
            return stamps, tuple(sorted(inventory)), remote

        return codex_catalog, None, 5

    identifier, host = spec['id'], spec['host']
    if provider == 'codex':
        target = codex(host)

        def enabled():
            if manager:
                manager.require_enabled(host if host.startswith(('wsl:', 'codex:')) else 'codex')
    else:
        def enabled():
            manager.require_enabled(provider)

    if kind == 'side-directory':
        def directory():
            if (server.auth.config.get('mode') == 'none' or not target.local or
                    codex(host) is not target):
                raise PermissionError('Side chats require an authenticated local directory')
            # No history, owner lookup or global database timestamp. Unrelated
            # desktop turns must not invalidate this parent's visible directory.
            rows = target.store.attached_children(identifier)
            return ([(row['id'], row.get('name') or row.get('title'), row.get('archived'),
                      row.get('cwd')) for row in rows], target.side_chats.directory_entries(identifier))
        return directory, None, 2

    if kind == 'session':
        if provider == 'codex':
            temporary = target.side_chats.find(identifier) if hasattr(target, 'side_chats') else None
            if temporary:
                if server.auth.config.get('mode') == 'none':
                    raise PermissionError('Temporary chats require password protection')
                target = TemporarySession(target, temporary)
            source = target.sync_watch_source(identifier)
        else:
            source = manager.sync_watch_source(provider, identifier)
        if source is None:
            return lambda: manager.history_sync(provider, identifier, 'watch', {}).get('version'), None, 3
        if provider != 'codex':
            # DesktopSessions checks both permission and binding before and
            # after each probe. Avoid a third instance registry scan per tick.
            return source
        probe, wait, interval = source

        def revision():
            enabled()
            return probe()
        return revision, wait, interval

    if kind == 'queue':
        def queue():
            enabled()
            value = target.message_management(identifier)
            return value['version'], value.get('draftAccountIdentity'), value.get('nativeQueue')
        return queue, None, 3

    if kind == 'agents':
        def agents():
            enabled()
            if provider == 'antigravity':
                return manager.call(provider, 'tasks', identifier)
            value = target.subagents(identifier)
            store = getattr(target, 'store', None)
            return value, [store.history_revision(row['id']) for row in value.get('agents', [])] if store else []
        return agents, None, 5

    if provider == 'codex':
        terminals = target.wsl_terminals.manager if host.startswith('wsl:') else target.terminals
    else:
        target = manager.workspace_bridge(provider, identifier)
        terminals, identifier = target.terminals, target.identifier
    find = terminals.session if spec['mode'] == 'pty' else terminals.get

    def output():
        enabled()
        job = find(owner, identifier, spec['terminal'])
        with job.lock:
            return job.end, job.done.is_set()
    return output, None, .35
