"""One-shot Windows installer authorization. All applications and identities are synthetic."""
import json
import os
from pathlib import Path
import shutil
import sys
import unittest
from unittest.mock import patch

from bridge.app import portable_registration as worker
from bridge.app.service import Bridge
from bridge.app.upgrade_gate import UpgradeGate
from bridge.clients.codex import desktop_portable as portable, desktop_runtime as runtime
import test_codex_adapter_refresh as fixtures


@unittest.skipUnless(os.name == 'nt', 'Windows protected launch records')
class PendingRelocationTests(unittest.TestCase):
    def setUp(self):
        self.app = fixtures.AdapterRefreshTests()
        self.addCleanup(self.app.doCleanups)
        self.app.setUp()
        self.source = self.app.image.parents[2]
        self.target = self.source.parent/'New Application'
        shutil.copytree(self.source, self.target)
        self.image = self.target/portable.NATIVE
        self.digest = portable.bundle_digest(self.image.parent)
        self.marker = self.app.root/portable._RELOCATION
        self.gate = UpgradeGate(None, {})

    def approve(self):
        # The operator can prepare from the unfrozen installer, even when the
        # gateway is stopped and the App owns the only runtime writer.
        with patch.object(sys, 'frozen', False):
            return portable.prepare_relocation(self.app.home, self.app.image, self.target, expected_digest=self.digest)

    def start(self, *, image=None, role='serve-auto', frozen=True, registered_data=True, gate=True):
        executable = str(image or self.image)
        data = portable.data_directory() if registered_data else self.target
        with patch.object(sys, 'executable', executable), patch.object(sys, 'frozen', frozen), \
                patch.object(sys, 'argv', [executable, role, '--data-dir', str(data)]):
            worker._restore(self.app.bridge, self.app.manager, Path(executable),
                            legacy=False, upgrade=self.gate if gate else None)
        self.assertIsNone(getattr(self.app.bridge, 'portable_registration', None))
        self.app.write.assert_not_called()
        return getattr(self.app.bridge, 'desktop_adapter_update', None)

    def check_target(self):
        value = runtime.settings(self.app.home)
        self.assertEqual(value, dict(self.app.previous, gatewayExecutable=str(self.image),
                                     portableLauncher=str(self.target), launcher=value['command'][0],
                                     command=value['command']))
        self.assertEqual(value['command'], [value['launcher']])
        self.assertEqual(runtime._peer_adapter(value).parent.name, self.digest)
        self.assertTrue(runtime.launch_registered(self.app.home))
        runtime.require_gateway_image(value, {'image': str(self.image)})
        new = runtime._read(self.app.root/'ordinary-launch.json')
        self.assertEqual(new, dict(self.app.dispatch, **{**value, 'command': value['command'] +
                                                        self.app.dispatch['command'][1:]}))
        self.assertEqual(runtime.takeover_state(self.app.home), dict(
            self.app.state, registration=runtime._registration_digest(value),
            dispatcherDigest=runtime._registration_digest(new)))
        self.assertFalse(self.marker.exists())

    def test_prepare_only_pins_the_authorized_generation_and_never_takes_the_runtime_lock(self):
        record = self.app.active()
        with runtime.exclusive_lock(self.app.home, 'runtime'):
            receipt = self.approve()
        self.assertEqual(self.app.snapshot(), self.app.before)
        self.assertEqual(runtime._read(self.app.root/'active.json'), record)
        self.assertEqual(len(receipt), 64)
        token = runtime._read(self.marker)
        self.assertEqual(set(token), {'version', 'issued', 'files', 'identity', 'target', 'native', 'tray'})
        self.assertEqual(set(token['files']), set(self.app.before))
        self.assertEqual(token['native'], self.digest)
        self.assertNotIn(json.dumps(str(self.app.home))[1:-1], json.dumps(token))
        self.app.prepare.assert_not_called()
        self.app.processes.assert_not_called()
        self.app.reconcile.assert_not_called()
        with self.assertRaises(ValueError):
            self.approve()
        self.assertFalse(portable.cancel_relocation(self.app.home, '0'*64))
        self.assertTrue(portable.cancel_relocation(self.app.home, receipt))
        self.assertFalse(portable.cancel_relocation(self.app.home, receipt))
        self.assertIsNone(self.start())
        self.assertEqual(self.app.snapshot(), self.app.before)

    def test_active_generation_survives_source_removal_and_unbounded_wait_after_first_binding(self):
        active = self.app.active()
        self.approve()
        self.app.image.unlink()
        (self.source/'Code-Assitant.exe').unlink()
        self.app.absent.return_value = False
        created = runtime._read(self.marker)['issued']

        def exit_app(delay):
            self.assertEqual(delay, .5)
            self.assertEqual(self.app.bridge.portable_registration, self.app.previous)
            self.assertEqual(self.app.bridge.desktop_adapter_update, 'pending')
            self.app.bridge.host = 'local'
            self.app.bridge.desktop_sessions = self.app.manager
            with patch.object(runtime, 'process_identity', return_value=active['runtime']):
                status = Bridge.accounts_control(self.app.bridge, {'action': 'desktopLaunchStatus'})
            self.assertEqual(status, {'state': 'migrationPending', 'registered': False})
            self.assertEqual(self.app.snapshot(), self.app.before)
            self.assertEqual(runtime._read(self.app.root/'active.json'), active)
            self.assertTrue(self.marker.exists())
            self.assertEqual(self.gate.active, 0)
            self.app.reconcile.assert_not_called()
            self.app.absent.return_value = True
            clock.return_value = created + 10*portable._CLAIM_WINDOW
            return False

        self.app.wait.side_effect = exit_app
        with patch.object(portable.time, 'time', return_value=created+1) as clock:
            self.assertEqual(self.start(), 'current')
        self.app.reconcile.assert_called_once_with(self.app.home, self.app.previous)
        self.assertFalse((self.app.root/'active.json').exists())
        self.check_target()
        self.assertEqual(self.start(), 'current')
        self.app.prepare.assert_called_once()
        self.app.manager.watch_codex_launch.assert_called_once()

    def test_identical_bundle_still_requires_approval_and_changes_only_the_installation(self):
        (self.image.parent/'_internal'/'module').write_bytes(b'old')
        self.digest = portable.bundle_digest(self.image.parent)
        self.assertEqual(Path(self.app.previous['launcher']).parent.name, self.digest)
        self.assertIsNone(self.start())
        self.assertEqual(self.app.snapshot(), self.app.before)
        self.approve()
        self.assertEqual(self.start(), 'current')
        self.check_target()
        self.assertEqual(runtime.settings(self.app.home)['command'], self.app.previous['command'])

    def test_wrong_destination_role_data_root_or_unfrozen_program_cannot_consume(self):
        self.approve()
        other = self.source.parent/'Other'
        shutil.copytree(self.target, other)
        for options in ({'role': 'serve'}, {'frozen': False}, {'registered_data': False},
                        {'gate': False}, {'image': other/portable.NATIVE}):
            with self.subTest(options=options):
                self.assertIsNone(self.start(**options))
        self.gate.trial = 'verification'
        self.assertIsNone(self.start())
        self.assertTrue(self.marker.exists())
        self.app.prepare.assert_not_called()
        self.assertEqual(self.app.snapshot(), self.app.before)

    def test_expired_or_future_intent_never_binds_a_new_worker(self):
        self.approve()
        created = runtime._read(self.marker)['issued']
        for now in (created-2, created+portable._CLAIM_WINDOW):
            with patch.object(portable.time, 'time', return_value=now):
                self.assertEqual(self.start(), 'failed')
        self.app.prepare.assert_not_called()
        self.assertEqual(self.app.snapshot(), self.app.before)

    def test_unapproved_source_wrong_digest_or_linked_native_is_rejected(self):
        for source, digest in [(self.image, self.digest), (self.app.image, '0'*64)]:
            with self.assertRaises(ValueError):
                portable.prepare_relocation(self.app.home, source, self.target, expected_digest=digest)
        os.link(self.image, self.source.parent/'linked.exe')
        with self.assertRaises(ValueError):
            self.approve()
        self.assertFalse(self.marker.exists())

    def test_replaced_registration_same_bytes_invalidates_a_stale_intent(self):
        self.approve()
        runtime._write(self.app.root/'takeover.json', self.app.before['takeover.json'].decode())
        self.assertEqual(self.start(), 'failed')
        self.assertEqual(self.app.snapshot(), self.app.before)
        self.app.prepare.assert_not_called()

    def test_changed_tray_or_native_is_not_an_approved_deployment(self):
        self.approve()
        for path in (self.target/'Code-Assitant.exe', self.image.parent/'_internal'/'module'):
            previous = path.read_bytes()
            path.write_bytes(b'foreign version')
            self.assertEqual(self.start(), 'failed')
            self.app.prepare.assert_not_called()
            self.assertEqual(self.app.snapshot(), self.app.before)
            path.write_bytes(previous)

    def test_cancellation_while_waiting_never_reconciles_or_publishes(self):
        receipt = self.approve()
        self.app.processes.return_value = [1234]

        def cancel(_):
            self.assertTrue(portable.cancel_relocation(self.app.home, receipt))
            self.app.processes.return_value = []
            return False

        self.app.wait.side_effect = cancel
        self.assertEqual(self.start(), 'failed')
        self.app.reconcile.assert_not_called()
        self.assertEqual(self.app.snapshot(), self.app.before)

    def test_failure_during_publication_rolls_back_and_never_replays(self):
        self.approve()
        write = runtime._write

        def interrupt(path, *args):
            if path.name == 'takeover.json':
                raise OSError('fixture')
            write(path, *args)

        with patch.object(runtime, '_write', side_effect=interrupt):
            self.assertEqual(self.start(), 'failed')
        self.assertEqual(self.app.snapshot(), self.app.before)
        self.assertFalse(self.marker.exists())
        self.assertEqual(self.gate.active, 0)
        self.start()
        self.app.prepare.assert_called_once()
        self.app.reconcile.assert_called_once()
        self.assertEqual(self.app.snapshot(), self.app.before)

    def test_busy_writer_or_stopped_gateway_never_spends_approval(self):
        self.approve()
        before = self.marker.read_bytes()
        self.app.wait.side_effect = lambda _: self.app.manager.closed.set() or True
        with runtime.exclusive_lock(self.app.home, 'runtime'):
            self.assertEqual(self.start(), 'pending')
        self.app.reconcile.assert_not_called()
        self.assertEqual(self.marker.read_bytes(), before)
        self.assertEqual(self.app.snapshot(), self.app.before)
        self.assertEqual(self.gate.active, 0)
        self.app.manager.closed.clear()
        self.assertEqual(self.start(), 'current')
        self.check_target()

    def test_explicit_authority_is_rechecked_when_the_old_app_exits(self):
        self.approve()
        self.app.processes.return_value = [123]

        def exit_after_change(_):
            (self.target/'Code-Assitant.exe').write_bytes(b'a different tray')
            self.app.processes.return_value = []
            return False

        self.app.wait.side_effect = exit_after_change
        self.assertEqual(self.start(), 'failed')
        self.assertEqual(self.app.snapshot(), self.app.before)
        self.app.reconcile.assert_not_called()

    def test_changed_tray_after_the_last_write_rolls_back_all_records_and_spends_the_intent(self):
        self.approve()
        write = runtime._write

        def change(path, *args):
            write(path, *args)
            if path.name == 'takeover.json':
                (self.target/'Code-Assitant.exe').write_bytes(b'a different tray')

        with patch.object(runtime, '_write', side_effect=change):
            self.assertEqual(self.start(), 'failed')
        self.assertEqual(self.app.snapshot(), self.app.before)
        self.assertFalse(self.marker.exists())
        self.app.manager.watch_codex_launch.assert_not_called()
