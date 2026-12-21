"""Local desktop controller. No management API is exposed to the network."""
import errno
import http.client
import json
import os
import socket
import subprocess
import sys
import threading
import time
from contextlib import closing
from pathlib import Path
from urllib.parse import urlsplit, parse_qsl

from bridge.resources import native_gateway_command, project_root

from bridge.features.auth.auth import Auth, session_file_lock
from bridge.app.lifecycle import read_record, request_stop, request_pairing
from bridge.features.notifications.channels import Notifications, read_json, read_status_json, write_json, settings, save_settings, save_webhook_endpoint, webhook_config, publish, publish_bark, publish_pushplus, publish_webhook, visible_webhook, WebhookDeliveryError, resolved_webhook_provider
from bridge.api.validation import FieldError


class Desktop:
    def __init__(self, data_dir):
        self.data_dir = Path(data_dir).expanduser().resolve()
        self.data_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.config_path = self.data_dir/'config.json'
        self.local_bridge = None
        self.local_sessions = None
        self.starting_until = 0
        self.watch_hosts = None

    def close_local(self, check_busy=False):
        if self.local_bridge:
            accounts = self.local_bridge.accounts
            if check_busy:
                accounts.assert_editable()
                if accounts.thread and accounts.thread.is_alive():
                    raise ValueError('请等待账号操作完成后再启动网关')
            # Finish in-flight account reads before transferring ownership.
            with self.local_bridge.account.lock:
                if self.local_sessions:
                    self.local_sessions.close()
                self.local_bridge.close()
            self.local_bridge = self.local_sessions = None

    def local_services(self):
        if time.monotonic() < self.starting_until:
            raise ValueError('网关正在启动，请稍后重试')
        if self.local_bridge is None:
            from bridge.app.service import Bridge
            from bridge.clients.manager import DesktopSessions, read_client_settings, settings_path
            from bridge.clients.discovery import discover_clients, inventory_current
            p = self.preferences()
            saved = read_client_settings(settings_path(self.data_dir/'desktop-sessions')) or {}
            inputs = {**p, **{key: value for key, value in saved.items()
                               if key.endswith(('Home', 'Application', 'Applications'))}}
            if saved.get('discoveryPreferences', {}).get('desktopExecutable'):
                inputs['desktopExecutable'] = saved['discoveryPreferences']['desktopExecutable']
            discovered = saved['discovered'] if inventory_current(saved, inputs) else discover_clients(inputs)
            runtime = p.get('codexBin')
            self.local_bridge = Bridge(Path(p['codexHome']).expanduser(), self.data_dir,
                                       ipc_path=p.get('ipcPath') or None, codex_bin=runtime or None,
                                       desktop_account_events=True)
            if not runtime:
                reader = self.local_bridge.catalog_reader
                current = reader.executable
                # The selected installation wins over a default-path discovery;
                # follow_runtime still preserves explicit and live App sources.
                reader.follow_runtime(current, discovered['codex'].get('runtime'))
            self.local_sessions = DesktopSessions(self.data_dir, self.local_bridge)
        return self.local_bridge, self.local_sessions

    def local_control(self, action, capability, value):
        record = read_record(self.data_dir/'gateway-control.json')
        if record:
            if not self.status()['running']:
                raise ValueError('网关状态暂不可用，请稍后刷新')
            if not record.get(capability):
                raise ValueError('请重新启动网关以启用客户端管理')
            self.close_local(check_busy=True)
            self.starting_until = 0
            # Claude's normal exit can spend 75 seconds saving after menu dispatch.
            return request_pairing(self.data_dir, {'action': action, 'value': value}, timeout=140)
        bridge, sessions = self.local_services()
        if action == 'desktop-sessions':
            return sessions.control(value)
        if action == 'cli-access':
            return bridge.cli_access_control(value)
        return bridge.accounts_control(value) if action == 'accounts' else bridge.accounts.account(value)

    def config(self):
        return {'auth': {'mode': 'tailscale'}, 'origins': []}

    def preferences(self):
        defaults = {'autoStart': False, 'port': 8787, 'codexHome': os.environ.get('CODEX_HOME', str(Path.home()/'.codex')),
                    'ipcPath': '', 'codexBin': ''}
        saved = read_json(self.data_dir/'desktop.json', {})
        return {key: saved.get(key, value) for key, value in defaults.items()}

    def status(self, *, require_listener=False):
        preferences = self.preferences()
        connected, supports, instance = False, False, None
        try:
            connection = http.client.HTTPConnection('127.0.0.1', preferences['port'], timeout=1)
            try:
                connection.request('GET', '/api/health')
                response = connection.getresponse()
                payload = json.loads(response.read(65536))
                connected = response.status == 200 and payload.get('service') == 'codex-mobile-bridge'
                supports = bool(payload.get('notifications'))
                instance = payload.get('instanceId')
            finally:
                connection.close()
        except (OSError, ValueError, http.client.HTTPException):
            pass
        record = read_record(self.data_dir/'gateway-control.json')
        managed = connected and bool(record) and (not record.get('instanceId') or record['instanceId'] == instance)
        if not require_listener and not managed and record and record.get('instanceId'):
            # Verify a possibly shadowed listener through authenticated local IPC.
            try:
                reply = request_pairing(self.data_dir, {'action': 'status'}, timeout=1)
                if reply == {'instanceId': record['instanceId']} and read_record(self.data_dir/'gateway-control.json') == record:
                    managed = True
                    instance = record['instanceId']
                    supports = bool(record.get('notificationManagement'))
            except (OSError, ValueError):
                pass
        return {'running': managed, 'portOccupied': connected and not managed, 'supportsNotifications': supports,
                'pid': record.get('pid') if managed else None, 'instanceId': instance if managed else None}

    def snapshot(self):
        config = self.config()
        preferences = self.preferences()
        runtime = self.status()
        from bridge.api.tailnet import local_origin
        try:
            urls = [local_origin() + '/'] if runtime['running'] else []
        except (OSError, ValueError, KeyError, subprocess.SubprocessError):
            urls = []
        notifications = settings(self.data_dir)
        return {'preferences': preferences, 'auth': config['auth'], 'origins': config['origins'],
                'notifications': {**notifications, 'token': '', 'hasToken': bool(notifications['token']),
                                  'barkKey': '', 'hasBarkKey': bool(notifications['barkKey']),
                                  'pushplusToken': '', 'hasPushplusToken': bool(notifications['pushplusToken']),
                                  **visible_webhook(notifications)},
                'notificationUrls': urls,
                'securityNotificationStatus': read_status_json(self.data_dir/'security-notifications.json', {}),
                'addressNotificationStatus': read_status_json(self.data_dir/'address-notifications.json', {}),
                'notificationStatus': read_status_json(self.data_dir/'notification-status.json', {}),
                'dataDir': str(self.data_dir), 'runtime': runtime, 'urls': urls}

    def snapshot_stream(self, source, output):
        from concurrent.futures import ThreadPoolExecutor

        output_lock = threading.Lock()
        readers = {
            'snapshot': self.snapshot,
            'devices': lambda: self.devices({'action': 'list'}, live_only=True),
        }

        def publish(action, result):
            line = json.dumps({'action': action, **result}, ensure_ascii=False)
            with output_lock:
                print(line, file=output, flush=True)

        def read(action):
            try:
                result = {'ok': True, 'result': readers[action]()}
            except Exception as exc:
                result = {'ok': False, 'error': str(exc), 'validation': getattr(exc, 'validation', None)}
            publish(action, result)

        # Port and process changes must remain visible while the device request waits on the gateway.
        with ThreadPoolExecutor(max_workers=1) as devices:
            for line in source:
                try:
                    value = json.loads(line)
                    action = value.get('action') if isinstance(value, dict) else None
                    if not isinstance(action, str) or action not in readers or value != {'action': action}:
                        raise ValueError('不支持的状态查询')
                except ValueError as exc:
                    publish(None, {'ok': False, 'error': str(exc)})
                    continue
                if action == 'devices':
                    devices.submit(read, action)
                else:
                    read(action)

    def save(self, value):
        with session_file_lock(self.data_dir/'desktop.json'):
            return self._save(value)

    def _save(self, value):
        old_preferences = self.preferences()
        preferences = {**old_preferences, **{k: v for k, v in value['preferences'].items()
                                            if k in ('port', 'autoStart', 'codexHome', 'ipcPath', 'codexBin')}}
        port = preferences['port']
        if not isinstance(port, int) or isinstance(port, bool) or not 1 <= port <= 65535:
            raise FieldError('端口必须为 1–65535', 'port')
        if not isinstance(preferences['autoStart'], bool):
            raise ValueError('启动开关格式不正确')
        for key in ('codexHome', 'codexBin', 'ipcPath'):
            if not isinstance(preferences[key], str) or '\x00' in preferences[key] or len(preferences[key]) > 4096:
                raise FieldError('路径格式不正确', {'codexHome': 'codex-home', 'codexBin': 'codex-bin', 'ipcPath': 'ipc-path'}[key])
        if not Path(preferences['codexHome']).expanduser().is_dir():
            raise FieldError('Codex 数据目录不存在', 'codex-home')
        if self.status()['running'] and any(preferences[k] != old_preferences[k] for k in preferences if k != 'autoStart'):
            raise ValueError('请先停止网关再更改网络或运行路径，以免正在使用的地址失效')
        if 'notifications' in value:
            save_settings(self.data_dir, value['notifications'])
        write_json(self.data_dir/'desktop.json', preferences)
        return self.snapshot()

    def argv(self):
        p = self.preferences()
        args = ['--config', str(self.config_path), '--port', str(p['port']), '--codex-home', str(Path(p['codexHome']).expanduser())]
        for flag, key in [('--ipc-path', 'ipcPath'), ('--codex-bin', 'codexBin')]:
            if p[key]:
                args.extend([flag, p[key]])
        return args

    def check_startup(self, preferences):
        if not Path(preferences['codexHome']).expanduser().is_dir():
            raise ValueError('请先选择存在的 Codex 数据目录')

    def start(self, value=None, *, wait_ready=False):
        state = self.status()
        if state['running']:
            if wait_ready:
                raise ValueError('网关实例已变化，请重试')
            return {'started': False, 'message': '已连接正在运行的网关'}
        self.close_local(check_busy=True)
        preferences = self.preferences()
        self.check_startup(preferences)
        with socket.socket() as probe:
            if os.name != 'nt':
                probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            try:
                probe.bind(('127.0.0.1', preferences['port']))
            except OSError as exc:
                if exc.errno == errno.EADDRINUSE or getattr(exc, 'winerror', None) == 10048:
                    raise FieldError('端口已被占用，请更换监听端口后重试', 'port') from exc
                raise ValueError('无法监听本机健康检查端口') from exc
        command = native_gateway_command(project_root())
        if command:
            command.extend(self.argv())
        else:
            command = [sys.executable]
            if not getattr(sys, 'frozen', False):
                command.extend(['-B', str(project_root()/'desktop.py')])
            command.extend(['serve', '--data-dir', str(self.data_dir)])
        kwargs = {'creationflags': subprocess.CREATE_NO_WINDOW | subprocess.CREATE_NEW_PROCESS_GROUP} if os.name == 'nt' else {'start_new_session': True}
        # Frozen children run as independent applications, not multiprocessing workers.
        environment = {**os.environ, 'PYINSTALLER_RESET_ENVIRONMENT': '1'}
        with (self.data_dir/'gateway.log').open('ab') as log:
            process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=log, stderr=log, env=environment, **kwargs)
        self.starting_until = time.monotonic() + 30
        if wait_ready:
            deadline = time.monotonic() + 20
            while process.poll() is None and time.monotonic() < deadline:
                status = self.status(require_listener=True)
                if status['running'] and status['pid'] == process.pid:
                    threading.Thread(target=process.wait, daemon=True).start()
                    return {'started': True, 'pid': process.pid}
                time.sleep(.1)
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=5)
            self.starting_until = 0
            raise ValueError('网关未能在新配置上启动，请查看网关日志')
        return {'started': True, 'pid': process.pid, 'message': '正在启动网关'}

    def stop(self, expected=None):
        record = read_record(self.data_dir/'gateway-control.json') or {}
        if record.get('accountsManagement'):
            state = request_pairing(self.data_dir, {'action': 'accounts', 'value': {'action': 'list'}}, timeout=5)
            if state.get('switch', {}).get('phase') in ('preparing', 'stopping', 'applying', 'starting', 'verifying', 'restoring'):
                raise ValueError('请等待账号切换完成后再停止网关')
        if expected is None:
            request_stop(self.data_dir)
        else:
            request_stop(self.data_dir, expected=expected)
        self.starting_until = 0
        return {'message': '网关已停止'}

    def accounts(self, value):
        return self.local_control('accounts', 'accountsManagement', value)

    def cli_access(self, value):
        return self.local_control('cli-access', 'cliAccessManagement', value)

    def desktop_sessions(self, value):
        return self.local_control('desktop-sessions', 'desktopSessionsManagement', value)

    def harness(self, value):
        from bridge.clients.deepseek.legacy_gateway import configuration, detect, save
        record = read_record(self.data_dir/'gateway-control.json') or {}
        if self.status()['running']:
            if not record.get('harnessManagement'):
                raise ValueError('请重新启动网关以启用 Harness')
            return request_pairing(self.data_dir, {'action': 'harness', 'value': value}, timeout=80)
        if record:
            raise ValueError('网关状态暂不可用，请稍后刷新')
        action = value.get('action', 'status')
        if action == 'save':
            save(self.data_dir, value.get('config', {}))
        elif action not in ('status', 'detect'):
            raise ValueError('请先启动网关')
        result = {'state': 'stopped', 'running': False, 'config': configuration(self.data_dir), 'logs': []}
        if action == 'detect':
            result['detected'] = detect()
        return result

    def account(self, value):
        return self.local_control('account', 'accountManagement', value)

    def devices(self, value, *, live_only=False):
        if self.status()['running']:
            record = read_record(self.data_dir/'gateway-control.json') or {}
            if not record.get('deviceManagement'):
                raise ValueError('请重新启动网关以启用设备管理')
            return request_pairing(self.data_dir, {'action': 'devices', 'value': value})
        if live_only:
            return None
        if read_record(self.data_dir/'gateway-control.json'):
            raise ValueError('网关状态暂不可用，请稍后刷新设备列表')
        with closing(Auth(self.config()['auth'], self.data_dir)) as auth:
            return auth.manage(value)

    def notification_watches(self, value, *, preferences=None):
        if value.get('action') != 'list':
            record = read_record(self.data_dir/'gateway-control.json')
            if self.status()['running']:
                if not record or not record.get('notificationManagement'):
                    raise ValueError('请重新启动网关以管理会话通知')
                request_pairing(self.data_dir, {'action': 'notification-watches', 'value': value}, timeout=35)
            elif record:
                raise ValueError('网关状态暂不可用，请稍后刷新')
            else:
                Notifications(None, self.data_dir).control(value)
        rows = read_json(self.data_dir/'notification-watches.json', [])
        if not rows:
            return {'watches': rows}
        home = Path((preferences or self.preferences())['codexHome']).expanduser()
        store = None
        if any(row['host'] == 'local' for row in rows):
            from bridge.features.sessions.store import SessionStore, StoreUnavailable
            store = SessionStore(home)
        hosts = {}
        if any(row['host'] != 'local' for row in rows):
            if self.watch_hosts is None or self.watch_hosts.home != home:
                from bridge.clients.codex.remote import AppHosts
                self.watch_hosts = AppHosts(home)
            hosts = self.watch_hosts.hosts(cached=True)
        for row in rows:
            row['hostLabel'] = '此电脑' if row['host'] == 'local' else hosts.get(row['host'], {}).get('displayName') or hosts.get(row['host'], {}).get('alias') or row['host']
            if row['host'] == 'local':
                try:
                    meta = store.get(row['id'])
                    row.update(title=meta.get('name') or meta.get('title') or '未命名聊天', cwd=meta.get('cwd', ''))
                except (KeyError, StoreUnavailable):
                    pass
            row['notifyOnCompletion'] = bool(row.get('notifyOnCompletion'))
        return {'watches': rows}

    def test_notification(self, value=None):
        if (value or {}).get('channel') == 'address':
            from bridge.features.notifications.addresses import send_address
            from bridge.features.notifications.channels import channels
            config = settings(self.data_dir)
            snapshot = self.snapshot()
            urls = snapshot['notificationUrls']
            targets = channels(config)
            if not config['addressEnabled'] or not targets:
                raise ValueError('请先开启入口通知及至少一个通知通道，并保存配置。')
            if not urls:
                raise ValueError('请先启动私网网关并确认 Tailscale Serve 已就绪。')
            failed = []
            for channel in targets:
                try:
                    send_address(config, channel, urls, test=True)
                except Exception:
                    failed.append(channel)
            if failed:
                raise ValueError('部分通道发送失败：' + ', '.join(failed) + '；请在手机确认其他通道是否收到。')
            return {'message': '已向启用通道发送当前入口，请在手机确认是否收到。'}
        channel = (value or {}).get('channel', 'ntfy')
        webhook_id = (value or {}).get('webhookId', 'legacy')
        if channel not in ('ntfy', 'bark', 'pushplus', 'webhook'):
            raise ValueError('未知通知通道')
        name = {'bark': 'Bark', 'ntfy': 'ntfy', 'pushplus': 'PushPlus', 'webhook': 'Webhook'}[channel]
        sender = {'bark': publish_bark, 'ntfy': publish, 'pushplus': publish_pushplus, 'webhook': publish_webhook}[channel]
        config = settings(self.data_dir)
        if channel == 'webhook':
            config = webhook_config(config, webhook_id)
        elif 'webhookId' in (value or {}):
            raise ValueError('Webhook 标识只适用于 Webhook 测试')
        try:
            sender(config, 'Codex 手机通知测试', f'收到这条消息表示 {name} 通道已连通。')
        except WebhookDeliveryError as error:
            raise ValueError(str(error)) from None
        except Exception:
            raise ValueError(f'{name} 测试失败，请检查服务地址、认证和网络') from None
        provider = resolved_webhook_provider(config) if channel == 'webhook' else 'generic'
        accepted = {'feishu': '飞书', 'dingtalk': '钉钉', 'discord': 'Discord', 'telegram': 'Telegram'}.get(provider, name) + ' 已接受测试通知'
        return {'message': f'{accepted}，请在手机确认是否收到'}

    def read_credentials(self, value):
        # Explicit private IPC only. Never include plaintext in polled snapshots.
        if isinstance(value, dict) and value.get('channel') == 'webhook':
            if set(value) - {'channel', 'webhookId'}:
                raise ValueError('Webhook 地址读取请求格式不正确')
            return {'webhookUrl': webhook_config(settings(self.data_dir), value.get('webhookId', 'legacy')).get('webhookUrl', '')}
        if value.get('id'):
            raise ValueError('不支持旧连接凭据')
        notification = settings(self.data_dir)
        return {key: notification[key] for key in ('token', 'barkKey', 'pushplusToken')}

    def webhook_endpoint(self, value):
        config, selected = save_webhook_endpoint(self.data_dir, value)
        return {**visible_webhook(config), 'selectedWebhookId': selected}

    def transfer_settings(self, value=None):
        from bridge.features.workspace.preferences import transfer_settings
        return transfer_settings(self.data_dir, value or None)

    def logs(self):
        # Reverse complete timestamped records, keeping traceback lines readable.
        import re
        paths = [('Gateway', self.data_dir/'gateway.log')]
        sections = []
        for label, path in paths:
            if not path.exists():
                continue
            with path.open('rb') as handle:
                offset = max(0, path.stat().st_size - 18000)
                handle.seek(offset)
                if offset:
                    handle.readline()
                text = handle.read().decode('utf-8', errors='replace')
            records = []
            for line in text.splitlines():
                continuation = line.startswith((' ', '\t', 'Traceback', 'During handling', 'The above')) or re.match(r'^[\w.]*(?:Error|Exception|Interrupt|Exit|Warning):', line)
                if not records or (line and not continuation):
                    records.append([line])
                else:
                    records[-1].append(line)
            sections.append({'name': label, 'text': '\n'.join('\n'.join(record) for record in reversed(records))})
        notifications = settings(self.data_dir)
        secrets = [notifications.get('token'), notifications.get('barkKey'), notifications.get('pushplusToken'),
                   notifications.get('webhookSignSecret')]
        for entry in [notifications, *notifications.get('webhookEndpoints', [])]:
            webhook = entry.get('webhookUrl') or ''
            parsed_webhook = urlsplit(webhook) if webhook else None
            secrets.append(webhook)
            if parsed_webhook:
                secrets.extend((parsed_webhook.path if parsed_webhook.path not in ('', '/') else '', parsed_webhook.query))
                secrets.extend(segment for segment in parsed_webhook.path.split('/') if len(segment) >= 8)
                secrets.extend(value for _, value in parse_qsl(parsed_webhook.query) if value)
            for header in (entry.get('webhookHeaders') or {}).values():
                secrets.extend((header, header.rsplit(' ', 1)[-1]))
            secrets.append(entry.get('webhookSignSecret'))
        for secret in sorted({value for value in secrets if isinstance(value, str) and value}, key=len, reverse=True):
            if secret:
                for section in sections:
                    section['text'] = section['text'].replace(secret, '[REDACTED]')
        return {'sections': sections, 'text': '\n\n'.join('--- '+s['name']+' ---\n'+s['text'] for s in sections)}
