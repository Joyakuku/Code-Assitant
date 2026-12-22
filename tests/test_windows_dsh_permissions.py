"""Real Windows file ACLs and a fixture profile. No user application is started."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from bridge.clients.deepseek.adapter import DeepSeek
from bridge.clients.deepseek import provenance, setup, windows_permissions as repair
from bridge.platforms.windows import local_service as native


@unittest.skipUnless(sys.platform == 'win32', 'Requires Windows private ACLs')
class WindowsPluginPermissions(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory(dir=Path(__file__).resolve().parents[1]/'.tmp')
        self.addCleanup(work.cleanup)
        self.base = Path(work.name).resolve()
        self.home = self.base/'profile'
        self.patch = self.home/'profiles/desktop/cordis.patch.yml'
        self.patch.parent.mkdir(parents=True)
        self.patch.write_bytes(b'# arbitrary settings\n[]\n')
        self.directory = self.base/'desktop-sessions/deepseek'
        self.adapter = DeepSeek(self.directory, self.home)
        self.adapter.ensure_installed()
        self.source = self.directory/repair.SOURCE
        self.receipt = provenance.receipt_path(self.home, self.directory)
        self.descriptor = dict(id='deepseek', installed=True, dataDirectory=str(self.home),
                               executable=str(self.base/'fixture.exe'))
        self.state = dict(pids=[], running=False, unknown=False)
        self.inspect = self.enterContext(patch.object(repair, 'inspect_client', return_value=self.state))
        self.before = {path: path.read_bytes() for path in (
            self.patch, self.receipt, *(self.directory/name for name in (*repair.RECORDS, repair.PATCH_BACKUP)))}

    def deny_read(self):
        subprocess.run(['icacls.exe', str(self.source), '/deny', '*S-1-1-0:(RD)'],
                       check=True, capture_output=True, creationflags=subprocess.CREATE_NO_WINDOW)
        self.assertTrue(native.read_access_denied(self.source))
        with self.assertRaises(PermissionError):
            self.source.read_bytes()

    def repair(self):
        return repair.repair_on_connect(self.directory, self.descriptor)

    def test_fresh_install_and_healthy_connect_use_user_acl_without_changes(self):
        self.assertEqual(native.read_private_bytes(self.source, 1024*1024), provenance.packaged_source()[0])
        self.assertIsNone(self.repair())
        self.inspect.assert_not_called()

    def test_repair_preserves_credentials_receipt_and_patch_and_keeps_original(self):
        self.deny_read()
        with self.assertRaises(setup.SourcePermissionError):
            self.adapter.discover_existing()
        backup = self.repair()
        self.assertTrue(native.read_access_denied(backup/repair.SOURCE))
        self.assertEqual(native.read_private_bytes(self.source, 1024*1024), provenance.packaged_source()[0])
        self.assertTrue(self.adapter.discover_existing()['installed'])
        for file, raw in self.before.items():
            self.assertEqual(file.read_bytes(), raw)
        self.assertIsNone(self.repair())

    def test_late_process_restores_original_directory(self):
        self.deny_read()
        self.inspect.side_effect = [self.state, self.state, dict(self.state, running=True, pids=[101])]
        inode = self.directory.stat().st_ino
        with self.assertRaisesRegex(ValueError, '正在运行'):
            self.repair()
        self.assertEqual(self.directory.stat().st_ino, inode)
        self.assertTrue(native.read_access_denied(self.source))

    def test_explicit_local_action_repairs_cached_error_without_starting_or_enabling(self):
        from bridge.clients.manager import DesktopSessions
        self.deny_read()
        sessions = DesktopSessions(self.base, gateway_running=True)
        self.addCleanup(sessions.close)
        sessions.config.update(discovered={'deepseek': self.descriptor}, deepseekHome=str(self.home),
                               deepseekAdapterDirectory=str(self.directory), enabled={'deepseek': False})
        sessions._prepare_discovered('deepseek', self.descriptor)
        self.assertTrue(sessions.deepseek_restore_error)
        self.assertTrue(native.read_access_denied(self.source))
        with patch('bridge.clients.lifecycle.launch_deepseek') as launch:
            action = {'action': 'repair-deepseek-permissions'}
            with patch.dict(sessions.config, deepseekManualBinding={'file': 'external'}):
                self.assertFalse(sessions.control(action)['repaired'])
            self.assertTrue(sessions.control(action)['repaired'])
            self.assertIsNone(sessions.deepseek_restore_error)
            self.assertFalse(sessions.native_enabled('deepseek'))
            self.assertFalse(sessions.control(action)['repaired'])
            launch.assert_not_called()

    def test_readable_changed_source_is_never_reinstalled(self):
        self.source.write_bytes(b'foreign')
        self.assertIsNone(self.repair())
        with self.assertRaises(provenance.ProvenanceError):
            self.adapter.discover_existing()
        self.assertEqual(self.source.read_bytes(), b'foreign')

    def test_does_not_repair_unverified_credential_or_missing_receipt(self):
        self.deny_read()
        cred = self.directory/'connection.json'
        native.write_private(cred, json.dumps(dict(json.loads(cred.read_bytes()), token='changed')).encode())
        with self.assertRaisesRegex(ValueError, '原登记'):
            self.repair()
        native.write_private(cred, self.before[cred])
        self.receipt.unlink()
        with self.assertRaisesRegex(ValueError, '原登记'):
            self.repair()
        self.assertTrue(native.read_access_denied(self.source))

    def test_unknown_and_running_processes_or_unexpected_contents_prevent_repair(self):
        self.deny_read()
        for key in ('running', 'unknown'):
            with patch.dict(self.state, {key: True}), self.assertRaisesRegex(ValueError, '正在运行'):
                self.repair()
        (self.directory/'endpoint.json').touch()
        with self.assertRaisesRegex(ValueError, '额外文件'):
            self.repair()
        self.assertTrue(native.read_access_denied(self.source))

    def test_reject_changes_while_preparing(self):
        self.deny_read()
        def race(_):
            if self.inspect.call_count == 2:
                self.patch.write_bytes(self.patch.read_bytes()+b'# changed\n')
            return self.state
        self.inspect.side_effect = race
        with self.assertRaisesRegex(ValueError, '发生变化'):
            self.repair()
        self.assertTrue(native.read_access_denied(self.source))

    def test_denied_other_profile_and_stale_plugin_not_repaired(self):
        self.deny_read()
        with patch.dict(self.descriptor, nativeProfile=True):
            self.assertIsNone(self.repair())
        receipt = provenance.read_receipt(self.home, self.directory)
        receipt['source']['sha256'] = 'f'*64
        native.write_record(self.receipt, receipt)
        with self.assertRaisesRegex(ValueError, '原登记'):
            self.repair()
        self.assertTrue(native.read_access_denied(self.source))
