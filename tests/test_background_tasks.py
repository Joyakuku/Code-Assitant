"""Exercise the private HTTP listener and real passive history projections."""
import json
import sqlite3
import threading
import time
import unittest
from collections import OrderedDict
from types import SimpleNamespace
from unittest.mock import Mock, patch

import test_bridge as support
import test_terminal_websocket as wire
import test_update_subscriptions as updates
from bridge.api import background
from bridge.api.updates import parse_specs
from bridge.app.service import LiveSession
from bridge.clients.manager import ClientAdapters, DesktopSessions
from bridge.features.sessions import sync

ROOT = support.THREAD
SIDE = '11111111-1111-4111-8111-111111111111'
TEMP = '22222222-2222-4222-8222-222222222222'
OTHER = '33333333-3333-4333-8333-333333333333'
TASKS = '/api/mobile/tasks'


def path(sid):
    return '/api/sessions/' + sid + '/sync?background=1&host=local'


def live(sid, parent=None):
    session = LiveSession(sid)
    session.connected = session.origin_verified = True
    session.activity_only = True
    session.state = dict(id=sid, cwd='/workspace', modelProvider='openai', turns=[],
                         threadRuntimeStatus={'type': 'idle'})
    session.access = dict(canSend=True, canUseSideChat=True, runtime='desktop')
    if parent:
        session.attached_parent = dict(id=parent, available=True, host='local')
    return session


class PassivePresentationTests(unittest.TestCase):
    def test_final_projection_marks_empty_requests_and_removes_the_hint_on_a_new_question(self):
        session = live(ROOT)
        session.state['turns'] = [dict(turnId='t', status='completed', items=[
            dict(type='userMessage', id='q', content=[dict(type='text', text='question')]),
            dict(type='agentMessage', id='work', text='working', phase='commentary'),
            dict(type='agentMessage', id='a', text='done', phase='final_answer')])]

        def read():
            with session.condition:
                session.changed()
                timeline = session.sync_timeline
                timeline.update(session.timeline_view(True, sync_history=True), conversation=True)
                self.assertEqual(sync.background_tail(timeline), ('t', True))
                return background._readonly(sync.read(timeline, 'recent', limit=50))

        final = read()
        self.assertTrue(final['noPendingRequests'])
        self.assertTrue(final['rows'][0]['originalQuestion'])
        self.assertEqual(final['rows'][1]['kind'], 'processPage')
        session.state['requests'] = [dict(id='pending', method='item/tool/requestUserInput',
                                          params=dict(questions=[dict(id='q', question='private options')]))]
        waiting = read()
        self.assertNotIn('noPendingRequests', waiting)
        self.assertNotIn('private options', json.dumps(waiting))
        self.assertNotEqual(final['sourceVersion'], waiting['sourceVersion'])

    def test_only_verified_idle_discloses_absence_of_requests(self):
        meta = dict(connected=True, status='idle', requests=[], actions=dict(send=True),
                    approvalVersions=[dict(version='private')], access=dict(canSend=True))
        wire = dict(meta=meta, sourceVersion='v')
        page = background._readonly(wire)
        self.assertTrue(page['noPendingRequests'])
        self.assertNotIn('requests', page['meta'])
        self.assertNotIn('actions', page['meta'])
        self.assertNotIn('approvalVersions', page['meta'])
        self.assertFalse(page['meta']['access']['canSend'])
        for change in [dict(requests=[dict(id='a')]), dict(requests=None), dict(status='active'),
                       dict(connectionState='awaiting'), dict(connected=False), dict(loadingHistory=True)]:
            self.assertNotIn('noPendingRequests', background._readonly(dict(wire, meta={**meta, **change})))
        for change in [dict(sourceVersion=None), dict(pendingFinal=True)]:
            self.assertNotIn('noPendingRequests', background._readonly({**wire, **change}))


