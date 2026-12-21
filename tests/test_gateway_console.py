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
    @patch('bridge.platforms.posix.gateway_serve.check_mapping')
    @patch('bridge.platforms.windows.gateway_serve.check_mapping')
    def test_address_is_bound_to_mapping_and_current_instance(self, windows, posix, origin):
        obj = self.manager
        obj.record.write_text('{"instanceId":"x"}')
        obj.inspect.return_value = dict(trial='', origin=origin.return_value, servePort=9000,
                                        instance='x', version='v1.2.3', socketActivation=False, systemd=False)
        self.assertEqual(snapshot(obj).origin, origin.return_value)
        windows.side_effect = posix.side_effect = ValueError('secret')
        status = snapshot(obj)
        self.assertFalse(status.origin)
        self.assertNotIn('secret', str(status))
        windows.side_effect = posix.side_effect = None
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
