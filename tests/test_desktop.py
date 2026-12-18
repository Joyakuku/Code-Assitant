import copy
import io
import json
import os
import socket
import tempfile
import threading
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import bridge.features.network.interfaces as network_interfaces
from bridge.api.validation import FieldError
from bridge.app.desktop import Desktop
from bridge.clients.codex.catalog import Catalog
from bridge.features.auth.auth import Auth, LoginRejected
from bridge.features.notifications.channels import settings

ROOT = Path(__file__).resolve().parents[1]
import bridge.features.network.interfaces as network_interfaces


class AddressTests(unittest.TestCase):
    def test_interface_addresses_do_not_require_hostname_dns(self):
        rows = [{'id': 'en0', 'name': 'en0', 'addresses': ['192.168.1.5']}]
        platform = SimpleNamespace(enumerate_interfaces=lambda: rows)
        with patch.object(network_interfaces, '_platform_module', return_value=platform):
            self.assertEqual(network_interfaces.eligible_lan_addresses(), ['192.168.1.5'])

    def test_unresolvable_enumeration_fails_closed_without_dns_guessing(self):
        platform = SimpleNamespace(enumerate_interfaces=lambda: [])
        with patch.object(network_interfaces, '_platform_module', return_value=platform):
            self.assertEqual(network_interfaces.eligible_lan_addresses(), [])


