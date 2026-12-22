"""Movable Windows distribution and its private entry. No user profile or registry."""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import tempfile
import unittest
import sys
from unittest.mock import MagicMock, Mock, patch

from bridge.features.releases import windows_entry as entry
from bridge.platforms.windows.login_start import login_start


def private(path, create=False):
    if create:
        path.mkdir(exist_ok=True)
    return path


class WindowsEntryTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.data = private(root/'profile', create=True)
        self.source = root/'download'
        for name in (*entry.REQUIRED, '_tray/runtime.dll', '使用说明.md'):
            path = self.source/name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(name.encode())
        entry.build_index(self.source)

    def prepare(self):
        return entry.prepare(self.data, self.source, private)

    def test_move_restart_and_login_only_by_explicit_choice(self):
        (self.source/'personal.txt').write_text('private')
        saved = self.prepare()
        self.assertFalse((saved/'personal.txt').exists())
        reg = Mock(HKEY_CURRENT_USER=0, REG_SZ=1, KEY_QUERY_VALUE=1, KEY_SET_VALUE=2)
        reg.OpenKey.return_value = MagicMock()
        reg.QueryValueEx.side_effect = FileNotFoundError
        exe = str(saved/'Code-Assitant.exe')
        with patch.dict(sys.modules, winreg=reg):
            self.assertFalse(login_start(exe))
            reg.SetValueEx.assert_not_called()
            self.assertTrue(login_start(exe, True))
            command = reg.SetValueEx.call_args.args[-1]
            self.assertTrue(command.endswith(' --login'))
            reg.QueryValueEx.side_effect = None
            reg.QueryValueEx.return_value = command, 1
            self.source = self.source.rename(self.source.with_name('移动后 网关'))
            self.assertEqual(self.prepare(), saved)
            self.assertEqual(entry.prepare(self.data, saved, private), saved)
            self.assertTrue(login_start(str(self.prepare()/'Code-Assitant.exe')))
            reg.SetValueEx.assert_called_once()
            self.assertFalse(login_start(exe, False))
            reg.DeleteValue.assert_called_once()

    def test_simultaneous_first_launch(self):
        with ThreadPoolExecutor(3) as pool:
            targets = list(pool.map(lambda _: self.prepare(), range(3)))
        self.assertEqual(set(targets), {self.prepare()})
        self.assertEqual(list((self.data/entry.ENTRIES).iterdir()), [targets[0]])

    def test_changed_copy_cannot_replace_first_or_follow_its_registration(self):
        saved = self.prepare()
        (self.source/'_tray/runtime.dll').write_bytes(b'another build')
        entry.build_index(self.source)
        self.assertNotEqual(self.prepare(), saved)
        entry.verify(saved, saved.name)
        (saved/'extra.dll').touch()
        with self.assertRaises(ValueError):
            entry.prepare(self.data, saved, private)
        (saved/'extra.dll').unlink()
        (saved/'Code-Assitant.exe').write_bytes(b'other')
        with self.assertRaises(ValueError):
            entry.prepare(self.data, saved, private)

    def test_corrupt_download_does_not_publish_partial_folder(self):
        (self.source/'_tray/runtime.dll').write_bytes(b'changed')
        with self.assertRaises(ValueError):
            self.prepare()
        self.assertFalse(list((self.data/entry.ENTRIES).iterdir()))

    def test_inventory_rejects_path_escapes_and_case_collisions(self):
        inventory = self.source/entry.INDEX
        files = json.loads(inventory.read_bytes())
        for path in ('gateway/../bad', '_tray/CON', 'gateway/.local/token', 'gateway/a:stream',
                     'gateway/GATEWAY-version.json', 'gateway/\\tmp', 'gateway//bad'):
            with self.subTest(path=path), self.assertRaises(ValueError):
                inventory.write_bytes(json.dumps({**files, path: 'f'*64}).encode())
                self.prepare()
