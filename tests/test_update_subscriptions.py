"""Exercise authenticated updates over the gateway's actual HTTP listener."""
import base64
import http.client
import json
import os
import socket
import struct
import tempfile
import threading
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

from bridge.features.network.updates import Source, UpdateBroker
import test_bridge as support
import test_terminal_websocket as wire


class UpdateSubscriptionTests(unittest.TestCase):
    setUpClass = classmethod(support.HttpTests.setUpClass.__func__)
    setUp = support.HttpTests.setUp
    tearDown = support.HttpTests.tearDown
    request = support.HttpTests.request
    login = support.HttpTests.login

    def websocket(self, auth, *, origin=None, csrf=None):
        conn = self.private_socket()
        self.addCleanup(conn.close)
        fields = {**self.proxy_headers, 'Origin': origin or self.origin,
                  'Cookie': auth.get('Cookie', ''), 'Upgrade': 'websocket', 'Connection': 'Upgrade',
                  'Sec-WebSocket-Key': base64.b64encode(os.urandom(16)).decode(), 'Sec-WebSocket-Version': '13',
                  'Sec-WebSocket-Protocol': 'bridge.updates.v1, ' + (csrf or auth.get('X-CSRF-Token', ''))}
        conn.sendall(('GET /api/v2/updates HTTP/1.1\r\n' + ''.join(f'{key}: {value}\r\n' for key, value in fields.items()) + '\r\n').encode())
        header = bytearray()
        while not header.endswith(b'\r\n\r\n'):
            chunk = conn.recv(1)
            self.assertTrue(chunk)
            header.extend(chunk)
        return conn, bytes(header)

    def test_handshake_keeps_auth_origin_and_csrf_checks(self):
        auth = self.login()
        for result, credentials, origin, csrf in ((401, {}, None, None), (403, auth, 'https://wrong.example', None),
                                                   (403, auth, None, 'incorrect')):
            conn, header = self.websocket(credentials, origin=origin, csrf=csrf)
            self.assertIn(f' {result} '.encode(), header.splitlines()[0])
            conn.close()

    def test_observe_before_recheck_and_keep_changes_during_recheck(self):
        auth = self.login()
        owner = self.server.auth.key(auth['Cookie'].split('=', 1)[1])
        spec = dict(kind='session', provider='codex', entry='', host='local',
                    id='11111111-1111-4111-8111-111111111111')
        revision = 1
        checked = threading.Event()

        def recheck(server, target):
            self.assertEqual(target, spec)
            self.assertTrue(next(iter(server.updates.sources.values())).listeners)
            checked.set()
            return revision

        with patch('bridge.api.updates.source_for', return_value=(lambda: revision, None, .01)), \
                patch('bridge.api.session_resume.stamp', side_effect=recheck):
            for saved in (1, 1):
                ticket = self.server.updates.remember(owner, spec, saved)
                conn, _ = self.websocket(auth)
                wire.TerminalSocketTests.send(conn, {'specs': [dict(spec, continuity=ticket)]})
                if revision == 1:
                    self.assertTrue(checked.wait(2))
                    conn.settimeout(.15)
                    with self.assertRaises(socket.timeout):
                        self.expect_one_change(conn)
                    revision = 2
                conn.settimeout(3)
                self.expect_one_change(conn)
                conn.close()

    def expect_one_change(self, conn):
        while True:
            opcode, frame = wire.TerminalSocketTests.receive(conn)
            self.assertEqual(opcode, 1)
            if not frame.get('heartbeat'):
                self.assertEqual(frame, {'changed': [0], 'unavailable': []})
                return

    def test_shared_probes_idle_changes_reconnect_and_revocation(self):
        auth = self.login()
        revision = 0
        factory_calls = []

        def source(_server, spec, _owner):
            factory_calls.append(spec['kind'])
            return lambda: revision, None, .01

        def connect():
            conn, header = self.websocket(auth)
            self.assertIn(b'101 Switching Protocols', header)
            wire.TerminalSocketTests.send(conn, {'specs': [{'kind': 'clients'}, {'kind': 'notifications'}]})
            self.expect_changes(conn)
            return conn

        with patch('bridge.api.updates.source_for', source):
            first, second = connect(), connect()
            self.assertCountEqual(factory_calls, ['clients', 'notifications'])
            first.settimeout(.15)
            with self.assertRaises(socket.timeout):
                first.recv(1)
            first.settimeout(3)
            revision += 1
            self.expect_changes(first)
            self.expect_changes(second)
            first.close()
            recovered = connect()
            self.assertEqual(len(factory_calls), 2)
            self.server.auth.logout(auth['Cookie'].split('=', 1)[1])
            for conn in (second, recovered):
                self.assertEqual(wire.TerminalSocketTests.receive(conn), (8, struct.pack('!H', 4401)))
            deadline = time.monotonic() + 3
            while self.server.updates.sources and time.monotonic() < deadline:
                time.sleep(.01)
            self.assertFalse(self.server.updates.sources)

    def test_sse_and_native_endpoints_share_sources_and_revoke_together(self):
        auth = self.login()
        self.server.notifications = SimpleNamespace()
        factory = Mock(return_value=(lambda: 0, None, .01))
        with patch('bridge.api.updates.source_for', factory):
            native, header = self.websocket(auth)
            self.assertIn(b'101 Switching Protocols', header)
            wire.TerminalSocketTests.send(native, {'specs': [{'kind': 'notifications'}]})
            self.assertEqual(wire.TerminalSocketTests.receive(native), (1, {'changed': [0], 'unavailable': []}))
            sse = self.private_connection(3)
            self.addCleanup(sse.close)
            sse.request('GET', '/api/updates', headers=auth)
            response = sse.getresponse()
            self.addCleanup(response.close)
            self.assertEqual(response.status, 200)
            self.assertEqual(self.next_event(response), b'data: changed\n')
            factory.assert_called_once()
            self.server.auth.logout(auth['Cookie'].split('=', 1)[1])
            self.assertEqual(wire.TerminalSocketTests.receive(native), (8, struct.pack('!H', 4401)))
            self.assertEqual(response.read().strip(), b'')
            deadline = time.monotonic() + 3
            while self.server.updates.sources and time.monotonic() < deadline:
                time.sleep(.01)
            self.assertFalse(self.server.updates.sources)

    def expect_changes(self, conn):
        seen = set()
        while seen != {0, 1}:
            opcode, value = wire.TerminalSocketTests.receive(conn)
            self.assertEqual(opcode, 1)
            if not value.get('heartbeat'):
                self.assertEqual(value['unavailable'], [])
                seen.update(value['changed'])

    def test_quota_continuation_observes_public_state_without_running_tasks(self):
        auth = self.login()
        continuation = Mock()
        continuation.public.return_value = {'enabled': False}
        accounts = SimpleNamespace(monitor=SimpleNamespace(continuation=continuation))
        with patch.object(self.server.bridge, 'accounts', accounts, create=True):
            conn, header = self.websocket(auth)
            self.assertIn(b'101 Switching Protocols', header)
            wire.TerminalSocketTests.send(conn, {'specs': [{'kind': 'quota-continuation'}]})
            self.assertEqual(wire.TerminalSocketTests.receive(conn), (1, {'changed': [0], 'unavailable': []}))
            continuation.public.return_value = {'enabled': True}
            self.assertEqual(wire.TerminalSocketTests.receive(conn), (1, {'changed': [0], 'unavailable': []}))
            conn.close()
            self.assertTrue(all(call[0] == 'public' for call in continuation.mock_calls))

    def test_quota_subscription_rejects_mutation_fields(self):
        from bridge.api.updates import parse_specs
        for field in ('enabled', 'threadId', 'excluded'):
            with self.assertRaises(ValueError):
                parse_specs({'specs': [{'kind': 'quota-continuation', field: True}]})

    def test_side_directory_tracks_only_attached_metadata_and_never_activates(self):
        from bridge.api.updates import parse_specs
        from bridge.api.update_sources import source_for
        topic = dict(kind='side-directory', provider='codex', host='local', entry='', id=support.THREAD)
        for invalid in [dict(host='ssh'), dict(provider='claude'), dict(id='bad'), dict(action='create')]:
            with self.assertRaises(ValueError):
                parse_specs({'specs': [dict(topic, **invalid)]})
        rows = []
        target = SimpleNamespace(local=True, store=SimpleNamespace(attached_children=lambda parent:
            [dict(row) for row in rows if row['attachedParentId'] == parent]),
            side_chats=SimpleNamespace(directory_entries=lambda parent: []))
        server = SimpleNamespace(bridge=SimpleNamespace(for_host=lambda _: target), desktop_sessions=None,
                                 auth=SimpleNamespace(config={'mode':'password'}))
        spec, = parse_specs({'specs': [topic]})
        probe, _, _ = source_for(server, spec, 'device')
        empty = probe()
        rows.append(dict(id='sibling', attachedParentId='other', title='other'))
        self.assertEqual(empty, probe())
        rows.append(dict(id='new', attachedParentId=support.THREAD, title='saved'))
        created = probe()
        self.assertNotEqual(empty, created)
        rows[-1]['title'] = 'renamed'
        self.assertNotEqual(created, probe())
        rows.pop()
        self.assertEqual(empty, probe())
        server.auth.config['mode'] = 'none'
        with self.assertRaises(PermissionError):
            probe()

    def test_side_directory_stream_reports_desktop_changes_without_payloads(self):
        topic = dict(kind='side-directory', provider='codex', host='local', entry='', id=support.THREAD)
        rows = []
        target = self.server.bridge
        target.local = True
        target.store = SimpleNamespace(attached_children=lambda parent: list(rows))
        target.side_chats = SimpleNamespace(directory_entries=lambda parent: [])
        auth = self.login()
        payload = {'specs': [topic]}
        self.assertEqual(self.request('POST', '/api/updates', payload, {'Cookie': auth['Cookie']})[0], 403)
        conn = self.private_connection(6)
        self.addCleanup(conn.close)
        conn.request('POST', '/api/updates', json.dumps(payload), {**auth, 'Origin': self.origin,
                     'Content-Type': 'application/json'})
        response = conn.getresponse()
        self.addCleanup(response.close)
        self.assertEqual(response.status, 200)
        for _ in range(2):
            self.assertEqual(json.loads(self.next_event(response)[6:]), {'changed': [0], 'unavailable': []})
            rows.append(dict(id='desktop-child', title='private title', cwd='/private'))

    def test_authenticated_topic_capabilities_match_the_subscription_validator(self):
        from bridge.api.updates import KINDS
        status, _, body = self.request('GET', '/api/auth', headers={'X-Forwarded-For': '192.0.2.1'})
        self.assertEqual(status, 403)
        self.assertNotIn('updateTopics', body)
        auth = self.login()
        status, _, value = self.request('GET', '/api/auth', headers=auth)
        self.assertEqual(status, 200)
        self.assertEqual(value['updateTopics'], sorted(KINDS))
        self.assertIn('quota-continuation', value['updateTopics'])

    def test_native_subscription_wakes_only_on_notification_revisions(self):
        from bridge.features.notifications.events import MobileEvents
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        events = MobileEvents(directory.name)
        self.server.notifications = SimpleNamespace(mobile=events, data_dir=events.path.parent)
        auth = self.login()
        conn = self.private_connection(3)
        self.addCleanup(conn.close)
        conn.request('GET', '/api/updates', headers=auth)
        response = conn.getresponse()
        self.addCleanup(response.close)
        self.assertEqual(response.status, 200)
        self.assertEqual(response.getheader('Content-Type'), 'text/event-stream')
        self.assertEqual(self.next_event(response), b'data: changed\n')
        events.append(['event'], {'id': 'fixture', 'host': 'local'}, 'Private title', 'Private body', True)
        self.assertEqual(self.next_event(response), b'data: changed\n')
        self.assertEqual(self.request('GET', '/api/auth', headers=auth)[0], 200)

    def next_event(self, response):
        for _ in range(5):
            line = response.readline()
            if line.startswith(b'data: '):
                return line
        self.fail('No event')


