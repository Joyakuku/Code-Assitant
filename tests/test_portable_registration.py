"""Use protected Windows launch records and a synthetic signed application update."""
import json
import os
from pathlib import Path
import shutil
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import patch, Mock

from bridge.app import portable_registration as worker
from bridge.app.lifecycle import private_json
from bridge.clients.codex import desktop_portable as port, desktop_runtime as runtime
from bridge.features.releases import cache
from bridge.platforms.windows import codex_launch, local_service
from test_release_manifest import Signed, record


@unittest.skipUnless(os.name == 'nt', 'Windows protected registration')
class PortableRegistration(Signed):
    def setUp(self):
        super().setUp()
        temp = tempfile.TemporaryDirectory(dir=Path.cwd()/'.tmp')
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.enterContext(patch.dict(os.environ, {'LOCALAPPDATA': str(root), codex_launch.KEY: ''}))
        self.data = port.data_directory()
        self.data.parent.mkdir(parents=True)
        local_service.directory(self.data, create=True)
        self.home = root/'home'
        self.home.mkdir()
        self.origin = root/'original'
        self.old = self.origin/port.NATIVE
        (self.old.parent/'_internal').mkdir(parents=True)
        (self.old.parent/'_internal/dep').write_bytes(b'old')
        self.app, cli, helper = [root/path for path in ('app.exe', 'cli.exe', 'helper.exe')]
        for path in (self.app, cli, helper, self.old, self.origin/'Code-Assitant.exe'):
            path.write_bytes(path.name.encode())
        self.environment = {}
        def store(value, **kwargs):
            self.environment['value'] = {'value': str(value), 'kind': 1}
        self.enterContext(patch.object(codex_launch, 'capture_environment',
                                       side_effect=lambda: self.environment.get('value')))
        self.write = self.enterContext(patch.object(codex_launch, 'set_environment', side_effect=store))
        self.enterContext(patch.object(codex_launch, 'application_user_model_id', return_value='test!App'))
        for name, value in (('launcher_settings', {}), ('ordinary_launch_helper', helper),
                            ('validate_runtime', None), ('_check_executable', None)):
            self.enterContext(patch.object(runtime, name, return_value=value))
        self.enterContext(patch.object(runtime.sys, 'frozen', True, create=True))
        self.enterContext(patch.object(runtime.sys, 'executable', str(self.old)))
        with patch.object(port, 'installation', return_value=None):  # 0.12.2
            runtime.register_desktop_launch(self.home, self.app, cli)
        self.previous = runtime.settings(self.home)
        self.write.reset_mock()
        self.processes = self.enterContext(patch('bridge.clients.desktop_app.DesktopApp.processes', return_value=[]))
        self.target = self.update('aaaaaaaaaaaa', legacy=True)
        runtime.sys.executable = str(self.target)
        self.bridge = SimpleNamespace(codex_home=self.home, closed=threading.Event(),
            accounts=SimpleNamespace(gate=threading.Lock(), lock=threading.Lock(), assert_editable=Mock()),
            restart_impact=Mock(return_value={}))
        self.manager = SimpleNamespace(gateway_running=True, closed=threading.Event(), settings_unavailable=False,
                                       native_enabled=lambda _: True, watch_codex_launch=Mock())

    def update(self, identifier, legacy=False):
        target = self.data/('windows-v0.1.0-' + identifier)
        shutil.copytree(self.origin, target)
        native = target/port.NATIVE
        (native.parent/'_internal/dep').write_bytes(identifier.encode())
        doc = record()
        doc['notes'] = 'Windows-native-SHA256: ' + port.bundle_digest(native.parent)
        raw = json.dumps(doc).encode()
        signature = self.key.sign(raw)
        if legacy:
            cache.Cache(self.data).accept(raw, signature, '')
        else:
            (target/'portable-release.bin').write_bytes(signature + raw)
        private_json(self.data/'portable-current.json', dict(folder=target.name, launcher=str(self.origin)))
        return native

    def test_active_then_idle_and_subsequent_live_update(self):
        self.assertEqual(port.installation(self.old), self.origin)
        self.assertEqual(port.installation(self.target), self.origin)
        self.processes.return_value = [123]
        def exit_app(seconds):
            self.assertEqual(runtime.settings(self.home), self.previous)
            self.assertEqual(self.bridge.portable_registration, self.previous)
            self.assertEqual(seconds, 2)
            self.processes.return_value = []
            return False
        with patch.object(self.manager.closed, 'wait', side_effect=exit_app) as wait:
            worker._restore(self.bridge, self.manager, self.target)
            wait.assert_called_once()
        self.manager.watch_codex_launch.assert_called_once()
        self.write.assert_not_called()
        self.assertTrue(runtime.launch_registered(self.home))
        new = runtime.settings(self.home)
        self.assertNotEqual(new['command'], self.previous['command'])
        self.assertEqual(new['portableLauncher'], str(self.origin))
        next_image = self.update('bbbbbbbbbbbb')
        runtime.sys.executable = str(next_image)
        self.assertIsNone(runtime.registration_issue(self.home))
        runtime.require_gateway_image(new, {'image': str(next_image)})
        self.assertEqual(runtime.settings(self.home), new)
        (next_image.parent/'_internal/dep').write_bytes(b'other')
        with self.assertRaises(ValueError):
            runtime.require_gateway_image(new, {'image': str(next_image)})

    def test_wrong_launcher_and_forged_proof(self):
        image = self.update('cccccccccccc')
        self.assertFalse(port.successor({'portableLauncher': str(self.home)}, image))
        proof = image.parents[2]/'portable-release.bin'
        proof.write_bytes(b'x'*64 + proof.read_bytes()[64:])
        self.assertFalse(port.successor({'portableLauncher': str(self.origin)}, image))
        self.assertIsNone(port.legacy_origin(self.previous, self.target))

    def signed_successor(self):
        # Model an original installation which recorded its tray authority at registration.
        runtime.sys.executable = str(self.old)
        registered = dict(self.previous, portableLauncher=str(self.origin))
        with runtime.exclusive_lock(self.home, 'runtime'), runtime.exclusive_lock(self.home, 'ordinary-launch'):
            port._publish(self.home, self.previous, registered, *port._registration(self.home, self.previous),
                          lambda: True)
        self.assertTrue(runtime.launch_registered(self.home))
        self.bridge.accounts.idle = Mock()
        self.manager.assert_upgrade_idle = Mock()
        image = self.update('dddddddddddd')
        runtime.sys.executable = str(image)
        return registered, image

    def test_signed_successor_waits_for_pointer_and_natural_exit_then_retains_original_authority(self):
        previous, image = self.signed_successor()
        pointer = self.data/'portable-current.json'
        pointer.unlink()
        self.processes.return_value = [123]
        waits = []

        def release(seconds):
            waits.append(seconds)
            self.assertEqual(runtime.settings(self.home), previous)
            self.assertFalse(hasattr(self.bridge, 'portable_registration'))
            if len(waits) == 1:
                prepare.assert_not_called()
                self.processes.assert_not_called()
                private_json(pointer, dict(folder=image.parents[2].name, launcher=str(self.origin)))
            else:
                prepare.assert_called_once()
                self.assertEqual(self.bridge.desktop_adapter_update, 'pending')
                runtime.require_gateway_image(previous, {'image': str(image)})
                self.processes.return_value = []
            return False

        with patch.object(runtime, 'prepare_command', wraps=runtime.prepare_command) as prepare, \
                patch.object(self.manager.closed, 'wait', side_effect=release):
            worker._restore(self.bridge, self.manager, image)
            worker._restore(self.bridge, self.manager, image)
            prepare.assert_called_once()
        self.assertEqual(waits, [.5, 2])
        self.assertEqual(self.bridge.desktop_adapter_update, 'current')
        current = runtime.settings(self.home)
        self.assertNotEqual(previous['command'], current['command'])
        self.assertEqual(current, dict(previous, command=current['command'], launcher=current['command'][0]))
        self.assertEqual(Path(current['launcher']).parent.name, port.bundle_digest(image.parent))
        runtime.require_gateway_image(current, {'image': str(self.old)})
        runtime.require_gateway_image(current, {'image': str(image)})
        self.assertTrue(runtime.launch_registered(self.home))
        self.assertTrue(Path(previous['launcher']).is_file())
        self.manager.watch_codex_launch.assert_called_once()
        self.write.assert_not_called()

    def test_signed_successor_pointer_rollback_during_publication_restores_original_records(self):
        previous, image = self.signed_successor()
        root = runtime.directory(self.home)
        before = {name: (root/name).read_bytes() for name in
                  ('settings.json', 'ordinary-launch.json', 'takeover.json')}
        write = runtime._write

        def rollback(path, *args):
            write(path, *args)
            if path.name == 'takeover.json':
                private_json(self.data/'portable-current.json',
                             dict(folder=self.target.parents[2].name, launcher=str(self.origin)))

        with patch.object(runtime, '_write', side_effect=rollback), patch.object(worker.sys, 'stderr'):
            worker._restore(self.bridge, self.manager, image)
        self.assertEqual(self.bridge.desktop_adapter_update, 'failed')
        self.assertEqual(before, {name: (root/name).read_bytes() for name in before})
        runtime.require_gateway_image(previous, {'image': str(self.old)})
        self.manager.watch_codex_launch.assert_not_called()
        self.write.assert_not_called()

    def test_unpinned_successor_cannot_prepare_or_replace_a_registered_bundle(self):
        previous, image = self.signed_successor()
        (image.parent/'_internal/dep').write_bytes(b'unrecorded update')
        with patch.object(runtime, 'prepare_command') as prepare, patch.object(worker.sys, 'stderr'):
            worker._restore(self.bridge, self.manager, image)
        self.assertEqual(self.bridge.desktop_adapter_update, 'failed')
        self.assertEqual(runtime.settings(self.home), previous)
        prepare.assert_not_called()
        self.manager.watch_codex_launch.assert_not_called()
        self.write.assert_not_called()

    def test_opt_out_during_preparation_is_not_reversed(self):
        def disable():
            state = dict(runtime.takeover_state(self.home), enabled=False)
            runtime._write(runtime.directory(self.home)/'takeover.json', json.dumps(state))
            return True
        with self.assertRaises(ValueError):
            port.migrate(self.home, self.previous, self.origin, disable)
        self.assertTrue(runtime.takeover_disabled(self.home))
        self.assertEqual(runtime.settings(self.home), self.previous)

    def test_unknown_tasks_and_disabled_provider_leave_original_intact(self):
        self.bridge.restart_impact.return_value = {'pending': True}
        with patch.object(self.manager.closed, 'wait', return_value=True):
            worker._restore(self.bridge, self.manager, self.target)
        self.bridge.restart_impact.assert_called_once_with(upgrade=True)
        self.manager.native_enabled = lambda _: False
        worker._restore(self.bridge, self.manager, self.target)
        self.assertEqual(runtime.settings(self.home), self.previous)
        self.write.assert_not_called()

    def test_partial_publish_rolls_back(self):
        write = runtime._write
        def fail(path, *args):
            if path.name == 'takeover.json':
                raise OSError('simulated failure')
            return write(path, *args)
        with patch.object(runtime, '_write', side_effect=fail), self.assertRaises(OSError):
            port.migrate(self.home, self.previous, self.origin, lambda: True)
        self.assertEqual(runtime.settings(self.home), self.previous)
        self.assertTrue(runtime.launch_registered(self.home))
