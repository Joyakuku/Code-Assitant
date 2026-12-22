import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from bridge.app.console import lifecycle, network_report, snapshot
from bridge.app.upgrade import Coordinator


class NetworkReport(unittest.TestCase):
    @patch('bridge.app.console.subprocess.run')
    @patch('bridge.platforms.windows.auto_serve.cli', return_value=r'C:\Program Files\Tailscale\tailscale.exe')
    def test_fixed_diagnostic_only_and_no_address_output(self, cli, run):
        run.return_value.stdout = (b'{"RegionLatency":{"1":120500000,"2":32000000,"3":true,"4":-1},'
                                   b'"UDP":true,"GlobalV4":"100.1.2.3:4567"}')
        self.assertEqual(network_report(), '中继最低延迟 32 ms · UDP 可用')
        command = run.call_args.args[0]
        self.assertEqual(command[1:], ['netcheck', '--format=json'])
        self.assertEqual(run.call_args.kwargs['timeout'], 12)
        if sys.platform == 'win32':
            self.assertEqual(command[0], cli.return_value)
            self.assertEqual(run.call_args.kwargs['creationflags'], subprocess.CREATE_NO_WINDOW)
        run.return_value.stdout = b'{"RegionLatency":{"1":180000000},"UDP":false}'
        self.assertIn('UDP 未测通', network_report())

    @patch('bridge.app.console.subprocess.run')
    @patch('bridge.platforms.windows.auto_serve.cli', return_value='tailscale')
    def test_empty_and_malformed_reports_are_not_good_connections(self, cli, run):
        for data in [b'{}', b'[]', b'null', b'bad', b'{"UDP":false,"RegionLatency":{"1":0}}']:
            run.return_value.stdout = data
            self.assertNotIn('ms', network_report())
        run.side_effect = subprocess.TimeoutExpired('private-host', 12)
        self.assertIn('超时', network_report())
        run.side_effect = OSError('private-host')
        self.assertNotIn('private-host', network_report())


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
        request.return_value = {'state': 'connecting'}
        status = snapshot(self.manager)
        self.assertEqual(status.desktop, '正在连接')
        self.assertFalse(status.can_register)
        request.return_value = {'state': 'disabled'}
        self.assertFalse(snapshot(self.manager).can_register)
        request.return_value = {'state': 'connected', 'registered': 0}
        self.assertFalse(snapshot(self.manager).can_register)
        request.side_effect = ValueError('secret')
        state = snapshot(self.manager)
        self.assertFalse(state.can_register)
        self.assertNotIn('secret', str(state))

    @patch('bridge.app.console.request_pairing')
    def test_portable_repair_is_available_only_after_the_old_runtime_exits(self, request):
        from bridge.app.console import register_desktop
        self.registration_fixture()
        request.return_value = {'registered': False, 'state': 'exitRequired'}
        state = snapshot(self.manager, probe=True)
        self.assertFalse(state.can_register)
        self.assertEqual(state.desktop, '需退出 Codex')
        with self.assertRaisesRegex(ValueError, '退出 Codex'):
            register_desktop(self.manager, 'gw')
        self.assertTrue(all(c.args[1]['value']['action'] == 'desktopLaunchStatus' for c in request.call_args_list))
        request.return_value = {'registered': False, 'state': 'migrationPending'}
        waiting = snapshot(self.manager)
        self.assertEqual(waiting.desktop, '等待迁移')
        self.assertFalse(waiting.can_register)
        request.return_value = {'registered': False, 'state': 'repairRequired'}
        state = snapshot(self.manager)
        self.assertTrue(state.can_register)
        self.assertEqual(state.desktop, '需重新登记')
        request.side_effect = [request.return_value, {'registered': True}]
        register_desktop(self.manager, 'gw')
        self.assertEqual(request.call_args.args[1]['value'], {'action': 'registerDesktopLaunch', 'confirmed': True})

    @patch('bridge.app.console.request_pairing')
    def test_countdown_never_renews_serve_evidence_or_reuses_another_instance(self, request):
        from bridge.app.console import Status, watch_snapshot
        self.registration_fixture()
        origin = 'https://computer.example.ts.net'
        previous = Status('网关运行中', '已核验', 'gw', origin=origin, checked=100, watch_seconds=100)
        self.manager.inspect.return_value['origin'] = origin
        request.return_value = {'state': 'connected', 'registered': True}
        with patch('bridge.app.console.time.time', return_value=110) as clock, \
                patch('bridge.app.console.snapshot') as full:
            state = watch_snapshot(self.manager, previous)
            full.assert_not_called()
            self.assertEqual((state.desktop, state.watch_seconds, state.checked), ('已连接', 0, 100))
            self.assertEqual(request.call_args.args[1]['value'], {'action': 'desktopLaunchStatus'})
            clock.return_value = 220
            watch_snapshot(self.manager, previous)
            full.assert_called_once_with(self.manager)
            clock.return_value = 115
            self.manager.inspect.return_value['instance'] = 'new'
            watch_snapshot(self.manager, previous)
            self.assertEqual(full.call_count, 2)
            request.assert_called_once()

    @patch('bridge.app.console.request_pairing')
    def test_watch_countdown_only_applies_to_verified_disconnected_registration(self, request):
        self.registration_fixture()
        for state, registered, seconds, expected in (
                ('disconnected', True, 300, 300), ('disconnected', True, 1, 1),
                ('disconnected', False, 300, 0), ('disconnected', True, 301, 0),
                ('connected', True, 30, 0), ('disconnected', True, True, 0)):
            request.return_value = dict(registered=registered, state=state, watchSeconds=seconds)
            self.assertEqual(snapshot(self.manager).watch_seconds, expected)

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
        if sys.platform == 'win32':
            self.assertEqual(request.call_args_list[1].kwargs['timeout'], 300)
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


