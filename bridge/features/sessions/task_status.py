"""Read-only, per-gateway activity projection. A task is not a notification."""
import secrets
import threading
import time
import weakref
from concurrent.futures import Future

from bridge.features.sessions.model import ordered_turns


def _status(row):
    if row.get('requests') or row.get('awaitingResponse') or row.get('status') in ('waiting', 'awaitingResponse'):
        return 'waiting'
    if row.get('status') in ('running', 'active', 'inProgress', 'in_progress', 'pending') or row.get('turnStatus') == 'inProgress':
        return 'running'
    if row.get('runtimeKnown') is False or row.get('connected') is False:
        return 'unknown'
    if row.get('status') in ('idle', 'completed', 'stopped', 'ready', 'failed', 'interrupted'):
        return 'idle'
    return 'unknown'


def _live(session, cache, *, temporary=False):
    with session.condition:
        if temporary:
            if session.closed or not session.ready or session.error:
                return None
        elif not session.connected:
            return None
        # Async questions can require looking at previous turns. Recompute
        # only after an actual owner event, never on every idle probe.
        cacheable = hasattr(session, 'pending_requests')
        if cacheable:
            generation = session.sequence, session.connection_epoch
            cached = cache.get(session)
            if cached and generation == cached[0]:
                return cached[1]
        state = session.state or {}
        turns = ordered_turns(state)
        last = turns[-1] if turns else {}
        requests = session.pending_requests() if cacheable else state.get('requests')
        value = (last.get('turnId'), _status({'requests': requests, 'turnStatus': last.get('status'),
                 'status': (state.get('threadRuntimeStatus') or {}).get('type')}))
        if cacheable:
            cache[session] = generation, value
        return value


