"""Portable DSH tray commands, using only the expected local gateway instance."""
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from bridge.app import windows_dsh as tray


class WindowsDshTrayTests(unittest.TestCase):
    def setUp(self):
        self.owner = self.enterContext(patch.object(tray.portable_update, 'owner', return_value=({}, {'pid': 111})))
        self.request = self.enterContext(patch.object(tray, 'request_pairing'))
        self.sleep = self.enterContext(patch.object(tray.time, 'sleep'))
        self.progress = Mock()

    def run_tray(self, *responses):
        self.request.side_effect = responses
        return tray.connect(SimpleNamespace(directory='private'), 'root', 'instance', self.progress)

    def row(self, **values):
        return {'clients': [dict({'id': 'deepseek', 'installed': True, 'enabled': True}, **values)]}

    def test_after_repair_only_follow_status_no_start_replay(self):
        result = self.run_tray(self.row(), {'repaired': True}, self.row(connectionState='connecting'),
                               {'pending': True}, self.row(connected=True))
        self.assertEqual(result, '已修复插件权限。DSH 已连接。')
        self.assertEqual([call.args[1]['value']['action'] for call in self.request.call_args_list],
                         ['scan', 'repair-deepseek-permissions', 'connect-deepseek', 'clients', 'clients'])
        for call in self.request.call_args_list:
            self.assertEqual(call.kwargs['expected'], {'pid': 111})
        self.assertEqual(self.owner.call_count, 2)

    def test_healthy_connection_never_reinstalls(self):
        self.assertEqual(self.run_tray(self.row(connected=True)), 'DSH 已连接。')
        self.request.assert_called_once()

    def test_disabled_connection_enables_once_and_identifies_first_launch(self):
        result = self.run_tray(self.row(enabled=False), {'repaired': False}, self.row(setupStatus='needs-first-launch'))
        self.assertIn('首次设置', result)
        self.assertEqual(self.request.call_args.args[1]['value'],
                         {'action': 'toggle-client', 'provider': 'deepseek', 'enabled': True})

    def test_busy_never_runs_launch_command(self):
        self.assertIn('完全退出', self.run_tray(self.row(), ValueError(tray.permissions.BUSY)))
        self.assertEqual(self.request.call_count, 2)

    def test_only_known_reasons_cross_into_tray(self):
        self.assertIn('插件', self.run_tray(self.row(), ValueError(tray.permissions.DENIED)))
        self.assertIn('网关实例', self.run_tray(ValueError('本机实例已变化，未执行操作')))
        self.assertIn('超时', self.run_tray(ValueError('扫码登录操作超时，请重试')))
        self.assertNotIn('token=', self.run_tray(ValueError('Harness 接入配置错误 token=secret')))
        self.assertNotIn('secret', self.run_tray(self.row(), PermissionError('secret')))

    def test_startup_timeout_does_not_reissue_write(self):
        with patch.object(tray.time, 'monotonic', side_effect=[1, 122]):
            result = self.run_tray(self.row(), {'repaired': False}, self.row(connectionState='starting'))
        self.assertIn('超时', result)
        self.assertEqual(self.request.call_count, 3)
