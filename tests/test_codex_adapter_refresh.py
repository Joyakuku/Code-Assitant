"""Synthetic Windows registration, including real private publication and rollback."""
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from bridge.app import portable_registration as worker
from bridge.app.upgrade_gate import UpgradeGate
from bridge.clients.codex import desktop_portable as port, desktop_recovery as recovery, desktop_runtime as runtime
from bridge.clients.desktop_app import DesktopApp
from bridge.features.accounts.operation_gate import OperationGate
from bridge.platforms.windows import codex_daemon_env, codex_launch


@unittest.skipUnless(os.name == 'nt', 'Windows private launch records')
class AdapterRefreshTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir=Path(__file__).resolve().parents[1]/'.tmp')
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.home = root/'home'
        self.home.mkdir()
        self.image = root/'installation'/port.NATIVE
        self.dependency = self.image.parent/'_internal'/'module'
        self.dependency.parent.mkdir(parents=True)
        self.dependency.write_bytes(b'old')
        self.app, self.cli, helper = (root/name for name in ('app.exe', 'cli.exe', 'dispatcher.exe'))
        for path in (self.app, self.cli, helper, self.image, root/'installation'/'Code-Assitant.exe'):
            path.write_bytes(path.name.encode())
        self.enterContext(patch.dict(os.environ, {'LOCALAPPDATA': str(root), codex_launch.KEY: ''}))
        self.enterContext(patch.object(sys, 'frozen', True, create=True))
        self.enterContext(patch.object(sys, 'executable', str(self.image)))
        self.environment = None

        def install(value):
            self.environment = {'value': str(value), 'kind': 1}

        self.enterContext(patch.object(codex_launch, 'capture_environment', side_effect=lambda: self.environment))
        self.write = self.enterContext(patch.object(codex_launch, 'set_environment', side_effect=install))
        self.enterContext(patch.object(codex_launch, 'application_user_model_id', return_value='fixture!App'))
        for key, value in [('launcher_settings', {'sandboxFamily': 'fixture'}),
                           ('ordinary_launch_helper', helper), ('validate_runtime', None), ('_check_executable', None)]:
            self.enterContext(patch.object(runtime, key, return_value=value))
        self.processes = self.enterContext(patch.object(DesktopApp, 'processes', return_value=[]))
        self.enterContext(patch.object(DesktopApp, 'stop', side_effect=AssertionError('must not stop an App')))
        self.enterContext(patch.object(DesktopApp, 'start', side_effect=AssertionError('must not start an App')))
        self.absent = self.enterContext(patch.object(codex_daemon_env, 'recorded_process_absent', return_value=True))
        self.proof = self.enterContext(patch.object(recovery, '_prove_orphan', return_value='orphan'))
        self.reconcile = self.enterContext(patch.object(recovery, 'reconcile', wraps=recovery.reconcile))
        runtime.register_desktop_launch(self.home, self.app, self.cli)
        self.root = runtime.directory(self.home)
        self.previous = runtime.settings(self.home)
        self.before = self.snapshot()
        self.dispatch = runtime._read(self.root/'ordinary-launch.json')
        self.state = runtime.takeover_state(self.home)
        self.dependency.write_bytes(b'new dependency')
        self.write.reset_mock()
        self.accounts = SimpleNamespace(gate=OperationGate(), lock=threading.RLock(),
                                        assert_editable=Mock(), idle=Mock())
        self.bridge = SimpleNamespace(accounts=self.accounts, codex_home=self.home,
                                      closed=threading.Event(), restart_impact=Mock(return_value={}))
        self.manager = SimpleNamespace(closed=threading.Event(), gateway_running=True, settings_unavailable=False,
                                       native_enabled=Mock(return_value=True), assert_upgrade_idle=Mock(),
                                       watch_codex_launch=Mock())
        self.prepare_original = runtime.prepare_command
        self.prepare = self.enterContext(patch.object(runtime, 'prepare_command', wraps=self.prepare_original))
        self.wait = self.enterContext(patch.object(self.manager.closed, 'wait', return_value=True))
        self.enterContext(patch.object(worker.sys, 'stderr'))

    def snapshot(self):
        return {name: (self.root/name).read_bytes() for name in ('settings.json', 'ordinary-launch.json', 'takeover.json')}

    def restore(self):
        worker._restore(self.bridge, self.manager, self.image, legacy=False)
        self.assertFalse(hasattr(self.bridge, 'portable_registration'))
        self.write.assert_not_called()
        return getattr(self.bridge, 'desktop_adapter_update', None)

    def active(self):
        def role(pid, parent, image):
            return dict(pid=pid, parent=parent, session=1, image=image, created=130000000000000000 + pid)

        record = dict(version=1, home=str(self.home), cli=str(self.cli), ready=True,
                      generation='12345678-1234-4abc-a123-123456789abc',
                      app=role(123, 1, self.previous['application']),
                      adapter=role(1234, 123, os.path.normcase(self.previous['launcher'])),
                      runtime=role(2345, 1234, os.path.normcase(self.previous['cli'])))
        runtime._write(self.root/'active.json', json.dumps(record))
        return record

    def test_only_frozen_windows_service_start_enters_worker_and_legacy_scope_stays_narrow(self):
        with patch.object(worker.threading, 'Thread') as thread:
            with patch.object(sys, 'frozen', False):
                worker.start(self.home, self.bridge, self.manager)
            thread.assert_not_called()
            gate = UpgradeGate(None, {})
            worker.start(self.home, self.bridge, self.manager, upgrade=gate)
            self.assertEqual(thread.call_args.kwargs['args'], (self.bridge, self.manager, self.image))
            self.assertEqual(thread.call_args.kwargs['kwargs'], {'legacy': False, 'upgrade': gate})
            thread.return_value.start.assert_called_once()

    def test_trial_and_active_upgrade_stop_cannot_race_retained_publication(self):
        gate = UpgradeGate(SimpleNamespace(instance_id='fixture'), {}, trial='probe')
        worker._restore(self.bridge, self.manager, self.image, legacy=False, upgrade=gate)
        self.prepare.assert_not_called()
        self.assertEqual(self.snapshot(), self.before)
        gate.trial = ''
        gate.draining = True

        def resume(_):
            self.assertEqual(self.snapshot(), self.before)
            self.reconcile.assert_not_called()
            self.assertEqual(gate.active, 0)
            gate.draining = False
            return False

        write = runtime._write

        def protected(path, *args):
            if path.name == 'settings.json':
                self.assertEqual(gate.active, 1)
                with self.assertRaises(ValueError):
                    gate.control(dict(action='upgrade-stop', instanceId='fixture', expires=time.time()+10))
            write(path, *args)

        self.wait.side_effect = resume
        with patch.object(runtime, '_write', side_effect=protected):
            worker._restore(self.bridge, self.manager, self.image, legacy=False, upgrade=gate)
        self.assertEqual(self.bridge.desktop_adapter_update, 'current')
        self.assertEqual(gate.active, 0)
        self.wait.assert_called_once()
        self.prepare.assert_called_once()

    def test_same_path_refresh_moves_both_commands_once_preserving_the_dispatcher_and_authority(self):
        old = Path(self.previous['launcher'])
        self.assertIsNone(runtime.registration_issue(self.home))
        self.assertEqual(self.snapshot(), self.before)
        self.prepare.assert_not_called()
        self.assertEqual(self.restore(), 'current')
        self.assertTrue(runtime.launch_registered(self.home))
        new = runtime.settings(self.home)
        retained = runtime._peer_adapter(new)
        self.assertEqual(retained.parent.name, port.bundle_digest(self.image.parent))
        self.assertNotEqual(retained, old)
        self.assertEqual((old.parent/'_internal'/'module').read_bytes(), b'old')
        self.assertEqual(new, dict(self.previous, command=[str(retained)], launcher=str(retained)))
        ordinary = runtime._read(self.root/'ordinary-launch.json')
        self.assertEqual(ordinary, dict(self.dispatch, command=[str(retained), *self.dispatch['command'][1:]],
                                        launcher=str(retained)))
        self.assertEqual(runtime.takeover_state(self.home), dict(self.state,
            registration=runtime._registration_digest(new), dispatcherDigest=runtime._registration_digest(ordinary)))
        self.reconcile.assert_called_once_with(self.home, self.previous)
        self.assertEqual(self.restore(), 'current')
        self.prepare.assert_called_once_with(self.home, self.cli, registration=True)
        self.manager.watch_codex_launch.assert_called_once_with()
        self.wait.assert_not_called()

    def test_active_adapter_then_starting_app_then_unknown_task_keep_the_original_commands(self):
        self.active()
        self.absent.return_value = False
        self.processes.return_value = [123]
        self.bridge.restart_impact.return_value = {'pending': True}
        steps = iter(['adapter', 'app', 'task'])

        def release(delay):
            self.assertEqual(self.bridge.desktop_adapter_update, 'pending')
            self.assertEqual(self.snapshot(), self.before)
            self.prepare.assert_called_once()
            self.reconcile.assert_not_called()
            self.assertIsNone(self.accounts.gate.exclusive)
            step = next(steps)
            self.assertEqual(delay, .5 if step == 'adapter' else 2)
            if step == 'adapter':
                self.processes.assert_not_called()
                self.absent.return_value = True
            elif step == 'app':
                self.processes.return_value = []
            else:
                self.bridge.restart_impact.return_value = {}
            return False

        self.wait.side_effect = release
        self.assertEqual(self.restore(), 'current')
        self.assertEqual(self.wait.call_count, 3)
        self.prepare.assert_called_once()

    def test_live_orphan_blocks_once_then_natural_exit_permits_the_prepared_generation(self):
        record = self.active()
        self.absent.side_effect = lambda pid, _: pid != record['runtime']['pid']
        waits = 0

        def release(_):
            nonlocal waits
            waits += 1
            self.assertEqual(self.bridge.desktop_adapter_update, 'pending')
            self.assertEqual(self.snapshot(), self.before)
            self.assertEqual(runtime._read(self.root/'active.json'), record)
            self.prepare.assert_called_once()
            self.reconcile.assert_called_once()
            if waits == 2:
                self.absent.side_effect = None
            return False

        self.wait.side_effect = release
        self.assertEqual(self.restore(), 'current')
        self.assertEqual(waits, 2)
        self.assertEqual(self.reconcile.call_count, 2)
        self.proof.assert_called_once()
        self.assertFalse((self.root/'active.json').exists())
        self.prepare.assert_called_once()

    def test_stop_during_preparation_never_takes_the_writer_lock_or_reconciles(self):
        def stop(*args, **kwargs):
            self.assertIsNone(self.accounts.gate.exclusive)
            with runtime.exclusive_lock(self.home, 'runtime'):
                command = self.prepare_original(*args, **kwargs)
            self.manager.closed.set()
            return command

        self.prepare.side_effect = stop
        self.assertEqual(self.restore(), 'pending')
        self.assertEqual(self.snapshot(), self.before)
        self.reconcile.assert_not_called()

    def test_no_permission_or_moved_gateway_never_advances_a_registered_adapter(self):
        self.bridge.host = 'remote'
        self.assertIsNone(self.restore())
        self.bridge.host = 'local'
        self.manager.native_enabled.return_value = False
        self.assertIsNone(self.restore())
        self.manager.native_enabled.return_value = True
        with patch.object(sys, 'executable', str(self.app)):
            self.assertIsNone(self.restore())
        self.environment = {'value': 'another launcher', 'kind': 1}
        self.assertEqual(self.restore(), 'failed')
        self.assertEqual(self.snapshot(), self.before)
        self.prepare.assert_not_called()

    def test_unknown_tasks_or_busy_approval_never_enter_recovery(self):
        for barrier in (self.accounts.idle, self.accounts.assert_editable, self.manager.assert_upgrade_idle):
            barrier.side_effect = ValueError('pending')
            self.manager.closed.wait.side_effect = lambda _: self.manager.closed.set() or True
            self.assertEqual(self.restore(), 'pending')
            self.manager.closed.clear()
            barrier.side_effect = None
        self.assertEqual(self.snapshot(), self.before)
        self.reconcile.assert_not_called()
        self.assertEqual(self.prepare.call_count, 3)

    def test_unverified_process_or_active_record_does_not_override_a_live_generation(self):
        record = self.active()
        active = self.root/'active.json'
        runtime._write(active, json.dumps(dict(record, generation='undetermined')))
        self.processes.side_effect = [PermissionError(), [], [], []]
        waits = 0

        def release(delay):
            nonlocal waits
            waits += 1
            self.assertEqual(self.bridge.desktop_adapter_update, 'pending')
            self.assertEqual(self.snapshot(), self.before)
            self.assertEqual(delay, 2)
            self.prepare.assert_called_once()
            self.reconcile.assert_not_called()
            if waits == 1:
                self.processes.assert_not_called()
                runtime._write(active, json.dumps(record))
            return False

        self.wait.side_effect = release
        self.assertEqual(self.restore(), 'current')
        self.assertEqual(waits, 2)
        self.reconcile.assert_called_once()

    def test_foreground_gate_has_priority_without_rebuilding_or_reconciling(self):
        acquire = self.accounts.gate.acquire
        attempts = []

        def compete(*, timeout):
            attempts.append(timeout)
            return False if len(attempts) == 1 else acquire(timeout)

        def wait(_):
            self.assertEqual(self.snapshot(), self.before)
            self.reconcile.assert_not_called()
            self.prepare.assert_called_once()
            return False

        self.wait.side_effect = wait
        with patch.object(self.accounts.gate, 'acquire', side_effect=compete):
            self.assertEqual(self.restore(), 'current')
        self.assertEqual(attempts, [0, 0])
        self.assertIsNone(self.accounts.gate.exclusive)
        self.prepare.assert_called_once()

    def test_restart_in_the_preparation_gap_prevents_recovery_and_publication(self):
        self.processes.side_effect = [[], [321]]
        self.wait.side_effect = lambda _: self.manager.closed.set() or True
        self.assertEqual(self.restore(), 'pending')
        self.reconcile.assert_not_called()
        self.assertEqual(self.snapshot(), self.before)

    def test_store_app_appearing_after_reconcile_keeps_the_old_launcher(self):
        self.processes.side_effect = [[], [], [321]]
        self.wait.side_effect = lambda _: self.manager.closed.set() or True
        self.assertEqual(self.restore(), 'pending')
        self.assertEqual(self.snapshot(), self.before)
        self.reconcile.assert_called_once()
        self.manager.watch_codex_launch.assert_not_called()

    def test_same_content_replacement_during_final_inventory_is_not_overwritten(self):
        def inventory():
            if self.reconcile.called:
                runtime._write(self.root/'takeover.json', self.before['takeover.json'].decode())
            return []

        self.processes.side_effect = inventory
        with patch.object(runtime, '_publish_launch') as publish:
            self.assertEqual(self.restore(), 'failed')
            publish.assert_not_called()
        self.assertEqual(self.snapshot(), self.before)

    def test_same_content_replacement_after_planning_is_an_external_edit(self):
        def change(*args, **kwargs):
            command = self.prepare_original(*args, **kwargs)
            runtime._write(self.root/'ordinary-launch.json', self.before['ordinary-launch.json'].decode())
            return command

        self.prepare.side_effect = change
        self.assertEqual(self.restore(), 'failed')
        self.reconcile.assert_not_called()
        self.assertEqual(self.snapshot(), self.before)

    def test_source_generation_changed_while_preparing_is_not_authorized(self):
        self.reconcile.side_effect = lambda *_: self.dependency.write_bytes(b'later update')
        self.assertEqual(self.restore(), 'failed')
        self.assertEqual(self.snapshot(), self.before)
        self.assertTrue(runtime.launch_registered(self.home))

    def test_late_source_change_after_last_write_rolls_back_all_three_records(self):
        write = runtime._write

        def supersede(path, *args):
            write(path, *args)
            if path.name == 'takeover.json':
                self.dependency.write_bytes(b'changed during publication')

        with patch.object(runtime, '_write', side_effect=supersede):
            self.assertEqual(self.restore(), 'failed')
        self.assertTrue(runtime.launch_registered(self.home))
        self.assertEqual(self.snapshot(), self.before)
        self.manager.watch_codex_launch.assert_not_called()

    def test_last_record_failure_rolls_back_both_publications(self):
        write = runtime._write

        def fail(path, *args):
            if path.name == 'takeover.json':
                raise OSError('failed publication')
            return write(path, *args)

        with patch.object(runtime, '_write', side_effect=fail):
            self.assertEqual(self.restore(), 'failed')
        self.assertTrue(runtime.launch_registered(self.home))
        self.assertEqual(self.snapshot(), self.before)
