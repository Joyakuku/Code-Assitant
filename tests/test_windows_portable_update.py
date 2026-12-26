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

    def indexed(self, *, legacy=False, tamper=False):
        self.tag = 'v0.13.2' if legacy else 'v0.13.4'
        root = self.data/'preview'
        (root/'gateway/gateway-version.json').write_bytes(json.dumps({'tag': self.tag}).encode())
        (root/'_tray').mkdir()
        (root/'_tray/helper.dll').write_bytes(b'library')
        self.index = windows_entry.build_index(root)
        if tamper:
            (root/'_tray/helper.dll').write_bytes(b'changed')
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, 'w') as bundle:
            for file in root.rglob('*'):
                if file.is_file():
                    bundle.write(file, 'Code-Assitant-'+self.tag+'-Windows-x64/'+file.relative_to(root).as_posix())
        self.payload = stream.getvalue()
        self.doc['tag'] = self.tag
        for item in self.doc['assets']:
            item['url'] = item['url'].replace('/v0.1.0/', '/'+self.tag+'/')
            if item['platform'] == 'gateway':
                item['version'] = self.tag[1:]
        self.doc['notes'] = ('Windows-x64-SHA256: ' + hashlib.sha256(self.payload).hexdigest() +
                             '\nWindows-native-SHA256: ' + portable.native_pin(self.doc))
        if not legacy:
            self.doc['notes'] += '\nWindows-entry-SHA256: ' + self.index
        self.raw = json.dumps(self.doc).encode()
        self.signature = self.key.sign(self.raw)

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

    def test_one_click_signed_update_and_shortcut(self):
        self.assertEqual(self.install(), '')
        self.check.assert_called_once()
        target = self.check.call_args.args[0]
        self.launch.assert_called_once_with(target, ['--after-update'])
        self.assertEqual(update.active_app(self.data, self.root), (target, self.root))
        self.assertEqual(update.active_app(self.data, target), (target, self.root))
        self.assertEqual(portable.installed_release(target)['tag'], self.tag)
        update.verify_active(self.data, target, self.root)
        (target/'portable-release.bin').write_bytes(b'bad')
        with self.assertRaises(ValueError):
            portable.installed_release(target)
        self.assertEqual(update.active_app(self.data, self.data), (self.data, self.data))
        self.assertIsNone(portable.stage(self.data, self.tag, Mock()))
        self.download.assert_called_once()

    def test_legacy_stage_still_returns_a_pair(self):
        target, tag = portable.stage(self.data, 'v0.0.9', Mock())
        self.assertEqual(portable.installed_release(target)['tag'], tag)

    def test_malformed_missing_and_duplicate_entry_pin_block_new_release(self):
        self.indexed()
        original = self.doc['notes']
        for notes in (original.rsplit('\n', 1)[0], original[:-1],
                      original+'\nWindows-entry-SHA256: '+self.index):
            with self.subTest(notes=notes):
                with self.assertRaisesRegex(ValueError, '文件清单'):
                    portable.entry_pin({**self.doc, 'notes': notes})
        self.doc['notes'] = original[:-64] + '0'*64
        self.raw = json.dumps(self.doc).encode()
        self.signature = self.key.sign(self.raw)
        with self.assertRaisesRegex(ValueError, '文件清单'):
            self.install()
        self.check.assert_not_called()
        self.requests.assert_not_called()

    def test_index_checked_before_self_check_even_with_matching_zip_pin(self):
        self.indexed(tamper=True)
        with self.assertRaisesRegex(ValueError, '文件已变化'):
            self.install()
        self.check.assert_not_called()
        self.requests.assert_not_called()

    def test_installed_update_rechecks_signed_index_and_rejects_replacement(self):
        self.indexed()
        self.install()
        target = self.check.call_args.args[0]
        pointer = self.data/'portable-current.json'
        record = json.loads(pointer.read_bytes())
        self.assertEqual(record['index'], self.index)
        update.verify_active(self.data, target, self.root)
        with self.assertRaises(ValueError):
            update.verify_active(self.data, target, self.root.parent)
        (target/'Code-Assitant.exe').write_bytes(b'changed')
        with self.assertRaisesRegex(ValueError, '文件已变化'):
            update.verify_active(self.data, target, self.root)
        (target/windows_entry.INDEX).unlink()
        record.pop('index')
        private_json(pointer, record)
        with self.assertRaises((OSError, ValueError)):
            update.verify_active(self.data, target, self.root)

    def test_previous_indexed_zip_uses_its_original_private_pin(self):
        self.indexed(legacy=True)
        self.install()
        target = self.check.call_args.args[0]
        update.verify_active(self.data, target, self.root)
        (target/windows_entry.INDEX).write_bytes(b'{}')
        with self.assertRaisesRegex(ValueError, '身份不一致'):
            update.verify_active(self.data, target, self.root)

    def test_deferred_update_keeps_index_and_rechecks_before_running(self):
        self.indexed()
        self.busy = True
        self.install()
        target = self.check.call_args.args[0]
        pending = self.data/'portable-pending.json'
        self.assertEqual(json.loads(pending.read_bytes())['index'], self.index)
        self.manager.record.unlink()
        (target/'_tray/extra.dll').write_bytes(b'additional')
        start = Mock()
        result = update.pending_app(self.manager, self.root, self.root, self.check, start)
        self.assertEqual(result, self.root)
        self.check.assert_called_once()
        start.assert_not_called()
        self.assertFalse((self.data/'portable-current.json').exists())

    def test_deferred_update_preserves_verified_index_when_promoted(self):
        self.indexed()
        self.busy = True
        self.install()
        self.manager.record.unlink()
        target = update.pending_app(self.manager, self.root, self.root, self.check, self.start)
        self.assertEqual(json.loads((self.data/'portable-current.json').read_bytes())['index'], self.index)
        update.verify_active(self.data, target, self.root)

    def test_changed_self_check_output_does_not_stop_current_gateway(self):
        self.indexed()
        self.check.side_effect = lambda target: (target/'_tray/helper.dll').unlink()
        with self.assertRaisesRegex(ValueError, '文件不完整'):
            self.install()
        self.requests.assert_not_called()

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
