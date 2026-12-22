"""Isolated Windows portable gateway checks. No real service or registry changes."""
import json
import os
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from bridge.platforms.windows import auto_serve as auto
from bridge.platforms.windows.login_start import login_start


HOST = 'test.example.ts.net'
ORIGIN = 'https://' + HOST
PORT = 8788
KEY = HOST + ':443'


def rule(port=PORT):
    return {'TCP': {'443': {'HTTPS': True}},
            'Web': {KEY: {'Handlers': {'/': {'Proxy': f'http://127.0.0.1:{port}'}}}}}


def result(state=None, code=0):
    return SimpleNamespace(stdout=json.dumps({'BackendState': state}).encode() if state else b'', returncode=code)


class StartTailscale(unittest.TestCase):
    def setUp(self):
        self.run = self.enterContext(patch.object(auto, '_run'))
        self.enterContext(patch.object(auto, 'cli', return_value='tailscale.exe'))
        self.enterContext(patch.dict(os.environ, SystemRoot='Windows'))
        self.check = self.enterContext(patch.object(auto, 'check_service'))
        self.enterContext(patch.object(auto.time, 'sleep'))

    def test_existing_login_is_not_reset(self):
        self.run.return_value = result('Running')
        auto.connect()
        self.run.assert_called_once_with('tailscale.exe', 'status', '--json')
        self.check.assert_called_once()

    def test_starts_service_then_reconnects_without_changing_settings(self):
        self.run.side_effect = [result(code=1), result(), result('Stopped'), result(), result('Running')]
        auto.connect()
        self.assertEqual(self.run.call_args_list[1].args[1:], ('start', 'Tailscale'))
        self.assertEqual(self.run.call_args_list[3].args, ('tailscale.exe', 'up'))
        self.check.assert_called_once()

    def test_refuses_login_and_denied_service_start(self):
        for state in ('NeedsLogin', 'NeedsMachineAuth'):
            self.run.return_value = result(state)
            with self.assertRaisesRegex(ValueError, '登录'):
                auto.connect()
        self.run.side_effect = [result(code=1), result(code=5)]
        with self.assertRaisesRegex(ValueError, '权限'):
            auto.connect()
        self.check.assert_not_called()


class Forwarding(unittest.TestCase):
    def setUp(self):
        self.config = self.enterContext(patch.object(auto, 'configuration', return_value={}))
        self.start = self.enterContext(patch.object(auto, 'ServeProcess'))
        self.ready = Mock(return_value=True)
        self.forward = auto.Forwarding(ORIGIN, PORT, self.ready)

    def test_conflicts_and_funnel_are_never_replaced(self):
        for other in (rule(), rule(8123), {'AllowFunnel': {KEY: True}}, {'TCP': {'443': {}}}):
            for config in (other, {'Foreground': {'other': other}}):
                self.config.return_value = config
                self.forward.refresh()
                self.assertIn('未修改', self.forward.detail)
        self.start.assert_not_called()

    def test_other_ports_unchanged_and_own_child_restarted(self):
        self.config.return_value = {'TCP': {'8443': {'HTTPS': True}}}
        self.forward.refresh()
        self.start.assert_called_once_with(PORT)
        first = self.forward.process
        first.alive.return_value = True
        self.config.return_value = {'Foreground': {'own': rule()}}
        self.forward.refresh()
        self.assertEqual(self.forward.detail, '')
        first.alive.return_value = False
        self.config.return_value = {}
        self.forward.refresh()
        first.close.assert_called_once()
        self.assertEqual(self.start.call_count, 2)

    def test_changed_node_or_gateway_stops_only_owned_forward(self):
        self.forward.refresh()
        self.ready.return_value = False
        self.forward.refresh()
        self.start.return_value.close.assert_called_once()
        self.assertIsNone(self.forward.process)
        self.ready.return_value = True
        self.forward.stop.set()
        self.forward.refresh()
        self.start.assert_called_once()

    def test_mapping_replaced_while_running(self):
        self.forward.refresh()
        self.config.return_value = {'Foreground': {'other': rule(8123)}}
        self.forward.refresh()
        self.start.return_value.close.assert_called_once()
        self.start.assert_called_once()
        self.assertIsNone(self.forward.process)

    def test_shutdown_joins_worker_and_closes_own_forward(self):
        self.forward.start()
        self.forward.close()
        self.assertFalse(self.forward.worker.is_alive())
        if self.start.called:
            self.start.return_value.close.assert_called_once()


class LoginPreference(unittest.TestCase):
    def test_login_registration_is_opt_in_and_never_overwrites_other_apps(self):
        reg = Mock(KEY_QUERY_VALUE=1, KEY_SET_VALUE=2, REG_SZ=1)
        reg.OpenKey.return_value = unittest.mock.MagicMock()
        with patch.dict('sys.modules', winreg=reg):
            reg.QueryValueEx.side_effect = FileNotFoundError
            self.assertFalse(login_start('my app.exe'))
            reg.SetValueEx.assert_not_called()
            self.assertTrue(login_start('my app.exe', True))
            command = reg.SetValueEx.call_args.args[-1]
            self.assertEqual(command, '"my app.exe" --login')
            reg.QueryValueEx.side_effect = None
            reg.QueryValueEx.return_value = ('other.exe', 1)
            for enabled in (True, False):
                with self.assertRaises(ValueError):
                    login_start('my app.exe', enabled)
            reg.DeleteValue.assert_not_called()
            reg.QueryValueEx.return_value = (command, 1)
            self.assertFalse(login_start('my app.exe', False))
            reg.DeleteValue.assert_called_once()