class DesktopTests(unittest.TestCase):
    def test_local_services_follow_selected_app_runtime_and_preserve_explicit_source(self):
        old, discovered = self.directory/'old-runtime', self.directory/'discovered-runtime'
        old.touch(); discovered.touch()
        for platform, automatic, explicit, expected in (
            ('posix', old, '', discovered), ('nt', old, '', discovered),
            ('nt', None, '', discovered), ('posix', old, str(old), old),
            ('nt', old, str(old), old)):
            with self.subTest(platform=platform, automatic=automatic, explicit=explicit):
                desktop = Desktop(self.directory)
                preferences = {'codexHome': str(self.directory), 'codexBin': explicit, 'ipcPath': ''}
                def bridge(home, directory, **options):
                    return SimpleNamespace(catalog_reader=Catalog(home, options['codex_bin']))
                with patch.object(desktop, 'preferences', return_value=preferences), \
                        patch('bridge.app.desktop.os', SimpleNamespace(name=platform)), \
                        patch('bridge.clients.discovery.inventory_current', return_value=False), \
                        patch('bridge.clients.discovery.discover_clients', return_value={'codex': {'runtime': str(discovered)}}), \
                        patch.object(Catalog, 'find_runtime', return_value=automatic), \
                        patch('bridge.app.service.Bridge', side_effect=bridge) as construct, \
                        patch('bridge.clients.manager.DesktopSessions'):
                    result, _ = desktop.local_services()
                    self.assertEqual(construct.call_args.kwargs['codex_bin'], explicit or None)
                    self.assertEqual(result.catalog_reader.executable, expected)
                    self.assertEqual(result.catalog_reader._automatic_runtime, not explicit)

    def test_watch_display_reads_only_metadata_used_by_current_rows(self):
        with patch.object(self.desktop,'preferences',side_effect=AssertionError('no watches')), \
                patch('bridge.clients.codex.remote.AppHosts',side_effect=AssertionError('unused remote hosts')), \
                patch('bridge.features.sessions.store.SessionStore',side_effect=AssertionError('unused local store')):
            self.assertEqual(self.desktop.notification_watches({'action':'list'}), {'watches':[]})
        home = self.directory/'display-home'
        home.mkdir()
        watches = self.directory/'notification-watches.json'
        watches.write_text(json.dumps([{'host':'remote','id':'one'}]))
        state = home/'.codex-global-state.json'
        def rename(label):
            state.write_text(json.dumps({'codex-managed-remote-connections':[
                {'hostId':'remote','alias':'fixture','displayName':label}]}))
        def read():
            return self.desktop.notification_watches({'action':'list'},preferences={'codexHome':str(home)})['watches'][0]['hostLabel']
        from bridge.clients.codex.remote import AppHosts
        with patch.object(AppHosts,'state',autospec=True,side_effect=AppHosts.state) as parse, \
                patch('bridge.features.sessions.store.SessionStore',side_effect=AssertionError('remote label only')):
            rename('first')
            self.assertEqual([read(),read()],['first','first'])
            rename('second')
            self.assertEqual(read(),'second')
            self.assertEqual(parse.call_count,2)

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=ROOT/'.tmp')
        self.directory = Path(self.temp.name)
        self.desktop = Desktop(self.directory)
        self.desktop.status = lambda: {'running': False, 'portOccupied': False, 'supportsNotifications': False}

    def tearDown(self):
        self.temp.cleanup()

    def value(self):
        snapshot = self.desktop.snapshot()
        snapshot['preferences']['codexHome'] = str(self.directory)
        return snapshot

    def test_snapshot_does_not_poll_watches_or_advertise_a_stopped_gateway(self):
        with patch.object(self.desktop, 'notification_watches', side_effect=AssertionError('watch list read')):
            value = self.desktop.snapshot()
        self.assertFalse(value['runtime']['running'])
        self.assertEqual(value['urls'], [])

    def test_snapshot_stream_does_not_wait_for_the_live_device_list(self):
        reading = threading.Event()
        release = threading.Event()

        def read_devices(value, *, live_only):
            reading.set()
            if not release.wait(3):
                raise AssertionError('snapshot did not run while the device list was pending')
            self.assertEqual(value, {'action': 'list'})
            self.assertTrue(live_only)
            return {'sessions': []}

        def requests():
            yield '{"action":"devices"}'
            self.assertTrue(reading.wait(3))
            yield '{"action":"snapshot"}'
            release.set()
            yield '{"action":"devices","payload":{"action":"revoke"}}'

        result = io.StringIO()
        with patch.object(self.desktop, 'devices', side_effect=read_devices) as devices:
            self.desktop.snapshot_stream(requests(), result)
        snapshot, *replies = [json.loads(line) for line in result.getvalue().splitlines()]
        self.assertEqual(snapshot['action'], 'snapshot')
        self.assertTrue(snapshot['ok'])
        self.assertIn({'action': 'devices', 'ok': True, 'result': {'sessions': []}}, replies)
        self.assertIn({'action': None, 'ok': False, 'error': '不支持的状态查询'}, replies)
        devices.assert_called_once()

    def test_live_device_list_leaves_stopped_gateway_for_normal_device_management(self):
        with patch('bridge.app.desktop.Auth', side_effect=AssertionError('offline auth initialized')):
            self.assertIsNone(self.desktop.devices({'action': 'list'}, live_only=True))
        self.assertFalse(self.desktop.config_path.exists())

    def test_webhook_snapshot_masks_url_and_headers(self):
        from bridge.features.notifications.channels import save_settings
        save_settings(self.directory, {'webhookEnabled': True,
            'webhookUrl': 'https://receiver.example/secret?signature=private',
            'webhookHeaders': {'Authorization': 'Bearer secret'}})
        import json
        visible = self.desktop.snapshot()['notifications']
        self.assertEqual(visible['webhookUrlDisplay'], 'https://receiver.example')
        self.assertTrue(visible['hasWebhookUrl'] and visible['hasWebhookHeaders'])
        self.assertEqual(visible['webhookUrl'], '')
        self.assertEqual(visible['webhookHeaders'], {})
        self.assertNotIn('private', json.dumps(visible))
        self.assertNotIn('secret', json.dumps(visible))

    def test_defaults_preserve_8787_and_private_credentials(self):
        snapshot = self.value()
        self.assertEqual(snapshot['preferences']['port'], 8787)
        self.assertEqual(snapshot['auth']['mode'], 'tailscale')
        self.assertFalse(snapshot['notifications']['enabled'])
        self.assertFalse(snapshot['notifications']['barkEnabled'])
        self.assertNotIn('hash', snapshot['auth'])
        self.assertFalse((self.directory/'首次登录.txt').exists())

    def test_stale_connection_preferences_cannot_change_the_private_listener(self):
        value = self.value()
        value['preferences'].update(lan=True, tunnel=True, connections=[{'id': 'obsolete'}])
        value['notifications'].update(token='synthetic-token')
        snapshot = self.desktop.save(value)
        self.assertEqual(snapshot['auth'], {'mode': 'tailscale'})
        self.assertFalse({'lan', 'tunnel', 'connections'} & snapshot['preferences'].keys())
        self.assertNotIn('synthetic-token', json.dumps(snapshot))
        self.assertTrue(snapshot['notifications']['hasToken'])
        self.assertNotIn('--lan', self.desktop.argv())

    def test_notification_tests_use_selected_channel_and_hide_service_errors(self):
        with patch('bridge.app.desktop.publish') as ntfy, patch('bridge.app.desktop.publish_bark') as bark:
            self.assertIn('Bark', self.desktop.test_notification({'channel': 'bark'})['message'])
            self.assertFalse(ntfy.called)
            bark.assert_called_once()
            self.desktop.test_notification()
            ntfy.assert_called_once()
            with self.assertRaises(ValueError): self.desktop.test_notification({'channel': 'unknown'})
        with patch('bridge.app.desktop.publish_bark', side_effect=RuntimeError('private-bark-key')):
            with self.assertRaisesRegex(ValueError, '^Bark 测试失败') as error:
                self.desktop.test_notification({'channel': 'bark'})
            self.assertNotIn('private-bark-key', str(error.exception))

    def test_logs_redact_both_notification_secrets(self):
        value = self.value()
        value['notifications'].update(token='private-token', barkKey='private-bark-key')
        self.desktop.save(value)
        (self.directory/'gateway.log').write_text('example private-token private-bark-key\n')
        text = self.desktop.logs()['text']
        self.assertNotIn('private-token', text)
        self.assertNotIn('private-bark-key', text)
        self.assertEqual(text.count('[REDACTED]'), 2)

    def test_logs_redact_webhook_url_query_path_and_header_values(self):
        from bridge.features.notifications.channels import save_settings
        save_settings(self.directory, {'webhookUrl': 'https://receiver.example/private-path?signature=private-query',
            'webhookHeaders': {'Authorization': 'Bearer private-header'}})
        (self.directory/'gateway.log').write_text(
            'https://receiver.example/private-path?signature=private-query\n'
            '/private-path signature=private-query Bearer private-header\n')
        text = self.desktop.logs()['text']
        for secret in ('private-path', 'private-query', 'private-header'):
            self.assertNotIn(secret, text)

    def test_feishu_signature_secret_is_masked_in_snapshot_and_logs(self):
        from bridge.features.notifications.channels import save_settings, WebhookDeliveryError
        save_settings(self.directory, {'webhookUrl': 'https://open.feishu.cn/open-apis/bot/v2/hook/private',
            'webhookSignEnabled': True, 'webhookSignSecret': 'private-sign-secret'})
        visible = self.desktop.snapshot()['notifications']
        self.assertEqual(visible['webhookSignSecret'], '')
        self.assertTrue(visible['hasWebhookSignSecret'])
        self.assertEqual(visible['webhookResolvedProvider'], 'feishu')
        (self.directory/'gateway.log').write_text('private-sign-secret\n')
        self.assertNotIn('private-sign-secret', self.desktop.logs()['text'])
        with patch('bridge.app.desktop.publish_webhook', side_effect=WebhookDeliveryError('飞书未接受通知（19021：签名或时间无效）')):
            with self.assertRaisesRegex(ValueError, '19021'):
                self.desktop.test_notification({'channel': 'webhook'})

    def test_webhook_url_reveal_requires_explicit_private_credentials_request(self):
        from bridge.features.notifications.channels import save_settings
        url = 'https://discord.com/api/webhooks/123/private-token'
        save_settings(self.directory, {'webhookUrl': url})
        self.assertEqual(self.desktop.read_credentials({'channel': 'webhook'}), {'webhookUrl': url})
        self.assertNotIn('webhookUrl', self.desktop.read_credentials({}))
        self.assertEqual(self.desktop.snapshot()['notifications']['webhookUrl'], '')

    def test_named_webhook_desktop_snapshot_test_reveal_and_log_redaction(self):
        value = self.desktop.webhook_endpoint({'action': 'upsert', 'webhookName': '机器人',
            'webhookEnabled': True, 'webhookUrl': 'https://open.feishu.cn/open-apis/bot/v2/hook/private-path',
            'webhookSignEnabled': True, 'webhookSignSecret': 'private-sign',
            'webhookHeaders': {'Authorization': 'Bearer private-header'}})
        webhook_id = value['selectedWebhookId']
        visible = self.desktop.snapshot()['notifications']
        self.assertEqual(visible['webhookEndpoints'][0]['webhookId'], webhook_id)
        self.assertNotIn('private-path', str(visible))
        self.assertNotIn('private-sign', str(visible))
        self.assertEqual(self.desktop.read_credentials({'channel': 'webhook', 'webhookId': webhook_id}),
                         {'webhookUrl': 'https://open.feishu.cn/open-apis/bot/v2/hook/private-path'})
        with patch('bridge.app.desktop.publish_webhook') as sender:
            self.desktop.test_notification({'channel': 'webhook', 'webhookId': webhook_id})
            self.assertEqual(sender.call_args.args[0]['webhookUrl'],
                             'https://open.feishu.cn/open-apis/bot/v2/hook/private-path')
        (self.directory/'gateway.log').write_text('private-path private-sign private-header')
        text = self.desktop.logs()['text']
        for secret in ('private-path', 'private-sign', 'private-header'):
            self.assertNotIn(secret, text)
        self.desktop.webhook_endpoint({'action': 'delete', 'webhookId': webhook_id})
        self.assertEqual(self.desktop.snapshot()['notifications']['webhookEndpoints'], [])

    def test_running_network_settings_cannot_disconnect_phone(self):
        value = self.value()
        self.desktop.save(value)
        self.desktop.status = lambda: {'running': True, 'portOccupied': False, 'supportsNotifications': True}
        value['preferences']['port'] = 9999
        with self.assertRaisesRegex(ValueError, '先停止'): self.desktop.save(value)
        self.assertEqual(self.desktop.preferences()['port'], 8787)

    def test_validation_does_not_partially_change_gateway_config(self):
        value = self.value();before = self.desktop.config()
        for modify in [lambda v: v['preferences'].update(port=0), lambda v: v['preferences'].update(autoStart=1),
                       lambda v: v['preferences'].update(codexBin='bad\x00path')]:
            invalid = copy.deepcopy(value);modify(invalid)
            with self.assertRaises(ValueError): self.desktop.save(invalid)
            self.assertEqual(self.desktop.config(), before)

    def test_arguments_are_preserved_as_separate_values(self):
        value = self.value();value['preferences'].update(ipcPath='pipe with spaces', codexBin='/path with spaces/codex', tunnel=False)
        self.desktop.save(value)
        argv = self.desktop.argv()
        self.assertEqual(argv[argv.index('--port')+1], '8787')
        self.assertEqual(argv[argv.index('--codex-bin')+1], '/path with spaces/codex')
        self.assertNotIn('--tunnel', argv)
        self.assertNotIn('--lan', argv)

    def test_running_gateway_is_adopted_without_duplicate_spawn(self):
        self.desktop.status = lambda: {'running': True}
        with patch('subprocess.Popen') as spawn:
            self.assertFalse(self.desktop.start()['started'])
            self.assertFalse(spawn.called)

    def test_start_reports_occupied_port_with_lan_disabled(self):
        with socket.socket() as listener:
            listener.bind(('127.0.0.1', 0))
            listener.listen()
            (self.directory/'desktop.json').write_text(json.dumps({
                'codexHome': str(self.directory),
                'port': listener.getsockname()[1],
                'lan': False,
            }), encoding='utf-8')
            with patch.object(self.desktop, 'status', return_value={'running': False}), patch('subprocess.Popen') as spawn:
                with self.assertRaises(FieldError) as raised:
                    self.desktop.start()
                self.assertEqual(raised.exception.validation['field'], 'port')
                spawn.assert_not_called()
