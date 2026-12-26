"""Offscreen Qt regression tests for the optional gateway overview."""
from dataclasses import replace
import importlib.util
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

from bridge.app.console import DshStatus, Status


@unittest.skipUnless(importlib.util.find_spec('PySide6'), 'optional Qt tray')
class PrivateNetworkTray(unittest.TestCase):
    @unittest.skipUnless(sys.platform == 'win32', 'Windows portable entry')
    def test_windows_owner_check_precedes_login_and_update_writes(self):
        from scripts import windows_app
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, LOCALAPPDATA=tmp):
            for args in ([], ['--login'], ['--after-update'], ['--self-check']):
                with self.subTest(args=args), patch.object(sys, 'argv', ['tray', *args]), \
                        patch.object(windows_app, 'ensure_user_owner', side_effect=ValueError('owner')), \
                        patch.object(windows_app, 'ensure_running') as start:
                    with self.assertRaisesRegex(ValueError, 'owner'):
                        windows_app.main()
                    start.assert_not_called()
                    self.assertFalse((Path(tmp)/'Programs').exists())

    @classmethod
    def setUpClass(cls):
        with patch.dict(os.environ, QT_QPA_PLATFORM='offscreen'):
            from bridge.app import tray
            cls.app = tray.QApplication.instance() or tray.QApplication([])
            cls.qt = tray

    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.manager = Mock(record=Path(root.name) / 'record')
        self.verified = Status('网关运行中', '', 'gateway', origin='https://test.example.ts.net',
                               checked=int(time.time()), desktop='已连接', registered=True)
        self.snapshot = self.enterContext(patch.object(self.qt, 'snapshot', return_value=self.verified))
        self.dsh = self.enterContext(patch.object(self.qt, 'dsh_status',
                                                   return_value=DshStatus('DSH Web', '已连接', '接入插件已连接')))
        self.ui = self.qt.Tray(self.manager)
        self.addCleanup(self.ui.timer.stop)
        self.addCleanup(self.ui.tray.hide)
        self.addCleanup(self.ui.window.close)
        self.ui.window.show()
        self.wait()
        self.snapshot.reset_mock()

    def wait(self):
        end = time.monotonic() + 3
        def busy():
            return self.ui.running or (self.ui.dsh_button is not None and self.ui.current.instance
                                       and not self.ui.dsh_button.isEnabled())
        while busy() and time.monotonic() < end:
            self.app.processEvents()
            time.sleep(.005)
        self.assertFalse(busy())

    def expire(self):
        self.ui.render(replace(self.verified, checked=int(time.time()) - 121))
        self.ui.panel()
        self.assertFalse(self.ui.copy_button.isEnabled())
        self.assertFalse(self.ui.copy.isEnabled())
        self.assertNotIn(self.verified.origin, self.ui.address.text())
        self.assertEqual(self.ui.desktop_state.text(), '已连接')

    def test_visible_expiry_and_retry_never_probe_codex(self):
        self.snapshot.return_value = replace(self.verified, origin='', checked=0, detail='私网映射尚未核验')
        self.expire()
        self.assertFalse(self.ui.verify_button.isEnabled())
        self.wait()
        self.snapshot.assert_called_once_with(self.manager, probe=False)
        self.assertFalse(self.ui.copy_button.isEnabled())
        self.assertTrue(self.ui.verify_button.isEnabled())
        self.snapshot.reset_mock()
        self.snapshot.return_value = self.verified
        self.ui.verify_button.click()
        self.ui.verify_button.click()
        self.wait()
        self.snapshot.assert_called_once_with(self.manager, probe=False)
        self.assertTrue(self.ui.copy_button.isEnabled())
        self.assertEqual(self.ui.network_state.text(), '已核验')
        self.assertEqual(self.ui.address.text(), self.verified.origin)

    def test_hidden_expiry_waits_for_reopen(self):
        self.ui.window.hide()
        with patch.object(self.qt.QSystemTrayIcon, 'isSystemTrayAvailable', return_value=True):
            self.expire()
        self.snapshot.assert_not_called()
        self.ui.show()
        self.wait()
        self.snapshot.assert_called_once_with(self.manager, probe=False)
        self.assertTrue(self.ui.copy_button.isEnabled())

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux overview')
    def test_manual_check_is_independent_and_single_flight(self):
        self.ui.show()
        self.wait()
        self.assertEqual(self.ui.dsh_title.text(), 'DSH Web')
        self.assertEqual(self.ui.dsh_badge.text(), '已连接')
        self.snapshot.reset_mock()
        self.dsh.reset_mock()
        self.dsh.return_value = DshStatus('DSH Web', '未连接', '请检查原实例')
        self.ui.dsh_button.click()
        self.ui.dsh_button.click()
        self.wait()
        self.dsh.assert_called_once_with(self.manager, 'gateway', refresh=True)
        self.snapshot.assert_not_called()
        self.assertEqual(self.ui.dsh_badge.text(), '未连接')
        self.assertEqual(self.ui.desktop_state.text(), '已连接')
        self.assertTrue(self.ui.copy_button.isEnabled())

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux overview')
    def test_changed_instance_discards_reply_and_hidden_panel_does_not_poll(self):
        self.ui.show()
        self.wait()
        old = self.ui.dsh_serial
        self.ui.render(replace(self.verified, instance='new'))
        self.ui.dsh_completed(old, 'gateway', DshStatus('DSH Web', '已连接', 'old'))
        self.assertEqual(self.ui.dsh_badge.text(), '状态未知')
        self.assertNotEqual(self.ui.dsh_note.text(), 'old')
        self.ui.window.hide()
        self.dsh.reset_mock()
        with patch.object(self.qt.QSystemTrayIcon, 'isSystemTrayAvailable', return_value=True):
            self.ui.panel()
        self.dsh.assert_not_called()