@unittest.skipUnless(sys.platform == 'linux', 'Linux local control events')
class LinuxControlEvents(unittest.TestCase):
    def setUp(self):
        from bridge.app import lifecycle as control
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.api = control
        self.server = control.GatewayControl(self.root)
        self.addCleanup(self.server.close)

    def test_no_idle_rescans_and_only_exact_stop_record_can_wake_shutdown(self):
        from threading import Event
        first, rescan, stopped = Event(), Event(), Event()
        read = self.api.read_record

        def observe(path):
            result = read(path)
            if path == self.server.request_path:
                (rescan if first.is_set() else first).set()
            return result

        with patch.object(self.api, 'read_record', side_effect=observe):
            self.server.start(stopped.set, instance_id='test')
            self.assertTrue(first.wait(2))
            self.api.private_json(self.root / 'other', {})
            self.api.private_json(self.server.pairing_dir / 'noise.response', {})
            self.assertFalse(rescan.wait(.5))
            self.api.private_json(self.server.request_path, {'instanceId': 'test'})
            self.assertTrue(rescan.wait(2))
            self.assertFalse(stopped.is_set())
            self.api.private_json(self.server.request_path, self.server.record)
            self.assertTrue(stopped.wait(2))

    def test_parallel_responses_are_distinct_and_close_interrupts_wait(self):
        from concurrent.futures import ThreadPoolExecutor
        self.server.start(Mock(), accounts=lambda value: value, instance_id='test')

        def send(i):
            return self.api.request_pairing(self.root, {'action': 'accounts', 'value': {'i': i}})

        with ThreadPoolExecutor(max_workers=8) as pool:
            self.assertEqual(list(pool.map(send, range(24))), [{'i': i} for i in range(24)])
        self.assertFalse(list(self.server.pairing_dir.iterdir()))
        self.server.close()
        self.assertFalse(self.server.worker.is_alive())

    def test_unavailable_watch_uses_original_control_path(self):
        with patch('bridge.platforms.linux.directory_events._watch', side_effect=OSError()):
            self.server.start(Mock(), instance_id='fallback')
            self.assertEqual(self.api.request_pairing(self.root, {'action': 'status'}),
                             {'instanceId': 'fallback'})

    def test_moved_directory_requests_rescan_before_returning_to_polling(self):
        from bridge.platforms.linux.directory_events import directory_wait
        folder = self.root / 'requests'
        folder.mkdir()
        fallback = Mock()
        with directory_wait([(folder, lambda name: False)], fallback, cancellable=True) as wait:
            folder.rename(self.root / 'moved')
            wait(1)
            fallback.assert_not_called()
            self.assertEqual(wait.rescan_interval, .2)
            wait(.05)
            fallback.assert_called_once_with(.05)


