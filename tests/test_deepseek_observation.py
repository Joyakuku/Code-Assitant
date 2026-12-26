"""Isolated DSH observation. No plugin installation, desktop or session startup."""
from concurrent.futures import Future, ThreadPoolExecutor
from pathlib import Path
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from bridge.api.update_sources import source_for
from bridge.clients.errors import BridgeUnavailable, DesktopInternalError, TaskStateUnavailable, TemporaryReadFailure
from bridge.clients.manager import DesktopSessions
from bridge.features.network.updates import Source


class DeepSeekObservationTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=Path(__file__).resolve().parents[1] / '.tmp')
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.manager = DesktopSessions(root / 'gateway', gateway_running=True)
        self.addCleanup(self.manager.close)
        self.manager.config['enabled'] = {'deepseek': True}
        self.status = {'connected': True, 'webProtocol': 1}
        self.revision = {'lease': 'a', 'generation': 'one', 'revision': 1, 'version': 'ready'}
        self.adapter = Mock(manual=True, binding={'profile': 'web'}, directory=root)
        self.adapter.call.side_effect = self.respond
        self.manager.adapters['deepseek'] = self.adapter

    def respond(self, action, *args):
        if action == 'status':
            return self.status
        if action == 'web-watch':
            self.assertEqual(args, ('fixture',))
            return dict(self.revision)
        self.fail('Unexpected adapter action ' + action)

    def test_quiet_web_watch_slows_down_then_observes_changes_promptly(self):
        probe, wait, interval = self.manager.sync_watch_source('deepseek', 'fixture')
        with patch.object(self.manager.deepseek_changes, 'wait_for', return_value=False) as sleep:
            for _ in range(26):
                wait(probe(), interval)
            durations = [call.kwargs['timeout'] for call in sleep.call_args_list]
            self.assertEqual(durations, [.4] * 8 + [.8] * 12 + [1.2] * 6)
            wait(probe(), .06)
            self.assertEqual(sleep.call_args.kwargs['timeout'], .06)
            self.revision.update(version='approval')
            wait(probe(), interval)
            self.assertEqual(sleep.call_args.kwargs['timeout'], .4)
            self.revision.update(generation='two', lease='b')
            self.assertEqual(probe(), self.revision)
        self.assertEqual(self.adapter.call.call_args_list[0].args, ('status',))
        self.assertTrue(all(c.args == ('web-watch', 'fixture') for c in self.adapter.call.call_args_list[1:]))

    def test_local_activity_wakes_idle_reader_without_waiting_for_write_completion(self):
        probe, wait, interval = self.manager.sync_watch_source('deepseek', 'fixture')
        for _ in range(25):
            old = probe()
        with ThreadPoolExecutor(max_workers=1) as pool:
            waiter = pool.submit(wait, old, interval)
            with self.manager._changing('deepseek', rebind=False):
                waiter.result(timeout=.5)
                probe()
            # Completion can also race ahead of the reader entering wait.
            with patch.object(self.manager.deepseek_changes, 'wait', side_effect=AssertionError('lost wakeup')):
                wait(old, interval)

    def test_rebind_and_disable_reject_old_source_even_after_call_started(self):
        probe = self.manager.sync_watch_source('deepseek', 'fixture')[0]
        with self.manager._changing('deepseek'):
            pass
        with self.assertRaises(BridgeUnavailable):
            probe()
        self.adapter.call.assert_called_once_with('status')
        probe = self.manager.sync_watch_source('deepseek', 'fixture')[0]

        def revoked(*args):
            self.manager.config['enabled']['deepseek'] = False
            return self.revision

        self.adapter.call.side_effect = revoked
        with self.assertRaises(ValueError):
            probe()
        self.adapter.call.reset_mock()
        with self.assertRaises(ValueError):
            probe()
        self.adapter.call.assert_not_called()

    def file_source(self):
        self.adapter.manual = False
        spec = dict(kind='session', provider='deepseek', entry='', host='local', id='fixture')
        return source_for(SimpleNamespace(desktop_sessions=self.manager), spec, 'observer')

    def test_file_watcher_reselects_after_same_adapter_rebind(self):
        old = self.adapter.directory / 'old.jsonl'
        new = self.adapter.directory / 'new.jsonl'
        old.write_bytes(b'a')
        new.write_bytes(b'b')
        self.adapter.record_path.return_value = old
        probe = self.file_source()[0]
        with patch.object(self.manager, 'require_enabled', wraps=self.manager.require_enabled) as enabled:
            stamp = probe()
            self.assertEqual(enabled.call_count, 2)
        with self.manager._changing('deepseek', rebind=False):
            self.assertEqual(probe(), stamp)
        with self.manager._changing('deepseek'):
            self.adapter.record_path.return_value = new
            with self.assertRaises(BridgeUnavailable):
                self.file_source()
        with patch('bridge.clients.manager.history_sync.watch_file') as stat:
            with self.assertRaises(BridgeUnavailable):
                probe()
            stat.assert_not_called()
        rebound = self.file_source()[0]
        fresh = rebound()
        old.write_bytes(b'old file grew')
        self.assertEqual(rebound(), fresh)
        new.write_bytes(b'new file grew')
        self.assertNotEqual(rebound(), fresh)
        self.adapter.call.assert_not_called()

    def test_file_watcher_rechecks_after_location_and_stat(self):
        path = self.adapter.directory / 'history.jsonl'
        path.touch()

        def changed(_):
            with self.manager._changing('deepseek'):
                pass
            return path

        self.adapter.record_path.side_effect = changed
        with self.assertRaises(BridgeUnavailable):
            self.file_source()
        self.adapter.record_path.side_effect = None
        self.adapter.record_path.return_value = path
        probe = self.file_source()[0]
        with patch('bridge.clients.manager.history_sync.watch_file', side_effect=changed):
            with self.assertRaises(BridgeUnavailable):
                probe()
        probe = self.file_source()[0]

        def disable(_):
            self.manager.config['enabled']['deepseek'] = False
            return (1,)

        with patch('bridge.clients.manager.history_sync.watch_file', side_effect=disable):
            with self.assertRaises(ValueError):
                probe()
        with self.assertRaises(ValueError):
            probe()

    def test_file_disappearance_rebuilds_source_even_if_wal_remains(self):
        path = self.adapter.directory / 'history.sqlite'
        path.touch()
        wal = path.with_name(path.name + '-wal')
        self.adapter.record_path.return_value = path
        probe = self.file_source()[0]
        stamp = probe()
        wal.write_bytes(b'event')
        self.assertNotEqual(probe(), stamp)
        path.unlink()
        with self.assertRaises(TemporaryReadFailure):
            probe()
        # The broker retries the source factory. Never poll a missing file
        # with a full history projection on every fast marker tick.
        fallback, wait, interval = self.file_source()
        self.assertIsNone(wait)
        self.assertGreaterEqual(interval, 3)
        with patch.object(self.manager, 'history_sync', return_value={'version': 'tail'}) as read:
            self.assertEqual(fallback(), 'tail')
            read.assert_called_once_with('deepseek', 'fixture', 'watch', {})
        path.touch()
        self.assertIsNotNone(self.file_source()[0]())

    def test_broker_rebuilds_missing_file_and_only_observes_replacement(self):
        old = self.adapter.directory / 'old.jsonl'
        new = self.adapter.directory / 'new.jsonl'
        old.touch()
        new.touch()
        self.adapter.record_path.return_value = old
        waits, states = [], []
        released = Mock()
        source = Source(self.file_source, released)
        listener = Mock()
        listener.set.side_effect = lambda: states.append(source.state)
        source.listeners.add(listener)

        def advance(delay):
            waits.append(delay)
            if len(waits) == 1:
                old.unlink()
                self.adapter.record_path.return_value = new
            elif len(waits) == 3:
                old.write_bytes(b'stale')
            elif len(waits) == 4:
                new.write_bytes(b'current')
            elif len(waits) >= 5:
                source.stop.set()

        source.stop.wait = advance
        with patch('bridge.clients.manager.time') as clock:
            clock.sleep.side_effect = advance
            source.run(released)
        self.assertEqual(waits, [.2, 1, .2, .2, .2])
        self.assertEqual(states, [(1, False), (2, True), (3, False), (4, False)])
        self.assertEqual(self.adapter.record_path.call_count, 2)
        self.adapter.call.assert_not_called()
        released.assert_called_once_with()

    def test_cached_status_preserves_transport_internal_and_contract_classifications(self):
        errors = [TemporaryReadFailure('offline'), DesktopInternalError('internal'), BridgeUnavailable('contract')]
        self.adapter.call.side_effect = [*errors, self.status]
        with patch('bridge.clients.manager.time') as clock:
            clock.monotonic.return_value = 0
            for attempt, error in enumerate(errors, 1):
                for _ in range(2):
                    with self.assertRaises(BridgeUnavailable) as failure:
                        self.manager._client_status('deepseek')
                    self.assertIs(type(failure.exception), type(error))
                self.assertEqual(self.adapter.call.call_count, attempt)
                clock.monotonic.return_value += .5 * 2 ** (attempt - 1)
            self.assertEqual(self.manager._client_status('deepseek'), self.status)

    def test_overlapping_status_reads_share_one_probe_but_never_cache_readiness(self):
        entered, joined, release = (threading.Event() for _ in range(3))

        class ProbeFuture(Future):
            def result(self, *args, **kwargs):
                if not self.done():
                    joined.set()
                return super().result(*args, **kwargs)

        def respond(action):
            self.assertEqual(action, 'status')
            entered.set()
            self.assertTrue(release.wait(3))
            return self.status

        self.adapter.call.side_effect = respond
        with patch('bridge.clients.manager.Future', ProbeFuture), ThreadPoolExecutor(max_workers=2) as pool:
            try:
                first = pool.submit(self.manager._client_status, 'deepseek')
                self.assertTrue(entered.wait(2))
                second = pool.submit(self.manager._client_status, 'deepseek')
                self.assertTrue(joined.wait(2))
            finally:
                release.set()
        self.assertEqual(first.result(), self.status)
        self.assertIsNot(first.result(), second.result())
        self.adapter.call.assert_called_once_with('status')
        self.status.update(connected=False)
        self.assertFalse(self.manager._client_status('deepseek')['connected'])
        self.assertEqual(self.adapter.call.call_count, 2)

    def test_stop_preflight_requires_fresh_status_while_an_observer_is_running(self):
        entered, release = threading.Event(), threading.Event()

        def respond(action):
            self.assertEqual(action, 'status')
            if not entered.is_set():
                entered.set()
                self.assertTrue(release.wait(3))
                return self.status
            return {'connected': False}

        self.adapter.call.side_effect = respond
        with ThreadPoolExecutor(max_workers=1) as pool:
            observer = pool.submit(self.manager._client_status, 'deepseek')
            try:
                self.assertTrue(entered.wait(2))
                with self.assertRaises(TaskStateUnavailable):
                    self.manager._assert_idle('deepseek', {'mainPids': [42], 'runtimePids': [43]})
            finally:
                release.set()
        self.assertEqual(observer.result(), self.status)
        self.assertEqual(self.adapter.call.call_count, 2)

    def test_failures_back_off_but_generation_change_and_explicit_probe_do_not_wait(self):
        self.adapter.call.side_effect = BridgeUnavailable('offline')
        with patch('bridge.clients.manager.time') as clock:
            clock.monotonic.return_value = 0
            for attempt, delay in enumerate((.5, 1, 2, 4, 4), 1):
                for _ in range(3):
                    with self.assertRaises(BridgeUnavailable):
                        self.manager._client_status('deepseek')
                self.assertEqual(self.adapter.call.call_count, attempt)
                clock.monotonic.return_value += delay
            with self.assertRaises(BridgeUnavailable):
                self.manager._client_status('deepseek')
            self.adapter.call.side_effect = self.respond
            (self.adapter.directory / 'endpoint.json').write_text('{}')
            self.assertEqual(self.manager._client_status('deepseek'), self.status)
            self.adapter.call.side_effect = BridgeUnavailable('offline')
            with self.assertRaises(BridgeUnavailable):
                self.manager._client_status('deepseek')
            self.adapter.call.side_effect = self.respond
            self.assertEqual(self.manager._client_status('deepseek', probe=True), self.status)
            self.assertEqual(self.manager._client_status('deepseek'), self.status)
