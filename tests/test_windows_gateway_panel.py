"""Exercise the actual Windows control window with synthetic gateway records."""
from dataclasses import replace
import importlib.util
import os
from pathlib import Path
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from bridge.app.console import Status

QT = bool(importlib.util.find_spec('PySide6')) and sys.platform == 'win32'


def overview(*, orphan=False):
    rows = [dict(id=app, installed=True, enabled=True, connected=app != 'claude',
                 running=True, manual=app == 'deepseek', target='a' * 32,
                 setupStatus='needs-permission' if app == 'claude' else 'ready')
            for app in ('codex', 'deepseek', 'claude', 'zcode', 'antigravity')]
    runtime = dict(state='orphan', confirmation='b' * 32) if orphan else dict(state='active')
    return dict(runtime=runtime, inventory=dict(state='fresh', rows=rows))


@unittest.skipUnless(QT, 'Windows Qt tray')
class WindowsPanel(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with patch.dict(os.environ, QT_QPA_PLATFORM='offscreen'):
            from scripts import windows_app
            from bridge.app import windows_tray
            from PySide6.QtWidgets import QApplication
            cls.app = QApplication.instance() or QApplication(['tray-check'])
            cls.panel = windows_tray
            cls.shell = windows_app

    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        folder = Path(root)
        self.manager = SimpleNamespace(record=folder/'record', directory=folder, inspect=Mock())
        self.manager.inspect.return_value = dict(instance='first', desktopRegistration=True)
        self.status = Status('网关运行中', '', 'first', version='v0.13.2', mode='独立进程',
                             origin='https://fixture.example.ts.net', checked=int(time.time()),
                             desktop='已连接', registered=True)
        self.enterContext(patch.object(self.shell.portable_update, 'active_app', return_value=(folder, folder)))
        self.login = self.enterContext(patch.object(self.shell, 'login_start', return_value=False))
        self.reader = self.enterContext(patch.object(self.panel, 'read_overview', return_value=(self.status, overview())))
        with patch.object(self.panel.WindowsTray, 'panel'):
            self.ui = self.shell.DesktopTray(self.manager, quiet=True)
        self.ui.timer.stop()
        self.ui.window.show()
        self.ui.render(self.status, overview())
        self.app.processEvents()
        self.addCleanup(self.ui.window.close)
        self.addCleanup(self.ui.tray.hide)
        self.addCleanup(self.ui.watch_timer.stop)
        self.ui._confirm = Mock(return_value=True)
        self.ui.require_owner = Mock()
        self.write = self.enterContext(patch.object(self.panel, 'request', return_value={'state': 'enabled'}))

    def wait(self):
        end = time.monotonic() + 4
        while (self.ui.running or self.ui.pending) and time.monotonic() < end:
            self.app.processEvents()
            time.sleep(.005)
        self.assertIsNone(self.ui.pending)
        self.assertFalse(self.ui.running)

    def test_capsules_and_diagnostics_are_read_only(self):
        u = self.ui
        for key in u.cards:
            u.strip.buttons[key].click()
            self.assertEqual(u.selected, key)
            self.assertEqual(sum(b.isChecked() for b in u.strip.buttons.values()), 1)
            self.assertEqual(u.app_title.text(), u.cards[key].title)
        u.set_page(2)
        self.assertGreater(u.log_rows.count(), 3)
        from PySide6.QtWidgets import QPushButton
        links = [b for b in u.log_area.findChildren(QPushButton) if 'Claude' in b.accessibleName()]
        self.assertTrue(links)
        links[0].click()
        self.assertEqual(u.selected, 'claude')
        self.assertEqual(u.guide_code.text(), 'CLD-NEEDS-PERMISSION')
        self.assertFalse(u.action.isVisible())
        self.assertEqual(u.pages.currentIndex(), 0)
        self.write.assert_not_called()
        self.reader.assert_not_called()
        self.manager.inspect.assert_not_called()
        summary = u.journal.summary()
        for value in ('fixture.example.ts.net', 'a' * 32, 'b' * 32):
            self.assertNotIn(value, summary)

    def test_application_log_filters_without_checking_another_application(self):
        u = self.ui
        u.choose('claude')
        u.probe_button.click()
        self.assertEqual(u.log_area_name, 'Claude')
        self.assertEqual(u.pages.currentIndex(), 2)
        self.assertIn('CLD-NEEDS-PERMISSION', u.journal.summary(u.log_area_name))
        self.assertNotIn('DSH', u.journal.summary(u.log_area_name))
        u.diagnostics.click()
        self.assertEqual(u.log_area_name, '')
        self.assertIn('DSH', u.journal.summary(u.log_area_name))
        self.reader.assert_not_called()
        self.write.assert_not_called()

    def test_legacy_confirmation_cancel_does_not_dispatch(self):
        self.ui.render(self.status, overview(orphan=True))
        self.ui._confirm.return_value = False
        self.ui.action.click()
        self.wait()
        self.ui._confirm.assert_called_once()
        self.write.assert_not_called()
        self.assertNotIn('orphan', self.ui.journal.summary().lower().replace('cdx-orphan', ''))

    def test_confirm_once_then_lost_receipt_only_rereads_status(self):
        self.ui.render(self.status, overview(orphan=True))
        self.write.side_effect = TimeoutError('untrusted content')
        self.ui.action.click()
        self.ui.action.click()
        self.wait()
        self.write.assert_called_once()
        manager, instance, payload, timeout = self.write.call_args.args
        self.assertIs(manager, self.manager)
        self.assertEqual(instance, 'first')
        self.assertEqual(payload, dict(action='reclaimDesktopRuntime', confirmation='b' * 32,
                                       confirmed=True, tasksConfirmed=True))
        self.assertIn('CDX-UNKNOWN', self.ui.journal.summary())
        self.assertNotIn('untrusted content', self.ui.journal.summary())
        self.reader.assert_called_once()
        self.assertFalse(self.reader.call_args.kwargs['apps'])

    def test_different_instance_invalidates_confirmation_and_return(self):
        u = self.ui
        u.render(self.status, overview(orphan=True))

        def changed(*args):
            u.render(replace(self.status, instance='replacement'), overview())
            return True

        u._confirm.side_effect = changed
        u.action.click()
        self.wait()
        self.write.assert_not_called()
        stale = u._begin('disable', 'claude')
        u.render(replace(self.status, instance='replacement'), overview())
        u.action_completed(stale, 'disabled')
        self.wait()
        self.assertNotIn('原客户端保持运行', u.journal.summary())
        u.action_completed(stale, 'closed')
        self.assertNotIn('旧运行时已退出', u.journal.summary())

    def test_user_probe_closes_writes_and_releases_after_thread_failure(self):
        u = self.ui
        u.probing = u.running = True
        u.sync_controls()
        self.assertFalse(u.manage_button.isEnabled())
        self.assertFalse(u.stop_action.isEnabled())
        self.assertIsNone(u._begin('stop', ''))
        u.render(self.status, overview())
        with patch.object(self.panel.threading.Thread, 'start', side_effect=RuntimeError()):
            u.disable_application()
            self.assertIsNone(u.pending)
            self.assertFalse(u.running)
            self.assertFalse(u.copy.isEnabled())
        self.write.assert_not_called()

    def test_manual_follow_up_is_limited_and_cancelled_on_navigation(self):
        u = self.ui
        data = overview()
        data['inventory']['followUp'] = True
        self.reader.return_value = self.status, data
        with patch.object(self.panel, 'QTimer') as timer:
            u.check_apps.click()
            self.wait()
            for _ in range(5):
                callback = timer.singleShot.call_args.args[1]
                timer.reset_mock()
                callback()
                self.wait()
            self.assertEqual(self.reader.call_count, 6)
            timer.singleShot.assert_not_called()
            self.assertTrue(all(c.kwargs['apps'] for c in self.reader.call_args_list))
            u.check_apps.click()
            self.wait()
            callback = timer.singleShot.call_args.args[1]
            u.choose('deepseek')
            callback()
            self.wait()
            self.assertEqual(self.reader.call_count, 7)
            u.check_apps.click()
            self.wait()
            callback = timer.singleShot.call_args.args[1]
            u.window.hide()
            callback()
            self.wait()
            self.assertEqual(self.reader.call_count, 8)
        self.write.assert_not_called()

    def test_stale_registration_and_malformed_overview_are_safe(self):
        u = self.ui
        u.render(self.status, {'inventory': None, 'runtime': {}})
        self.assertIn('APP-FORMAT', u.journal.summary())
        u.render(replace(self.status, registered=False), overview())
        self.assertEqual(u.desktop_state.text(), '已连接')
        self.assertTrue(u.action.isVisible() and u.manage_button.isVisible())
        u.render(replace(self.status, instance='', origin=''), {})
        self.assertFalse(u.action.isVisible() or u.manage_button.isVisible())
        self.assertFalse(u.authorize_button.isEnabled() or u.stop_button.isEnabled())

    def test_compact_window_and_long_address_keep_controls_inside_canvas(self):
        u = self.ui
        origin = 'https://' + 'w' * 57 + '.' + 'm' * 56 + '.ts.net'
        u.window.resize(515, 480)
        u.render(replace(self.status, origin=origin), overview(orphan=True))
        for _ in range(8):
            self.app.processEvents()
        self.assertEqual(u.address.toolTip(), origin)
        self.assertLess(len(u.address.text()), len(origin))
        self.assertEqual(u.pages.currentWidget().horizontalScrollBar().maximum(), 0)
        self.assertGreater(u.desktop_state.width(), u.desktop_state.fontMetrics().horizontalAdvance(u.desktop_state.text()))
        self.assertEqual(u.heading.height(), 26)
        self.assertLess(u.strip.buttons['codex'].y(), u.strip.buttons['antigravity'].y())
        self.assertGreater(u.pages.currentWidget().verticalScrollBar().maximum(), 0)

    def test_login_toggle_is_once_and_failure_restores_switch(self):
        u = self.ui
        u.set_page(1)
        self.login.reset_mock()
        self.login.return_value = True
        u.login_check.click()
        self.login.assert_called_once_with(str(u.launcher), True)
        self.assertTrue(u.login.isChecked() and u.login_check.isChecked())
        self.login.side_effect = ValueError('private')
        with patch.object(self.shell.QMessageBox, 'warning'):
            u.login_check.click()
        self.assertTrue(u.login.isChecked() and u.login_check.isChecked())
        self.assertNotIn('private', u.journal.summary())

    def test_stop_with_busy_task_never_issues_stop(self):
        u = self.ui
        with patch.object(self.shell.portable_update, 'owner', return_value=({}, {'fixture': 1})), \
             patch.object(self.shell, 'request_pairing', return_value={'busy': True}) as request, \
             patch.object(self.shell.QMessageBox, 'warning'):
            u.stop_gateway()
            self.wait()
            request.assert_called_once()
            self.assertEqual(request.call_args.args[1]['action'], 'restart-impact')
            self.assertIn('GW-STOP', u.journal.summary())


@unittest.skipUnless(QT, 'Windows Qt tray')
class Startup(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from scripts import windows_app
        cls.shell = windows_app

    def setUp(self):
        folder = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.root = folder
        self.exe = folder/'gateway/native/codex-mobile-gateway.exe'
        self.exe.parent.mkdir(parents=True)
        self.exe.write_bytes(b'fixture only')
        self.manager = SimpleNamespace(record=folder/'record', directory=folder, file=folder/'managed',
                                       inspect=Mock())
        self.record = dict(instanceId='example', pid=1234)
        self.info = dict(instance='example', pid=1234, root=str(folder/'gateway'), autoServe=True)
        self.manager.inspect.return_value = self.info
        self.manager.record.touch()
        self.reader = self.enterContext(patch.object(self.shell, 'read_record', return_value=self.record))
        self.alive = self.enterContext(patch.object(self.shell, '_previous_running', return_value=True))
        self.enterContext(patch.object(self.shell.time, 'sleep'))
        self.launch = self.enterContext(patch.object(self.shell.subprocess, 'Popen'))

    def test_transient_local_control_issue_never_spawns_another_process(self):
        self.manager.inspect.side_effect = [OSError(), self.info]
        self.shell.ensure_running(self.manager, self.root)
        self.assertEqual(self.manager.inspect.call_count, 2)
        self.launch.assert_not_called()

    def test_unresponsive_or_unknown_never_spawns(self):
        self.manager.inspect.side_effect = ValueError('secret path')
        with self.assertRaisesRegex(ValueError, 'GW-RUNNING') as info:
            self.shell.ensure_running(self.manager, self.root)
        self.assertNotIn('secret', str(info.exception))
        self.assertEqual(self.manager.inspect.call_count, 4)
        self.alive.side_effect = self.shell.StartupError('GW-PROCESS')
        with self.assertRaisesRegex(ValueError, 'GW-PROCESS'):
            self.shell.ensure_running(self.manager, self.root)
        self.launch.assert_not_called()

    def test_other_owner_trial_and_manual_mode_never_adopted(self):
        for field, value, code in [('root', str(self.root/'other'), 'OTHER'), ('autoServe', False, 'MANUAL'),
                                   ('instance', 'new', 'RECORD'), ('pid', 999, 'RECORD'), ('trial', True, 'TRIAL')]:
            self.manager.inspect.return_value = dict(self.info, **{field: value})
            with self.assertRaisesRegex(ValueError, 'GW-' + code):
                self.shell.ensure_running(self.manager, self.root)
        self.launch.assert_not_called()

    def test_dead_generation_new_process_is_inspected_before_adoption(self):
        self.manager.inspect.side_effect = [ValueError(), self.info]
        self.alive.return_value = False
        self.launch.return_value = SimpleNamespace(pid=1234, poll=lambda: None)
        self.shell.ensure_running(self.manager, self.root)
        self.launch.assert_called_once()
        self.assertEqual(self.launch.call_args.args[0][0], str(self.exe))
        self.assertEqual(self.manager.inspect.call_count, 2)

    def test_no_second_launch_on_unconfirmed_start(self):
        self.manager.record.unlink()
        self.launch.return_value = SimpleNamespace(pid=3333, poll=lambda: None)
        with self.assertRaisesRegex(ValueError, 'GW-SLOW'):
            self.shell.ensure_running(self.manager, self.root)
        self.launch.assert_called_once()

    def test_startup_errors_are_allowlisted(self):
        for error, code in ((ValueError('private text'), 'GW-START'),
                            (PermissionError('private text'), 'GW-ACCESS'), (OSError(28, 'private text'), 'GW-DISK')):
            message = self.shell.startup_message(error)
            self.assertIn(code, message)
            self.assertNotIn('private', message)

    def test_existing_read_is_shared_but_owner_is_reverified_by_rpc(self):
        from bridge.app import windows_tray
        manager = self.manager
        manager.inspect.return_value = dict(self.info, desktopRegistration=True, trial=False,
                                            socketActivation=False, systemd=False, origin='')
        current = Status('网关运行中', '', 'example')
        with patch.object(windows_tray.console, '_account_request',
                          side_effect=[{'state': 'connected', 'registered': True}, overview()] * 2) as read:
            for previous, action in [(current, 'checkDesktopOverview'),
                                     (replace(current, instance='old'), 'desktopOverview')]:
                status, details = windows_tray.read_overview(manager, previous, apps=True)
                self.assertEqual(status.instance, 'example')
                self.assertEqual(details, overview())
                self.assertEqual(read.call_args.args[2], {'action': action})
        self.assertEqual(manager.inspect.call_count, 2)