class DshTrayStatus(unittest.TestCase):
    def setUp(self):
        from bridge.app.console import dsh_status
        self.read = dsh_status
        self.manager = Mock()
        self.manager.inspect.return_value = {'instance': 'a', 'trial': False}
        self.record = {'instanceId': 'a', 'desktopSessionsManagement': True}
        self.control = self.enterContext(patch('bridge.app.console.read_record', return_value=self.record))
        self.send = self.enterContext(patch('bridge.app.console.request_pairing'))
        self.row = dict(id='deepseek', enabled=True, installed=True, connected=True, webProfile=True)
        self.result = dict(clients=[self.row], gatewayRunning=True, pending=False)
        self.send.return_value = self.result

    def test_web_identity_requires_web_profile_and_live_connection(self):
        for fields, title, label in (
                ({}, 'DSH Web', '已连接'),
                ({'webProfile': False}, 'DeepSeek Harness', '已连接'),
                ({'enabled': False}, 'DSH Web', '未启用'),
                ({'connected': False, 'historyAvailable': True}, 'DSH Web', '未连接'),
                ({'connected': False, 'connectionState': 'connecting'}, 'DSH Web', '正在连接'),
                ({'connected': False, 'setupStatus': 'restart-required'}, 'DSH Web', '待重载'),
                ({'connected': 'true'}, 'DeepSeek Harness', '状态未知')):
            with self.subTest(fields=fields):
                self.send.return_value = dict(self.result, clients=[dict(self.row, **fields)])
                status = self.read(self.manager, 'a')
                self.assertEqual((status.title, status.label), (title, label))

    @patch('bridge.app.console.time.sleep')
    def test_pending_cache_is_never_used_and_only_first_read_requests_refresh(self, sleep):
        self.send.side_effect = [dict(self.result, pending=True),
                                 dict(self.result, clients=[dict(self.row, connected=False)])]
        self.assertEqual(self.read(self.manager, 'a', refresh=True).label, '未连接')
        self.assertEqual([c.args[1] for c in self.send.call_args_list], [
            {'action': 'desktop-sessions', 'value': {'action': 'clients', 'refresh': True}},
            {'action': 'desktop-sessions', 'value': {'action': 'clients'}}])
        for call in self.send.call_args_list:
            self.assertEqual(call.kwargs['expected'], self.record)

    def test_unconfirmed_records_and_failures_never_claim_connection(self):
        self.assertEqual(self.read(self.manager, 'other').label, '状态未知')
        self.send.assert_not_called()
        for failure in [dict(self.result, refreshError='private'), dict(self.result, clients=[]),
                        dict(self.result, clients=[self.row, self.row]), dict(self.result, gatewayRunning=False),
                        dict(self.result, pending=None), TimeoutError('private')]:
            self.send.side_effect = [failure]
            status = self.read(self.manager, 'a')
            self.assertEqual(status.label, '状态未知')
            self.assertNotIn('private', status.detail)
        self.send.side_effect = [self.result]
        self.control.side_effect = [self.record, dict(self.record, instanceId='new')]
        self.assertEqual(self.read(self.manager, 'a').label, '状态未知')