class TaskMonitor:
    """One immutable task generation across reads and the shared change probe.

    All authenticated listeners of a gateway share its enabled-client inventory.
    UpdateBroker owns and retires the sole observer. Native directory reads
    have a bounded wait and never run on their own schedule.
    """

    def __init__(self):
        self.lock = threading.Lock()
        self.index_lock = threading.Lock()
        self.scope = None
        self.stream = None
        self.revision = 0
        self.previous = None
        self.indices = {}
        self.live = weakref.WeakKeyDictionary()
        self.pending = {}

    def _index(self, target):
        with self.index_lock:
            return self._read_index(target)

    def _read_index(self, target):
        store = target.store
        paths = sorted(p for p in store.home.glob('state_*.sqlite*') if not p.name.endswith('-shm'))
        stamp = tuple((p, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)
                      for p in paths for st in (p.stat(),))
        cached = self.indices.get(target.host)
        if stamp and cached and cached[:2] == (store, stamp):
            return cached[2]
        result = store.task_index(exclude_ide=not target.host.startswith('codex:'))
        self.indices[target.host] = (store, stamp, result)
        return result

    def members(self, target):
        return self._index(target)[0]

    def _codex(self, target, tasks, allow_side):
        host = target.host
        wsl = host.startswith('wsl:')
        if target.closed.is_set() or not wsl and not target.observation_enabled():
            return False
        local = not wsl and target.local
        members, indexed, complete = self._index(target) if local else ({}, {}, False)
        for sid, (turn, status) in indexed.items():
            if allow_side or not members[sid]:
                tasks[host, sid] = (turn, _status({'status': status}))
        with target.lock:
            sessions = tuple(target.live.items())
        for sid, session in sessions:
            if local and (sid not in members or (members[sid] and not allow_side)):
                continue
            value = _live(session, self.live)
            if value is None:
                continue
            # An older live snapshot cannot suppress a newer indexed turn.
            if sid in indexed and value[0] != indexed[sid][0] and value[1] != 'running':
                continue
            tasks[host, sid] = value
        if local and allow_side:
            directory = target.side_chats
            with directory.lock:
                chats = tuple(directory.chats.values())
            for chat in chats:
                if chat.parent in members and not members[chat.parent]:
                    value = _live(chat, self.live, temporary=True)
                    if directory.find(chat.id) is chat:
                        if value is not None:
                            tasks[host, chat.id] = value
                        elif not chat.closed:
                            complete = False
        return complete and not target.closed.is_set()

    def _directory(self, manager, entry):
        # A native adapter can block far longer than a mobile handoff. Do
        # not let it withhold other providers' confirmed running state or
        # queue an unbounded backlog. Never reuse a timed-out idle result.
        if entry in self.pending:
            return None
        provider = entry.split(':', 1)[0]
        if ':' in entry:
            instances = manager.instances
            with instances.lock:
                manager = instances.children.get(entry)
        if manager is None or manager.adapters.get(provider) is None:
            return None
        result = self.pending[entry] = Future()

        def read():
            try:
                value = manager.background_listing(provider)
                tasks = {}
                complete = self._desktop(value, entry, tasks)
                result.set_result((complete, tasks))
            except Exception:
                # A failing plugin contributes no authority and its response
                # or traceback must never be retained in the task projection.
                result.set_result((False, {}))

        threading.Thread(target=read, name='mobile-task-directory', daemon=True).start()
        return result

    @staticmethod
    def _desktop(value, entry, tasks):
        rows = value.get('sessions')
        if not isinstance(rows, list):
            return False
        complete = not (value.get('connected') is False or value.get('pending') or value.get('complete') is False)
        for row in rows:
            if not isinstance(row, dict) or not row.get('id'):
                complete = False
            elif not (row.get('archived') or row.get('readable') is False or row.get('available') is False):
                tasks[entry, row['id']] = (row.get('turnId'), _status(row))
        return complete

    @staticmethod
    def _scope(server):
        manager, root = server.desktop_sessions, server.bridge
        entries = tuple(sorted(manager.navigation_clients())) if manager else ('codex',)
        binding = []
        for entry in entries:
            if entry == 'codex' or entry.startswith(('codex:', 'wsl:')):
                target = root
                if entry != 'codex':
                    with root.entries.lock:
                        target = root.entries.bridges.get(entry)
                accounts = getattr(target, 'accounts', None)
                binding.append((id(target), accounts.index.get('activeId') if accounts else None))
            else:
                child = manager
                if ':' in entry:
                    with manager.instances.lock:
                        child = manager.instances.children.get(entry)
                binding.append((id(child), child.binding_epochs.get(entry.split(':')[0]) if child else None))
        return entries, binding, server.auth.config.get('mode')

    def snapshot(self, server):
        with self.lock:
            manager, root = server.desktop_sessions, server.bridge
            scope = self._scope(server)
            entries = scope[0]
            tasks = {}
            allow_side = server.auth.config.get('mode') != 'none'
            coverage, reads = {}, {}
            self.pending = {key: value for key, value in self.pending.items() if not value.done()}
            deadline = time.monotonic() + .6
            for entry in entries:
                complete = False
                try:
                    if manager:
                        manager.require_enabled(entry)
                    if entry == 'codex':
                        complete = self._codex(root, tasks, allow_side)
                        # Existing remote observers only. Never open an SSH tunnel
                        # to determine whether a sleeping device should stay online.
                        for host in root.hosts.hosts(cached=True):
                            complete = False
                            with root.lock:
                                target = root.remote_bridges.get(host)
                            if target:
                                self._codex(target, tasks, False)
                    elif entry.startswith(('codex:', 'wsl:')):
                        with root.entries.lock:
                            target = root.entries.bridges.get(entry)
                        complete = bool(target and self._codex(target, tasks, allow_side))
                    else:
                        read = self._directory(manager, entry)
                        if read is not None:
                            reads[entry] = read
                except (OSError, ValueError, RuntimeError, KeyError, AttributeError, TypeError):
                    complete = False
                coverage[entry] = complete
            for entry, read in reads.items():
                try:
                    coverage[entry], rows = read.result(timeout=max(0, deadline - time.monotonic()))
                    tasks.update(rows)
                except TimeoutError:
                    coverage[entry] = False
                finally:
                    if read.done():
                        self.pending.pop(entry, None)
            with self.index_lock:
                self.indices = {key: value for key, value in self.indices.items()
                                if ('codex' if key == 'local' else key) in entries}
            if self._scope(server) != scope:
                raise PermissionError('接入范围已变化，请重新核验')
            if self.scope != scope:
                self.stream = secrets.token_hex(16) if self.scope is not None else server.instance_id
                self.scope, self.previous, self.revision = scope, None, 0
            for (host, _), (_, status) in tasks.items():
                if status == 'unknown':
                    coverage[host if host in coverage else 'codex'] = False
            states = [status for _, status in tasks.values()]
            generation = (tasks, coverage)
            if generation != self.previous:
                self.revision += 1
                self.previous = generation
            return {'streamId': self.stream, 'revision': self.revision, 'sources': coverage,
                    'running': states.count('running'), 'waiting': states.count('waiting'),
                    'complete': all(coverage.values())}
