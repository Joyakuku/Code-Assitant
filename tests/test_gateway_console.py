import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from bridge.app.console import lifecycle, snapshot
from bridge.app.upgrade import Coordinator


class Console(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.manager = Coordinator(Path(temp.name) / 'config.json')
        self.manager.base.mkdir()
        self.manager.inspect = Mock()
        self.manager._stop = Mock()
        self.manager._start = Mock()

    def test_offline_does_not_start_business_services(self):
        self.assertFalse(snapshot(self.manager).origin)
        self.manager.inspect.assert_not_called()
        self.manager._start.assert_not_called()

    @patch('bridge.api.tailnet.local_origin', return_value='https://host.tail.ts.net')
    @patch('bridge.platforms.windows.gateway_serve.check_mapping' if sys.platform == 'win32'
           else 'bridge.platforms.posix.gateway_serve.check_mapping')
    def test_address_is_bound_to_mapping_and_current_instance(self, mapping, origin):
        obj = self.manager
        obj.record.write_text('{"instanceId":"x"}')
        obj.inspect.return_value = dict(trial='', origin=origin.return_value, servePort=9000,
                                        instance='x', version='v1.2.3', socketActivation=False, systemd=False)
        self.assertEqual(snapshot(obj).origin, origin.return_value)
        mapping.side_effect = ValueError('secret')
        status = snapshot(obj)
        self.assertFalse(status.origin)
        self.assertNotIn('secret', str(status))
        mapping.side_effect = None
        obj.record.write_text('{"instanceId":"y"}')
        self.assertFalse(snapshot(obj).origin)

    def test_cancel_busy_or_replaced_never_stops(self):
        obj = self.manager
        info = dict(instance='x', socketActivation=False)
        for after in (ValueError('busy'), dict(info, instance='y')):
            obj.preflight = Mock(side_effect=[info, after])
            with self.assertRaises(ValueError):
                lifecycle(obj, 'stop', Mock())
            obj._stop.assert_not_called()
        obj.preflight = Mock(return_value=info)
        with self.assertRaises(ValueError):
            lifecycle(obj, 'stop', Mock(side_effect=ValueError('cancel')))
        obj._stop.assert_not_called()
        lifecycle(obj, 'stop', Mock())
        obj._stop.assert_called_once_with(info)
        obj._start.assert_not_called()

    def test_recheck_for_each_instance_does_not_queue(self):
        for i in range(100):
            self.manager.preflight = Mock(side_effect=[dict(instance=i, socketActivation=False),
                                                      dict(instance=i+1, socketActivation=False)])
            with self.assertRaises(ValueError):
                lifecycle(self.manager, 'stop', Mock())
        self.manager._stop.assert_not_called()

    def registration_fixture(self):
        self.manager.record.write_text('{"instanceId":"gw","accountsManagement":true}')
        self.manager.inspect.return_value = dict(trial='', origin='', instance='gw',
            desktopRegistration=True, socketActivation=False, systemd=False)

    @patch('bridge.app.console.request_pairing')
    def test_future_launch_is_not_a_connected_desktop_or_verified_private_path(self, request):
        self.registration_fixture()
        request.return_value = {'registered': True, 'state': 'disconnected'}
        state = snapshot(self.manager)
        self.assertEqual(state.desktop_detail, '未连接 · 已登记下次启动')
        self.assertFalse(state.origin)
        self.assertFalse(state.can_register)
        request.return_value = {'registered': False, 'state': 'connected'}
        state = snapshot(self.manager)
        self.assertEqual(state.desktop, '已连接')
        self.assertTrue(state.can_register)
        request.return_value = {'state': 'disabled'}
        self.assertFalse(snapshot(self.manager).can_register)
        request.return_value = {'state': 'connected', 'registered': 0}
        self.assertFalse(snapshot(self.manager).can_register)
        request.side_effect = ValueError('secret')
        state = snapshot(self.manager)
        self.assertFalse(state.can_register)
        self.assertNotIn('secret', str(state))

    @patch('bridge.app.console.request_pairing')
    def test_local_registration_once_and_uncertain_reply_is_not_replayed(self, request):
        from bridge.app.console import register_desktop
        self.registration_fixture()
        pending = {'registered': False, 'state': 'disconnected'}
        done = dict(pending, registered=True)
        request.side_effect = [pending, done, done]
        register_desktop(self.manager, 'gw')
        register_desktop(self.manager, 'gw')
        self.assertEqual([c.args[1]['value'] for c in request.call_args_list], [
            {'action': 'desktopLaunchStatus'}, {'action': 'registerDesktopLaunch', 'confirmed': True},
            {'action': 'desktopLaunchStatus'}])
        self.assertTrue(all(c.kwargs['expected']['instanceId'] == 'gw' for c in request.call_args_list))
        request.reset_mock()
        request.side_effect = [pending, {}]
        with self.assertRaises(ValueError):
            register_desktop(self.manager, 'gw')
        self.assertEqual(request.call_count, 2)
        self.manager._stop.assert_not_called()
        self.manager._start.assert_not_called()

    @patch('bridge.app.console.request_pairing')
    def test_registration_aborts_when_instance_changes_or_capability_missing(self, request):
        from bridge.app.console import register_desktop
        self.registration_fixture()
        with self.assertRaises(ValueError):
            register_desktop(self.manager, 'old')
        self.manager.inspect.return_value['trial'] = 'testing'
        with self.assertRaises(ValueError):
            register_desktop(self.manager, 'gw')
        self.manager.inspect.return_value.update(trial='', desktopRegistration=False)
        with self.assertRaises(ValueError):
            register_desktop(self.manager, 'gw')
        request.assert_not_called()
        self.manager.inspect.return_value.update(desktopRegistration=True)
        def replaced(*args, **kwargs):
            self.manager.record.write_text('{"instanceId":"new","accountsManagement":true}')
            return {'registered': False, 'state': 'disconnected'}
        request.side_effect = replaced
        with self.assertRaises(ValueError):
            register_desktop(self.manager, 'gw')
        self.assertEqual(request.call_count, 1)
