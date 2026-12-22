"""Passive native observation, with a private IPC fixture and no real launcher."""
import os
import sys
from contextlib import contextmanager
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch

from bridge.app.service import Bridge
from bridge.clients.codex import desktop_runtime as runtime
from bridge.clients.manager import DesktopSessions
from test_bridge import DesktopFixture, ROOT


class CodexRuntimeObservationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir=ROOT / '.tmp')
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.app = self.home / 'fixture-app'
        self.app.touch()
        self.fixture = DesktopFixture(self.home)
        self.addCleanup(self.fixture.close)
        self.bridge = Bridge(self.home, self.home / 'data', codex_bin=self.home / 'fixture-cli')
        self.addCleanup(self.bridge.close)
        self.bridge.accounts.index['desktopExecutable'] = str(self.app)
        self.manager = DesktopSessions(self.home / 'data', self.bridge, gateway_running=True)
        self.addCleanup(self.manager.close)
        self.assertIs(self.bridge.desktop_sessions, self.manager)
        self.manager.config.setdefault('enabled', {})['codex'] = True
        self.endpoint = {'path': self.fixture.path, 'generation': 'first', 'controlToken': 'a' * 64,
                         'record': {'app': {'image': os.path.normcase(str(self.app.resolve()))}}}
        self.root = runtime.private_directory(runtime.directory(self.home))
        self.publish('settings')
        runtime.record_preparation(self.home, 'fixture', complete=True)
        self.lookup = self.mock(runtime, 'hosted_endpoint', return_value=self.endpoint)
        self.mock(runtime, 'verify_hosted_peer')
        self.launch = self.mock('bridge.clients.lifecycle', 'launch_client')
        self.configure = self.mock(runtime, 'configure')
        self.activate = self.mock(self.bridge, 'activate')

    def mock(self, target, method, **kwargs):
        stub = (patch(target + '.' + method, **kwargs) if isinstance(target, str)
                else patch.object(target, method, **kwargs))
        self.addCleanup(stub.stop)
        return stub.start()

    def publish(self, name):
        runtime._write(self.root / (name + '.json'), '{}')

    def settle(self):
        thread = self.manager.runtime_probe
        if thread:
            thread.join(3)
            self.assertFalse(thread.is_alive())
        self.configure.assert_not_called()
        self.launch.assert_not_called()
        self.activate.assert_not_called()
        self.assertFalse(self.bridge.live)

    def tick(self):
        self.bridge._recover_desktop_transport()
        self.settle()

    def test_gateway_before_app_and_restarted_app_only_initialize_a_follower(self):
        self.tick()
        self.lookup.assert_not_called()
        self.assertFalse(self.fixture.requests)
        self.publish('active')
        self.tick()
        self.assertTrue(self.bridge.desktop_connection_ready())
        self.tick()
        self.assertEqual(len(self.fixture.requests), 1)
        self.bridge.ipc.close()
        self.endpoint['generation'] = 'next'
        self.publish('active')
        self.tick()
        self.assertTrue(self.bridge.desktop_connection_ready())
        self.assertEqual([(request['method'], request['params']['generation']) for request in self.fixture.requests],
                         [('initialize', 'first'), ('initialize', 'next')])

    def test_gateway_restart_joins_an_existing_app_without_waiting_for_a_mobile_request(self):
        self.publish('active')
        self.manager._prepare_codex_runtime({'executable': str(self.app), 'dataDirectory': str(self.home)})
        self.manager.runtime_preparation_thread.join(3)
        self.settle()
        self.assertTrue(self.bridge.desktop_connection_ready())
        self.assertEqual([r['method'] for r in self.fixture.requests], ['initialize'])

    def test_live_entrance_is_sufficient_without_a_historical_receipt(self):
        self.publish('active')
        (self.root/'preparation.json').unlink()
        self.tick()
        self.assertTrue(self.bridge.desktop_connection_ready())
        self.assertFalse((self.root/'preparation.json').exists())
        self.assertEqual([r['method'] for r in self.fixture.requests], ['initialize'])

    def test_failed_initialization_receipt_does_not_block_a_verified_live_entrance(self):
        self.publish('active')
        runtime.record_preparation(self.home, 'fixture', complete=False)
        before = (self.root/'preparation.json').read_bytes()
        self.tick()
        self.assertTrue(self.bridge.desktop_connection_ready())
        self.assertEqual((self.root/'preparation.json').read_bytes(), before)
        self.assertEqual([r['method'] for r in self.fixture.requests], ['initialize'])

    def test_disabled_or_unverified_entrance_never_uses_legacy_router(self):
        self.publish('active')
        self.manager.config['enabled']['codex'] = False
        self.tick()
        self.lookup.assert_not_called()
        self.manager.config['enabled']['codex'] = True
        with patch('bridge.clients.codex.ipc.connect_stream') as connect:
            self.lookup.return_value = None
            self.tick()
            self.tick()
            self.assertEqual(self.lookup.call_count, 1)
            self.publish('active')
            self.lookup.return_value = self.endpoint
            self.endpoint['record']['app']['image'] = 'not-the-selected-application'
            self.tick()
            connect.assert_not_called()
        self.assertFalse(self.fixture.requests)

    def test_busy_gate_does_not_block_and_concurrent_ticks_share_a_single_probe(self):
        self.publish('active')
        with self.bridge.accounts.gate:
            self.tick()
        self.lookup.assert_not_called()
        entered, release = threading.Event(), threading.Event()

        def wait_for_endpoint(home):
            entered.set()
            if not release.wait(3):
                raise TimeoutError()
            return self.endpoint

        self.lookup.side_effect = wait_for_endpoint
        self.bridge._recover_desktop_transport()
        try:
            self.assertTrue(entered.wait(2))
            self.bridge._recover_desktop_transport()
            self.assertEqual(self.lookup.call_count, 1)
            self.manager.runtime_preparation_cancel.set()
        finally:
            release.set()
        self.settle()
        self.assertFalse(self.fixture.requests)
        self.assertIsNone(self.bridge.ipc.socket)

    def test_failed_probe_budget_is_per_native_publication(self):
        self.publish('active')
        with patch('bridge.clients.codex.ipc.connect_stream', side_effect=ConnectionRefusedError()) as connect:
            for _ in range(8):
                self.tick()
                stamp, count, _ = self.manager.runtime_failure
                self.manager.runtime_failure = (stamp, count, 0)
            self.assertEqual(connect.call_count, 3)
        self.publish('active')
        self.tick()
        self.assertTrue(self.bridge.desktop_connection_ready())
        self.assertEqual([r['method'] for r in self.fixture.requests], ['initialize'])

    def test_generation_lost_during_handshake_does_not_make_gateway_ready(self):
        self.publish('active')
        self.lookup.side_effect = [self.endpoint, None]
        self.tick()
        self.assertIsNone(self.bridge.ipc.client_id)
        self.assertIsNone(self.bridge.ipc.socket)
        self.assertEqual([r['method'] for r in self.fixture.requests], ['initialize'])

    def test_stale_portable_registration_is_reported_without_connecting_or_writing(self):
        self.mock(runtime, 'launch_registered', return_value=True)
        issue = self.mock(runtime, 'registration_issue')
        observe = self.mock(self.manager, 'observe_codex_runtime')
        register = self.mock(self.bridge.accounts, 'register_desktop_launch')
        for state in ('exitRequired', 'repairRequired'):
            issue.return_value = state
            self.assertEqual(self.bridge.accounts_control({'action': 'desktopLaunchStatus', 'probe': True}),
                             {'state': state, 'registered': False})
        observe.assert_not_called()
        register.assert_not_called()

    @unittest.skipUnless(sys.platform == 'win32', 'Windows launch watch')
    def test_registered_gateway_observes_last_tick_without_repeating_registration(self):
        from types import SimpleNamespace
        from bridge.clients import manager as module
        self.mock(runtime, 'launch_registered', return_value=True)
        self.mock(self.manager, '_start_codex_notifications')  # Exercise the independent polling fallback.
        save = self.mock(self.bridge.accounts, 'register_desktop_launch', return_value={'registered': True})
        # Drive the worker synchronously with a deterministic clock.
        with patch.object(module, 'threading') as threads:
            self.bridge.accounts_control({'action': 'registerDesktopLaunch', 'confirmed': True})
            threads.Thread.return_value.start.assert_called_once()
        self.assertIsNotNone(self.manager.launch_watch)
        seconds = self.bridge.accounts_control({'action': 'desktopLaunchStatus'})['watchSeconds']
        self.assertTrue(295 <= seconds <= 300)
        with patch.object(self.manager, 'runtime_probe', SimpleNamespace(is_alive=lambda: True)):
            status = self.bridge.accounts_control({'action': 'desktopLaunchStatus'})
            self.assertEqual((status['state'], status['registered']), ('connecting', True))
            self.assertTrue(295 <= status['watchSeconds'] <= seconds)
        end = self.manager.launch_watch_until
        self.bridge.accounts_control({'action': 'desktopLaunchStatus', 'probe': True})
        self.assertEqual(self.manager.launch_watch_until, end)
        now = end - 300
        polls = []
        def advance(delay):
            nonlocal now
            self.assertLessEqual(delay, 3)
            polls.append(delay)
            now += delay
            if now >= end:
                self.publish('active')
            return False
        observe = self.mock(self.manager, 'observe_codex_runtime')
        with patch.object(module, 'time', SimpleNamespace(monotonic=lambda: now)), \
                patch.object(self.manager.runtime_preparation_cancel, 'wait', side_effect=advance):
            self.manager._watch_codex_launch(self.manager.launch_watch)
        self.assertEqual(sum(polls), 300)
        self.assertEqual(self.manager.launch_watch_until, 0)
        observe.assert_called_once_with()
        save.assert_called_once_with()
        self.settle()

    @unittest.skipUnless(sys.platform == 'win32', 'Windows launch watch')
    def test_watch_is_read_only_and_stops_on_registration_change_or_disable(self):
        self.mock(runtime, 'launch_registered', return_value=True)
        self.mock(self.manager, '_start_codex_notifications')
        save = self.mock(self.bridge.accounts, 'register_desktop_launch')
        observe = self.mock(self.manager, 'observe_codex_runtime', return_value=None)
        for change in ('settings', 'takeover', 'disable'):
            self.manager.config['enabled']['codex'] = True
            with patch('bridge.clients.manager.threading'):
                self.bridge.accounts_control({'action': 'desktopLaunchStatus', 'probe': True})
            observe.assert_called_once_with(manual=True)
            observe.reset_mock()
            if change == 'disable':
                self.manager.config['enabled']['codex'] = False
            else:
                runtime._write(self.root / (change + '.json'), '{"changed":true}')
            self.publish('active')
            with patch.object(self.manager.runtime_preparation_cancel, 'wait', return_value=False) as wait:
                self.manager._watch_codex_launch(self.manager.launch_watch)
            wait.assert_called_once()
            observe.assert_not_called()
            self.assertEqual(self.manager.launch_watch_until, 0)
        save.assert_not_called()

    @unittest.skipUnless(sys.platform == 'win32', 'Windows native directory notifications')
    def test_native_publication_wakes_once_and_reconnects_without_a_tick(self):
        from bridge.platforms.windows import local_service
        armed = threading.Event()
        connected = threading.Event()
        original = local_service.record_changes

        @contextmanager
        def changes(path):
            with original(path) as wait:
                armed.set()
                yield wait

        def endpoint(home):
            connected.set()
            return self.endpoint

        self.lookup.side_effect = endpoint
        cancelled = self.manager.runtime_preparation_cancel
        with patch.object(local_service, 'record_changes', changes):
            self.manager._start_codex_notifications(cancelled)
            self.assertTrue(armed.wait(2))
            watcher = self.manager.runtime_notifications[2]
            self.manager._start_codex_notifications(cancelled)
            self.assertIs(watcher, self.manager.runtime_notifications[2])
            for generation in ('first', 'second'):
                self.endpoint['generation'] = generation
                connected.clear()
                self.publish('active')
                self.assertTrue(connected.wait(2))
                self.settle()
                self.assertTrue(self.bridge.desktop_connection_ready())
                self.bridge.ipc.close()
            cancelled.set()
            watcher.join(2)
        self.assertFalse(watcher.is_alive())
        self.assertEqual([(r['method'], r['params']['generation']) for r in self.fixture.requests],
                         [('initialize', 'first'), ('initialize', 'second')])

    @unittest.skipUnless(sys.platform == 'win32', 'Windows native directory notifications')
    def test_registration_published_after_active_wakes_only_when_both_are_present(self):
        (self.root / 'settings.json').unlink()
        self.publish('active')
        inspected = threading.Event()
        connected = threading.Event()
        from bridge.clients.codex import desktop_runtime_selection
        original = desktop_runtime_selection.record_stamp

        def stamp(home):
            value = original(home)
            if not value[0]:
                inspected.set()
            return value

        def endpoint(home):
            connected.set()
            return self.endpoint

        self.lookup.side_effect = endpoint
        with patch.object(desktop_runtime_selection, 'record_stamp', stamp):
            self.manager._start_codex_notifications(self.manager.runtime_preparation_cancel)
            self.assertTrue(inspected.wait(2))
            self.lookup.assert_not_called()
            self.publish('settings')
            self.assertTrue(connected.wait(2))
            self.settle()
            self.assertTrue(self.bridge.desktop_connection_ready())

    @unittest.skipUnless(sys.platform == 'win32', 'Windows native directory notifications')
    def test_notice_rechecks_stamp_but_cannot_bypass_budget_or_disable(self):
        from bridge.clients.codex.desktop_runtime_selection import record_stamp
        from bridge.platforms.windows import local_service
        waiting, wake = threading.Event(), threading.Event()

        @contextmanager
        def changes(path):
            def wait(timeout):
                waiting.set()
                changed = wake.wait(timeout / 1000)
                wake.clear()
                return changed
            yield wait

        def signal():
            waiting.clear()
            wake.set()
            self.assertTrue(waiting.wait(2))
            self.settle()

        with patch.object(local_service, 'record_changes', changes):
            self.manager._start_codex_notifications(self.manager.runtime_preparation_cancel)
            self.assertTrue(waiting.wait(2))
            self.publish('active')
            self.manager.runtime_failure = (record_stamp(self.home), 3, 0)
            signal()
            self.publish('preparation')
            signal()
            self.manager.config['enabled']['codex'] = False
            self.publish('active')
            wake.set()
            watcher = self.manager.runtime_notifications[2]
            watcher.join(2)
            self.assertFalse(watcher.is_alive())
        self.lookup.assert_not_called()
        self.assertFalse(self.fixture.requests)

    @unittest.skipUnless(sys.platform == 'win32', 'Windows native directory notifications')
    def test_notification_handle_requires_private_directory_and_fallback_survives_failure(self):
        from bridge.platforms.windows import local_service
        ordinary = self.home / 'ordinary'
        ordinary.mkdir()
        with self.assertRaises(PermissionError):
            with local_service.record_changes(ordinary):
                self.fail('inherited directory accepted')
        with patch.object(local_service, 'record_changes', side_effect=OSError('unavailable')):
            self.manager._start_codex_notifications(self.manager.runtime_preparation_cancel)
            watcher = self.manager.runtime_notifications[2]
            watcher.join(2)
            self.assertFalse(watcher.is_alive())
        self.publish('active')
        self.tick()
        self.assertTrue(self.bridge.desktop_connection_ready())

    def test_local_registration_is_distinct_from_passive_status_and_mobile_actions(self):
        register = self.mock(self.bridge.accounts, 'register_desktop_launch', return_value={'registered': True})
        self.mock(runtime, 'launch_registered', return_value=True)
        command = {'action': 'registerDesktopLaunch', 'confirmed': True}
        self.assertEqual(self.bridge.accounts_control({'action': 'desktopLaunchStatus'}),
                         {'state': 'disconnected', 'registered': True})
        for invalid in ({'action': command['action']}, dict(command, confirmed=1), dict(command, entry='local'),
                        dict(command, executable='/tmp/untrusted')):
            with self.assertRaises(ValueError):
                self.bridge.accounts_control(invalid)
        self.manager.config['enabled']['codex'] = False
        with self.assertRaises(ValueError):
            self.bridge.accounts_control(command)
        self.manager.config['enabled']['codex'] = True
        with self.assertRaises(ValueError):
            self.bridge.accounts.control(command)
        register.assert_not_called()
        self.assertEqual(self.bridge.accounts_control(command), {'registered': True})
        register.assert_called_once_with()
        self.settle()

    def exhaust_windows_pipe(self, error):
        self.publish('active')
        self.mock(runtime, 'launch_registered', return_value=True)
        self.mock(runtime, 'registration_issue', return_value=None)
        with patch('bridge.clients.codex.ipc.connect_stream', side_effect=error) as connect:
            for attempt in range(3):
                self.tick()
                stamp, count, _ = self.manager.runtime_failure
                self.assertEqual(count, attempt + 1)
                self.manager.runtime_failure = stamp, count, 0
            self.tick()
            self.assertEqual(connect.call_count, 3)
        return stamp

    @unittest.skipUnless(sys.platform == 'win32', 'Windows named pipe')
    def test_late_windows_pipe_recovers_after_slow_interval(self):
        stamp = self.exhaust_windows_pipe(ConnectionRefusedError())
        self.assertEqual(self.manager.runtime_recovery[0], stamp)
        self.manager.runtime_recovery = stamp, 0
        self.tick()
        self.assertTrue(self.bridge.desktop_connection_ready())
        self.assertIsNone(self.manager.runtime_recovery)
        self.assertEqual([r['method'] for r in self.fixture.requests], ['initialize'])

    @unittest.skipUnless(sys.platform == 'win32', 'Windows named pipe')
    def test_windows_access_denied_never_schedules_slow_retry(self):
        self.exhaust_windows_pipe(PermissionError())
        self.assertIsNone(self.manager.runtime_recovery)
        self.tick()
        self.assertFalse(self.fixture.requests)

    def test_local_check_can_recover_exhausted_publication_without_automatic_retry(self):
        self.publish('active')
        self.mock(runtime, 'launch_registered', return_value=True)
        with patch('bridge.clients.codex.ipc.connect_stream', side_effect=ConnectionRefusedError()) as connect:
            for _ in range(3):
                self.tick()
                stamp, count, _ = self.manager.runtime_failure
                self.manager.runtime_failure = (stamp, count, 0)
            self.bridge.accounts_control({'action': 'desktopLaunchStatus'})
            self.tick()
            self.assertEqual(connect.call_count, 3)
            self.bridge.accounts_control({'action': 'desktopLaunchStatus', 'probe': True})
            self.bridge.accounts_control({'action': 'desktopLaunchStatus', 'probe': True})
            self.assertEqual(connect.call_count, 4)
        self.manager.runtime_failure = (stamp, 4, 0)
        self.tick()
        self.assertFalse(self.fixture.requests)
        state = self.bridge.accounts_control({'action': 'desktopLaunchStatus', 'probe': True})
        self.assertEqual(state, {'state': 'connected', 'registered': True})
        self.settle()
        self.assertEqual([r['method'] for r in self.fixture.requests], ['initialize'])

    def test_local_control_and_tray_round_trip_never_start_or_replay(self):
        from types import SimpleNamespace
        from bridge.app.console import register_desktop, snapshot
        from bridge.app.lifecycle import GatewayControl
        from bridge.app.upgrade import Coordinator
        from bridge.app.upgrade_gate import UpgradeGate
        manager = Coordinator(self.home / 'data' / 'config.json')
        registered = self.mock(runtime, 'launch_registered', return_value=False)
        def record():
            registered.return_value = True
            return {'registered': True}
        save = self.mock(self.bridge.accounts, 'register_desktop_launch', side_effect=record)
        server = SimpleNamespace(instance_id='local-test', auth=SimpleNamespace(gateway_id='fixture'),
                                 bridge=self.bridge, desktop_sessions=self.manager)
        gate = UpgradeGate(server, dict(origin='', port=1, systemd=False, socketActivation=False),
                           ready=lambda: True)
        control = GatewayControl(manager.directory)
        self.addCleanup(control.close)
        control.start(self.fail, instance_id=server.instance_id, accounts=self.bridge.accounts_control,
                      upgrade=gate)
        with patch('bridge.app.upgrade.health') as health:
            state = snapshot(manager)
            self.assertTrue(state.can_register)
            self.assertFalse(state.origin)
            register_desktop(manager, state.instance)
            register_desktop(manager, state.instance)
            self.assertEqual(snapshot(manager).desktop_detail, '未连接 · 已登记下次启动')
            self.publish('active')
            self.assertEqual(snapshot(manager, probe=True).desktop_detail, '已连接 · 已登记下次启动')
            health.assert_called_with(1, server.instance_id)
            gate.draining = True
            with self.assertRaises(ValueError):
                register_desktop(manager, state.instance)
        save.assert_called_once_with()
        self.assertEqual(gate.active, 0)
        self.assertEqual([r['method'] for r in self.fixture.requests], ['initialize'])
        self.settle()

    def test_manual_check_joins_handshake_before_and_after_socket_publication(self):
        self.publish('active')
        started, sent, allow_connect, allow_response = (threading.Event() for _ in range(4))
        original = self.bridge.ipc.request

        def lookup(home):
            started.set()
            if not allow_connect.wait(3):
                raise TimeoutError()
            return self.endpoint

        def request(*args, **kwargs):
            sent.set()
            if not allow_response.wait(3):
                raise TimeoutError()
            return original(*args, **kwargs)

        self.lookup.side_effect = lookup
        with patch.object(self.bridge.ipc, 'request', side_effect=request):
            worker = self.manager.observe_codex_runtime()
            try:
                self.assertTrue(started.wait(1))
                self.assertIs(self.manager.observe_codex_runtime(manual=True), worker)
                allow_connect.set()
                self.assertTrue(sent.wait(1))
                self.assertIsNotNone(self.bridge.ipc.socket)
                self.assertEqual(self.bridge.accounts_control({'action': 'desktopLaunchStatus'}),
                                 {'state': 'connecting'})
                self.assertIs(self.manager.observe_codex_runtime(manual=True), worker)
            finally:
                allow_connect.set()
                allow_response.set()
                self.settle()
        self.assertTrue(self.bridge.desktop_connection_ready())
        self.assertEqual([r['method'] for r in self.fixture.requests], ['initialize'])

    def test_missing_publication_invalidates_hosted_status_even_with_retained_live_chat(self):
        from types import SimpleNamespace
        self.publish('active')
        self.tick()
        self.lookup.return_value = None
        with patch.object(self.bridge, 'live', {'saved': SimpleNamespace(
                origin='desktop', runtime='desktop', connected=True)}):
            self.assertFalse(self.bridge.desktop_connection_ready())