class BrokerTests(unittest.TestCase):
    def test_failing_followup_uses_backoff_until_source_is_stable(self):
        delays = []
        states = []
        released = Mock()
        attempts = [0]

        def watch(value, interval):
            if attempts[0] == 3 and value == 0:
                return
            raise OSError('offline')

        def factory():
            attempts[0] += 1
            values = iter([0, 1])
            return lambda: next(values), watch, 1

        def pause(delay):
            delays.append(delay)
            if len(delays) == 10:
                source.stop.set()

        source = Source(factory, released)
        source.stop.wait = pause
        listener = Mock()
        listener.set.side_effect = lambda: states.append(source.state)
        source.listeners.add(listener)
        source.run(released)
        self.assertEqual(delays, [1, 2, 1, 2, 4, 8, 16, 30, 30, 30])
        self.assertEqual(states[:4], [(1, False), (2, True), (3, False), (4, True)])
        self.assertEqual(states[-1][1], True)
        released.assert_called_once_with()

    def test_local_directory_probes_never_enumerate_other_hosts(self):
        from bridge.api.update_sources import source_for
        from bridge.api.updates import parse_specs
        spec = dict(kind='local-list', provider='codex', entry='')
        for other in (dict(provider='deepseek'), dict(entry='desktop'), dict(entry='wsl:other')):
            with self.assertRaises(ValueError):
                parse_specs({'specs': [{**spec, **other}]})
        with tempfile.TemporaryDirectory(dir='.tmp') as home:
            root = Mock(local=True, host='local', codex_home=Path(home))
            root.session_pins.path = Path(home) / 'pins'
            root.for_host.return_value = root
            manager = Mock()
            probe, wait, interval = source_for(SimpleNamespace(bridge=root, desktop_sessions=manager), spec, 'fixture')
            self.assertIsNone(wait)
            self.assertEqual(interval, 5)
            before = probe()
            (Path(home) / 'state_1.sqlite').touch()
            for _ in range(6):
                self.assertNotEqual(probe(), before)
            root.hosts.hosts.assert_not_called()
            root.entries.hosts.assert_not_called()
            root.list.assert_not_called()
            self.assertEqual(manager.require_enabled.call_count, 7)
            manager.require_enabled.side_effect = PermissionError
            with self.assertRaises(PermissionError):
                probe()

    def test_ticket_capacity_evicts_oldest_and_close_discards_all(self):
        broker = UpdateBroker()
        spec = {'kind': 'session', 'id': 'fixture'}
        tickets = [broker.remember('first', spec, n) for n in range(257)]
        self.assertEqual(len(broker.checkpoints), 256)
        self.assertFalse(broker.consume(tickets[0], 'first', spec, 0))
        self.assertTrue(broker.consume(tickets[1], 'first', spec, 1))
        self.assertFalse(broker.consume(tickets[2], 'first', dict(spec, id='other'), 2))
        broker.close()
        self.assertFalse(broker.checkpoints)
        self.assertIsNone(broker.remember('first', spec, 258))

    def test_terminal_revisions_are_not_shared_between_logins(self):
        broker = UpdateBroker(sources=2)
        self.addCleanup(broker.close)
        one, two = threading.Event(), threading.Event()
        specs = [{'kind': 'terminal', 'id': 'same'}]
        def factory(_):
            return lambda: 0, None, 30
        a = broker.acquire(specs, factory, one, owner='first')
        b = broker.acquire(specs, factory, two, owner='second')
        self.assertIsNot(a[0][1], b[0][1])
        with self.assertRaises(OverflowError):
            broker.acquire(specs, factory, threading.Event(), owner='third')
        broker.release(a, one)
        broker.release(b, two)
        self.assertFalse(broker.sources)