class BackgroundTests(unittest.TestCase):
    setUpClass = classmethod(support.HttpTests.setUpClass.__func__)
    request = support.HttpTests.request
    login = support.HttpTests.login
    websocket = updates.UpdateSubscriptionTests.websocket
    expect_one_change = updates.UpdateSubscriptionTests.expect_one_change

    def setUp(self):
        support.HttpTests.setUp(self)
        support.IntegrationTests.setUp(self)
        self.addCleanup(support.IntegrationTests.tearDown, self)
        self.server.bridge = self.bridge
        self.bridge.hosts = SimpleNamespace(hosts=Mock(return_value={}))
        self.headers = self.login()
        self.db = sqlite3.connect(self.root / 'state_5.sqlite')
        self.addCleanup(self.db.close)
        with self.db:
            self.db.execute('ALTER TABLE threads ADD COLUMN attached_thread_parent_id')
            self.db.execute('CREATE TABLE thread_turns(thread_id,turn_id,status)')
            for sid, parent in ((SIDE, ROOT), (OTHER, None)):
                self.db.execute("INSERT INTO threads SELECT ?,title,cwd,updated_at,archived,originator,source,rollout_path,? "
                                "FROM threads WHERE id=?", (sid, parent, ROOT))

    def get(self, url=TASKS, code=200):
        status, _, body = self.request('GET', url, headers=self.headers)
        self.assertEqual(status, code, body)
        return body

    def test_passive_coverage_without_reminders_or_session_discovery(self):
        self.assertEqual(self.request('GET', TASKS)[0], 401)
        auth = self.get('/api/auth')
        self.assertEqual(auth['backgroundTasks'], 1)
        self.assertIn('tasks', auth['updateTopics'])
        self.assertIsNone(self.server.notifications)
        with self.db:
            self.db.executemany("INSERT INTO thread_turns VALUES(?, 'turn', 'inProgress')",
                                [(ROOT,), (SIDE,), (OTHER,), (TEMP,)])
        with patch.object(self.bridge, 'session', side_effect=AssertionError), \
                patch.object(self.bridge.store, 'history', side_effect=AssertionError), \
                patch.object(self.bridge.store, 'task_index', wraps=self.bridge.store.task_index) as index:
            first = self.get()
            self.assertEqual(first, dict(streamId=auth['instanceId'], revision=1, running=3, waiting=0, complete=True, sources={'codex': True}))
            self.assertEqual(self.get(), first)
            self.assertEqual(index.call_count, 1)
            with self.db:
                self.db.execute('UPDATE threads SET archived=1 WHERE id=?', (ROOT,))
            self.assertEqual(self.get(), dict(first, running=1, revision=2))
            with self.db:
                self.db.execute("UPDATE thread_turns SET status='completed'")
            self.assertEqual(self.get(), dict(first, running=0, revision=3))
            self.bridge.hosts.hosts.return_value = {'remote': {}}
            self.assertEqual(self.get(), dict(first, running=0, revision=4, complete=False, sources={'codex': False}))
            self.assertFalse(self.bridge.remote_bridges)

    def test_live_waiting_and_temporary_targets_do_not_depend_on_alerts(self):
        self.bridge.live[ROOT] = root = live(ROOT)
        root.pending_requests = lambda: [dict(private='sensitive')]
        self.bridge.side_chats.chats[TEMP] = chat = SimpleNamespace(
            id=TEMP, parent=ROOT, ready=True, error=None, closed=False, condition=threading.Condition(),
            state=dict(turns=[], threadRuntimeStatus={'type': 'active'}))
        row = self.get()
        self.assertEqual((row['waiting'], row['running'], row['complete']), (1, 1, True))
        self.assertNotIn('sensitive', json.dumps(row))
        chat.state.update(requests=[{'id': 'private'}])
        self.assertEqual(self.get(), dict(row, revision=2, running=0, waiting=2))
        self.bridge.side_chats.chats.clear()
        self.assertEqual(self.get(), dict(row, revision=3, running=0))
        with self.db:
            self.db.execute('DROP TABLE thread_turns')
        self.assertEqual(self.get(), dict(row, revision=4, running=0, complete=False, sources={'codex': False}))

    def test_shared_live_observer_covers_changes_between_snapshot_and_subscribe(self):
        before = self.get()
        with self.db:
            self.db.execute("INSERT INTO thread_turns VALUES(?, 'turn', 'inProgress')", (ROOT,))
        connections = []
        for _ in range(2):
            conn, _ = self.websocket(self.headers)
            wire.TerminalSocketTests.send(conn, {'specs': [{'kind': 'tasks'}]})
            self.expect_one_change(conn)
            connections.append(conn)
        self.assertEqual(len(self.server.updates.sources), 1)
        self.assertEqual(self.get(), dict(before, running=1, revision=2))
        with self.db:
            self.db.execute("UPDATE thread_turns SET status='completed'")
        for conn in connections:
            conn.settimeout(5)
            self.expect_one_change(conn)
            conn.close()
        self.assertEqual(self.get(), dict(before, revision=3))
        deadline = time.monotonic() + 3
        while self.server.updates.sources and time.monotonic() < deadline:
            time.sleep(.01)
        self.assertFalse(self.server.updates.sources)
        self.assertEqual(self.get(), dict(before, revision=3))

    def test_recent_and_watch_are_read_only_and_tied_to_live_owner(self):
        self.bridge.live[ROOT] = session = live(ROOT)
        with patch.object(self.bridge, 'session', side_effect=AssertionError), \
                patch.object(self.bridge, '_refresh_async', side_effect=AssertionError), \
                patch.object(self.bridge, '_refresh_session_goal', side_effect=AssertionError), \
                patch.object(self.bridge, '_recover_watched_desktop', side_effect=AssertionError):
            recent = self.get(path(ROOT))
            meta = recent['meta']
            self.assertTrue(meta['access']['canUseSideChat'])
            self.assertEqual(meta['access']['runtime'], 'desktop')
            self.assertFalse(meta['access']['canSend'])
            self.assertNotIn('composerVersion', meta)
            self.assertNotIn('notificationRead', meta)
            self.assertTrue(session.activity_only)
            self.assertEqual(self.get(path(ROOT) + '&mode=watch')['version'], recent['sourceVersion'])
            spec = dict(kind='session', provider='codex', host='local', id=ROOT, entry='', background=True)
            probe, _, _ = background.source(self.server, spec)
            before = probe()
            with session.condition:
                session.state['turns'] = [dict(turnId='turn', status='completed', items=[
                    dict(type='agentMessage', id='a', text='final reply')])]
                session.changed()
            self.assertNotEqual(probe(), before)
            final = self.get(path(ROOT))
            self.assertNotEqual(final['sourceVersion'], recent['sourceVersion'])
            self.assertEqual(self.get(path(ROOT) + '&mode=watch')['version'], final['sourceVersion'])
            self.assertIn('final reply', json.dumps(final))
            self.assertTrue(final['noPendingRequests'])
            self.assertNotIn('requests', final['meta'])
            with session.condition:
                session.state['requests'] = [dict(id='pending', method='item/tool/requestUserInput',
                                                  params=dict(questions=[dict(id='q', question='secret form')]))]
                session.changed()
            pending = self.get(path(ROOT))
            self.assertNotIn('noPendingRequests', pending)
            self.assertNotIn('secret form', json.dumps(pending))
            self.bridge.live[ROOT] = live(ROOT)
            with self.assertRaises(background.Unavailable):
                probe()

    def test_side_binding_and_explicit_read_only_scope(self):
        self.bridge.live[SIDE] = live(SIDE, ROOT)
        self.get(path(SIDE), 403)
        self.get(path(SIDE) + '&parent=' + OTHER, 403)
        page = self.get(path(SIDE) + '&parent=' + ROOT)
        self.assertEqual(page['meta']['attachedParent']['id'], ROOT)
        with self.db:
            self.db.execute('UPDATE threads SET attached_thread_parent_id=? WHERE id=?', (OTHER, SIDE))
        self.get(path(SIDE) + '&parent=' + ROOT, 403)
        self.get(path(ROOT), 409)
        for arg in ('background=0', 'waitMs=500&mode=watch', 'mode=older', 'side=' + SIDE, 'deliveryId=x'):
            self.get(path(SIDE) + '&' + arg, 400)
        self.get(TASKS + '?host=remote', 400)
        self.assertEqual(self.request('POST', TASKS, {}, self.headers)[0], 405)
        spec = dict(kind='session', provider='codex', host='local', entry='', id=SIDE, background=True, parent=ROOT)
        self.assertEqual(parse_specs({'specs': [spec]}), [spec])
        for invalid in ([spec] * 3, [dict(spec, background=1)], [dict(spec, continuity='a' * 32)],
                        [{'kind': 'tasks', 'host': 'local'}]):
            with self.assertRaises(ValueError):
                parse_specs({'specs': invalid})

    def test_indexed_completion_cannot_certify_an_older_or_empty_answer(self):
        self.bridge.live[ROOT] = session = live(ROOT)
        initial = self.get(path(ROOT))['sourceVersion']
        with self.db:
            self.db.execute("ALTER TABLE thread_turns ADD COLUMN started_at INT")
            self.db.execute("INSERT INTO thread_turns VALUES(?, 'new', 'completed', 9)", (ROOT,))
        self.assertEqual(self.get()['running'], 0)
        self.assertEqual(self.get(path(ROOT) + '&mode=watch&ifVersion=' + initial),
                         dict(notModified=False, pendingFinal=True))
        for turn, messages in [('old', [dict(type='agentMessage', id='a', text='previous')]),
                               ('new', [dict(type='userMessage', id='q', text='prompt')]),
                               ('new', [dict(type='agentMessage', phase='commentary', id='a', text='draft')])]:
            with session.condition:
                session.state['turns'] = [dict(turnId=turn, status='completed', items=messages)]
                session.changed()
            page = self.get(path(ROOT))
            self.assertTrue(page['pendingFinal'])
            self.assertNotIn('sourceVersion', page)
        with session.condition:
            session.state['turns'][0]['items'] = [dict(type='agentMessage', id='a', text='finished')]
            session.changed()
        page = self.get(path(ROOT))
        self.assertEqual(page['sourceVersion'], self.get(path(ROOT) + '&mode=watch')['version'])

    def test_temporary_session_requires_the_same_live_child_and_parent(self):
        from bridge.features.sessions.side_chat import SideChat
        runtime = Mock()
        runtime.request.return_value = dict(thread=dict(id=TEMP, ephemeral=True), model='test', modelProvider='openai', cwd='/workspace')
        chat = SideChat(None, self.root, ROOT, '/workspace', dict(model='test', modelProvider='openai'),
                        runtime_factory=lambda *args: runtime)
        self.addCleanup(chat.close)
        self.bridge.side_chats.chats[TEMP] = chat
        runtime.reset_mock()
        spec = dict(kind='session', id=TEMP, parent=ROOT, host='local', entry='', provider='codex', background=True)
        probe, _, _ = background.source(self.server, spec)
        probe()
        url = path(TEMP) + '&parent=' + ROOT
        self.get(path(TEMP), 403)
        page = self.get(url)
        self.assertEqual(page['meta']['draftAccountIdentity'], 'temporary:' + TEMP)
        self.assertEqual(page['meta']['attachedParent']['id'], ROOT)
        self.assertEqual(page['sourceVersion'], self.get(url + '&mode=watch')['version'])
        self.assertNotIn('sideControl', page['meta'])
        self.bridge.side_chats.chats.clear()
        with self.assertRaises(KeyError):
            probe()
        self.get(url, 404)
        runtime.request.assert_not_called()

    def test_scope_rotation_revocation_and_restart_invalidate_previous_revisions(self):
        from bridge.features.sessions.task_status import TaskMonitor
        first = self.get()
        self.bridge.accounts.index['activeId'] = 'synthetic-replacement'
        second = self.get()
        self.assertNotEqual(first['streamId'], second['streamId'])
        self.assertEqual(second['revision'], 1)
        self.assertEqual(self.get(), second)
        self.server.instance_id = 'a' * 32
        self.server.mobile_tasks = TaskMonitor()
        self.assertEqual(self.get(), dict(first, streamId=self.server.instance_id))
        self.server.desktop_sessions = SimpleNamespace(
            navigation_clients=Mock(side_effect=[['codex'], []]), require_enabled=Mock())
        self.get(TASKS, 403)

    def desktop(self, adapter):
        manager = DesktopSessions.__new__(DesktopSessions)
        manager.read_lock, manager.closed = threading.RLock(), threading.Event()
        manager.adapters = ClientAdapters()
        manager.adapters['deepseek'] = adapter
        manager.config = {'enabled': {'deepseek': True}}
        manager.deepseek_restore_error, manager.instance = None, None
        manager.navigation_clients = lambda: ['codex', 'deepseek']
        manager.history_scans = OrderedDict()
        manager.binding_epochs, manager.binding_changes = {'deepseek': 2}, {'deepseek': 0}
        manager._draft_account_identity = lambda *args, **kwargs: 'a' * 64
        self.server.desktop_sessions = manager
        return manager

    def test_other_providers_use_one_directory_and_never_start_deferred_clients(self):
        manager = self.desktop(None)
        factory = Mock(side_effect=AssertionError('no client activation'))
        manager.adapters.defer('deepseek', factory)
        self.assertFalse(self.get()['sources']['deepseek'])
        self.get('/api/desktop-sessions/deepseek/sync?background=1&sessionId=chat', 409)
        factory.assert_not_called()
        rows = [dict(id='chat-' + str(n), status='active', title='sensitive') for n in range(100)]
        rows.extend([dict(id='archived', archived=True, status='active'), dict(id='wait', status='active', requests=[{}])])
        adapter = Mock()
        adapter.call.side_effect = lambda op: {'status': dict(connected=True), 'list': dict(sessions=rows)}[op]
        manager.adapters['deepseek'] = adapter
        first = self.get()
        self.assertEqual((first['running'], first['waiting'], first['complete']), (100, 1, True))
        self.assertNotIn('sensitive', json.dumps(first))
        self.assertEqual([args.args for args in adapter.call.call_args_list], [('status',), ('list',)])
        rows.append(dict(id='unknown', status='idle', runtimeKnown=False))
        self.assertFalse(self.get()['complete'])
        manager.binding_epochs['deepseek'] += 1
        self.assertNotEqual(self.get()['streamId'], first['streamId'])
        adapter.call.side_effect = OSError('offline')
        self.assertFalse(self.get()['complete'])

    def test_existing_deepseek_tail_has_no_write_grants_and_rechecks_binding(self):
        adapter = Mock()
        manager = self.desktop(adapter)
        url = '/api/desktop-sessions/deepseek/sync?background=1&sessionId=chat'
        detail = dict(connected=True, session=dict(id='chat', status='idle', capabilities={'stop': True}),
                      messages=[dict(turnId='t', turnStatus='completed', role='assistant', id='a', text='answer')],
                      history=dict(hasMore=False))
        adapter.call.return_value = detail
        with patch.object(manager, 'call', side_effect=AssertionError('no model catalog or file scan')):
            page = self.get(url)
            self.assertEqual(page['sourceVersion'], self.get(url + '&mode=watch')['version'])
            self.assertEqual(page['draftAccountIdentity'], 'a' * 64)
            self.assertNotIn('capabilities', page['session'])
            self.assertEqual(page['files'], [])

        def revoke(*args):
            manager.binding_epochs['deepseek'] += 1
            return detail

        adapter.call.side_effect = revoke
        self.assertNotIn('answer', json.dumps(self.get(url, 409)))

    def test_stalled_directory_cannot_mask_positive_evidence_or_queue_repeated_work(self):
        with self.db:
            self.db.execute("INSERT INTO thread_turns VALUES(?, 'turn', 'inProgress')", (ROOT,))
        slow, release = Mock(), threading.Event()
        self.desktop(slow)

        def blocked(action):
            release.wait(5)
            return dict(connected=True, sessions=[])

        slow.call.side_effect = blocked
        try:
            for _ in range(2):
                summary = self.get()
                self.assertEqual(summary['running'], 1)
                self.assertEqual(summary['sources'], dict(codex=True, deepseek=False))
                self.assertFalse(summary['complete'])
            slow.call.assert_called_once_with('status')
        finally:
            release.set()

    def test_idle_reads_reuse_the_live_sequence_and_do_not_keep_unobserved_owners_alive(self):
        session = self.bridge.live[ROOT] = live(ROOT)
        session.pending_requests = Mock(return_value=[])
        before = session.touched
        for _ in range(12):
            self.assertEqual(self.get()['revision'], 1)
        self.assertEqual(session.touched, before)
        session.pending_requests.assert_called_once()
        with session.condition:
            session.state['threadRuntimeStatus']['type'] = 'active'
            session.changed()
        self.assertEqual(self.get()['running'], 1)
        self.assertEqual(session.pending_requests.call_count, 2)
        spec = dict(kind='session', id=ROOT, host='local', entry='', provider='codex', background=True)
        probe, _, _ = background.source(self.server, spec)
        probe()
        self.assertGreater(session.touched, before)

    def test_background_subscription_requires_a_matching_parent_and_no_foreground_controls(self):
        parent = dict(kind='session', id=ROOT, host='local', entry='', provider='codex', background=True)
        child = dict(parent, id=SIDE, parent=ROOT)
        valid = [dict(kind='tasks'), parent, child, dict(kind='notifications')]
        self.assertEqual(parse_specs(dict(specs=valid)), valid)
        for invalid in ([parent, parent], [child, child], [parent, dict(child, parent=OTHER)],
                        [parent, dict(kind='clients')], [parent, {k: v for k, v in parent.items() if k != 'background'}]):
            with self.assertRaises(ValueError):
                parse_specs(dict(specs=invalid))
        self.assertEqual(self.request('POST', '/api/sessions/' + ROOT + '/stop?background=1', {}, self.headers)[0], 405)

    def test_independent_codex_and_wsl_use_existing_owners_only(self):
        independent, wsl = 'codex:' + 'a' * 32, 'wsl:' + 'b' * 32
        manager = self.desktop(None)
        manager.navigation_clients = lambda: [independent, wsl]
        manager.require_enabled = Mock()
        session = live(ROOT)
        session.state['threadRuntimeStatus']['type'] = 'active'
        local = SimpleNamespace(host=independent, local=True, observation_enabled=lambda: True,
                                lock=threading.RLock(), live={ROOT: session}, store=self.bridge.store,
                                side_chats=self.bridge.side_chats, closed=threading.Event())
        subsystem = SimpleNamespace(host=wsl, lock=threading.RLock(), live={OTHER: live(OTHER)}, closed=threading.Event())
        subsystem.live[OTHER].pending_requests = lambda: [{}]
        self.bridge.entries = SimpleNamespace(lock=threading.RLock(), bridges={independent: local, wsl: subsystem},
                                              get=Mock(side_effect=AssertionError('must not open an entry')), close=Mock())
        value = self.get()
        self.assertEqual((value['running'], value['waiting']), (1, 1))
        self.assertEqual(value['sources'], {independent: True, wsl: False})
        del self.bridge.entries.bridges[independent]
        second = self.get()
        self.assertNotEqual(value['streamId'], second['streamId'])
        self.assertEqual(second['running'], 0)
        self.bridge.entries.get.assert_not_called()
