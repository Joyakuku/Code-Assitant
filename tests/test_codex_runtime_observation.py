"""Passive native observation, with a private IPC fixture and no real launcher."""
import os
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
