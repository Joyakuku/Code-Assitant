"""Synthetic signed desktop updates. No real service, launcher or profile."""
import hashlib
import io
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
from unittest.mock import Mock, patch
import zipfile

from bridge.app import portable_update as update
from bridge.app.lifecycle import private_json
from bridge.features.releases import portable, cache, windows_entry
from test_release_manifest import Signed, record


class Response(io.BytesIO):
    status = 200


class PortableUpdate(Signed):
    def setUp(self):
        super().setUp()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.data = Path(tmp.name).resolve()
        self.root = self.data/'previous'
        (self.root/'gateway').mkdir(parents=True)
        (self.root/'gateway/gateway-version.json').write_text('{"tag":"v0.0.9"}')
        self.manager = SimpleNamespace(directory=self.data, record=self.data/'gateway-control.json', inspect=Mock())
        self.tag = 'v0.1.0'
        self.start(self.manager, self.root)
        self.check, self.launch = Mock(), Mock()
        self.requests = self.enterContext(patch.object(update, 'request_pairing', side_effect=self.control))
        self.busy = False
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, 'w') as bundle:
            name = 'Code-Assitant-v0.1.0-Windows-x64/'
            bundle.writestr(name+'Code-Assitant.exe', b'test')
            bundle.writestr(name+'gateway/native/codex-mobile-gateway.exe', b'test')
            bundle.writestr(name+'gateway/gateway-version.json', '{"tag":"v0.1.0"}')
        self.payload = stream.getvalue()
        self.doc = record()
        self.doc['notes'] = 'Windows-x64-SHA256: ' + hashlib.sha256(self.payload).hexdigest()
        from bridge.clients.codex.desktop_runtime_bundle import bundle_digest
        portable.unpack(io.BytesIO(self.payload), self.data/'preview', name.rstrip('/'), self.tag)
        self.doc['notes'] += '\nWindows-native-SHA256: ' + bundle_digest(self.data/'preview/gateway/native')
        self.raw = json.dumps(self.doc).encode()
        self.signature = self.key.sign(self.raw)
        self.enterContext(patch.object(cache, 'read_small', side_effect=self.metadata))
        self.download = self.enterContext(patch.object(cache, 'fetch', side_effect=lambda *_: Response(self.payload)))

    def metadata(self, url, *args):
        return (self.signature if url.endswith('.sig') else self.raw), ''

    def control(self, directory, value, timeout, expected):
        self.assertEqual(expected['instanceId'], 'old')
        if value['action'] == 'upgrade-impact':
            return ['unknown'] if self.busy else []
        self.assertEqual(value['action'], 'upgrade-stop')
        self.manager.record.unlink()
        return {}

    def start(self, manager, target):
        instance = 'old' if target == self.root else 'new'
        private_json(manager.record, {'instanceId': instance})
        manager.inspect.return_value = dict(autoServe=True, trial='', instance=instance,
            root=str(target/'gateway'), gateway='unchanged', version=self.tag if instance == 'new' else 'v0.0.9')

    def install(self, start=None):
        return update.install(self.manager, self.root, 'old', Mock(), self.check, start or self.start, self.launch)

    def movable(self):
        from test_windows_entry import private
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        external = Path(temp.name).resolve()
        source = external/'first'
        (source/'gateway/native').mkdir(parents=True)
        (source/'Code-Assitant.exe').write_bytes(b'first')
        (source/'gateway/native/codex-mobile-gateway.exe').write_bytes(b'first')
        (source/'gateway/gateway-version.json').write_text('{"tag":"v0.0.9"}')
        windows_entry.build_index(source)
        self.root = windows_entry.prepare(self.data, source, private)
        self.start(self.manager, self.root)
        update.remember_entry(self.manager, self.manager.inspect())
        name = 'Code-Assitant-v0.1.0-Windows-x64'
        newer = external/'new'
        portable.unpack(io.BytesIO(self.payload), newer, name, self.tag)
        windows_entry.build_index(newer)
        stream = io.BytesIO(self.payload)
        with zipfile.ZipFile(stream, 'a') as bundle:
            bundle.write(newer/windows_entry.INDEX, name+'/'+windows_entry.INDEX)
        self.payload = stream.getvalue()
        (external/(name+'.zip')).write_bytes(self.payload)
        self.doc['notes'] = ('Windows-x64-SHA256: ' + hashlib.sha256(self.payload).hexdigest()
                             + '\n' + self.doc['notes'].splitlines()[1])
        self.raw = json.dumps(self.doc).encode()
        self.signature = self.key.sign(self.raw)
        return newer, windows_entry.prepare(self.data, newer, private)

    def test_manual_signed_update_follows_original_login_and_registration(self):
        source, entry = self.movable()
        with self.assertRaisesRegex(ValueError, '停止'):
            update.external_entry(self.manager, source, entry)
        self.manager.record.unlink()
        self.assertEqual(update.external_entry(self.manager, source, entry), self.root)
        self.requests.assert_not_called()
        self.download.assert_not_called()
        target = update.pending_app(self.manager, self.root, self.root, self.check, self.start)
        self.assertNotEqual(target, self.root)
        self.assertEqual(update.active_app(self.data, self.root), (target, self.root))
        self.assertEqual(update.external_entry(self.manager, source, entry), self.root)
        pointer = update.read_record(self.data/'portable-current.json')
        update.verify_active(self.data, target, pointer)
        (target/'Code-Assitant.exe').write_bytes(b'replaced')
        with self.assertRaises(ValueError):
            update.verify_active(self.data, target, pointer)

    def test_changed_local_zip_never_replaces_original(self):
        source, entry = self.movable()
        self.manager.record.unlink()
        next(source.parent.glob('*.zip')).write_bytes(b'bad')
        confirm = Mock(return_value=True)
        with self.assertRaisesRegex(ValueError, '核验新版'):
            update.external_entry(self.manager, source, entry, confirm_independent=confirm)
        confirm.assert_not_called()
        self.assertFalse((self.data/'portable-pending.json').exists())
        self.assertEqual(update.active_app(self.data, self.root), (self.root, self.root))
        self.requests.assert_not_called()

    def preview(self, tag='v0.1.1'):
        from test_windows_entry import private
        source, _ = self.movable()
        (source/'gateway/gateway-version.json').write_text(json.dumps({'tag': tag}))
        windows_entry.build_index(source)
        return source, windows_entry.prepare(self.data, source, private)

    def test_only_explicit_manual_preview_leaves_original_entry_intact(self):
        source, entry = self.preview()
        binding = (self.data/'portable-entry.json').read_bytes()
        confirm = Mock(return_value=True)
        with self.assertRaisesRegex(ValueError, '停止'):
            update.external_entry(self.manager, source, entry, confirm_independent=confirm)
        confirm.assert_not_called()
        self.manager.record.unlink()
        with self.assertRaises(portable.AheadOfStable):
            update.external_entry(self.manager, source, entry)
        for answer in (False, None, 1, True):
            confirm = Mock(return_value=answer)
            result = update.external_entry(self.manager, source, entry, confirm_independent=confirm)
            self.assertEqual(result, entry if answer is True else None)
            confirm.assert_called_once_with('v0.1.1')
            self.assertEqual((self.data/'portable-entry.json').read_bytes(), binding)
            for name in ('portable-pending.json', 'portable-current.json'):
                self.assertFalse((self.data/name).exists())
        self.download.assert_not_called()
        self.requests.assert_not_called()

    def test_preview_requires_verified_manifest(self):
        source, entry = self.preview()
        self.manager.record.unlink()
        confirm = Mock(return_value=True)
        self.signature = b'x'*64
        with self.assertRaisesRegex(ValueError, '核验新版'):
            update.external_entry(self.manager, source, entry, confirm_independent=confirm)
        with patch.object(cache, 'read_small', side_effect=OSError('offline')):
            with self.assertRaisesRegex(ValueError, '核验新版'):
                update.external_entry(self.manager, source, entry, confirm_independent=confirm)
        confirm.assert_not_called()

    def test_older_than_manifest_cannot_launch_as_preview(self):
        source, entry = self.preview('v0.0.10')
        self.manager.record.unlink()
        confirm = Mock(return_value=True)
        with self.assertRaisesRegex(ValueError, '核验新版'):
            update.external_entry(self.manager, source, entry, confirm_independent=confirm)
        confirm.assert_not_called()

    def test_preview_rechecks_status_and_files_after_dialog(self):
        source, entry = self.preview()
        self.manager.record.unlink()
        for path in (self.manager.record, self.data/'gateway.pid', self.data/'portable-pending.json',
                     self.data/'portable-entry.json', entry/'Code-Assitant.exe'):
            before = path.read_bytes() if path.exists() else None
            def change(_):
                path.write_bytes(b'{}')
                return True
            with self.subTest(path=path), self.assertRaises(ValueError):
                update.external_entry(self.manager, source, entry, confirm_independent=change)
            if before is None:
                path.unlink()
            else:
                path.write_bytes(before)
        self.requests.assert_not_called()

    def test_in_app_upgrade_and_later_launch_from_new_folder_share_one_entry(self):
        source, entry = self.movable()
        self.assertEqual(self.install(), '')
        target = self.check.call_args.args[0]
        self.assertEqual(update.external_entry(self.manager, source, entry), self.root)
        self.assertEqual(update.active_app(self.data, self.root), (target, self.root))
        self.assertEqual(update.read_record(self.data/'portable-entry.json')['entry'], self.root.name)
        self.download.assert_called_once()

    def test_one_click_signed_update_and_shortcut(self):
        self.assertEqual(self.install(), '')
        self.check.assert_called_once()
        target = self.check.call_args.args[0]
        self.launch.assert_called_once_with(target, ['--after-update'])
        self.assertEqual(update.active_app(self.data, self.root), (target, self.root))
        self.assertEqual(update.active_app(self.data, target), (target, self.root))
        self.assertEqual(portable.installed_release(target)['tag'], self.tag)
        (target/'portable-release.bin').write_bytes(b'bad')
        with self.assertRaises(ValueError):
            portable.installed_release(target)
        self.assertEqual(update.active_app(self.data, self.data), (self.data, self.data))
        self.assertIsNone(portable.stage(self.data, self.tag, Mock()))
        self.download.assert_called_once()

    def test_unknown_tasks_defer_until_clean_start(self):
        self.busy = True
        self.assertIn('下次', self.install())
        self.assertIn('下次', self.install())
        self.download.assert_called_once()
        self.requests.assert_called_once()
        self.launch.assert_not_called()
        def next_start():
            return update.pending_app(self.manager, self.root, self.root, self.check, self.start)
        self.assertEqual(next_start(), self.root)
        self.manager.record.unlink()
        target = next_start()
        self.assertNotEqual(target, self.root)
        self.assertEqual(update.active_app(self.data, self.root)[0], target)
        self.assertFalse((self.data/'portable-pending.json').exists())

    def test_bad_signature_or_archive_never_stops(self):
        signature = self.signature
        self.signature = b'x'*64
        with self.assertRaises(ValueError):
            self.install()
        self.download.assert_not_called()
        self.signature = signature
        self.payload += b'changed'
        with self.assertRaises(ValueError):
            self.install()
        self.check.assert_not_called()
        self.requests.assert_not_called()

    def test_stale_instance_does_not_stop(self):
        self.check.side_effect = lambda _: private_json(self.manager.record, {'instanceId': 'replaced'})
        with self.assertRaises(update.Deferred):
            self.install()
        self.requests.assert_not_called()

    def test_signed_wrong_native_pin_never_stops(self):
        self.doc['notes'] = self.doc['notes'][:-64] + '0'*64
        self.raw = json.dumps(self.doc).encode()
        self.signature = self.key.sign(self.raw)
        with self.assertRaisesRegex(ValueError, '原生组件'):
            self.install()
        self.requests.assert_not_called()

    def test_failed_start_recovers_original_only_when_no_successor(self):
        def start(manager, root):
            if root != self.root:
                raise OSError()
            self.start(manager, root)
        with self.assertRaisesRegex(update.Deferred, '原版本'):
            self.install(start)
        self.assertEqual(self.manager.inspect()['instance'], 'old')
        self.launch.assert_not_called()

    def test_ambiguous_or_unpinned_build_and_unsafe_paths(self):
        for notes in ('', self.doc['notes']+'\n'+self.doc['notes']):
            with self.assertRaises(ValueError):
                portable.package(dict(tag=self.tag, notes=notes, version='0.1.0', compatible=True), 'v0.0.9')
        for path in ('../bad', 'C:/bad', 'file:stream', 'folder\\bad', '.local/config'):
            stream = io.BytesIO()
            with zipfile.ZipFile(stream, 'w') as bundle:
                bundle.writestr('app/'+path, b'test')
            with self.assertRaises(ValueError):
                portable.unpack(stream, self.data/'unpack', 'app', self.tag)
