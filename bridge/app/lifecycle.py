"""Cooperative local shutdown; never signal a PID that may have been reused."""
import json
import os
import re
import shutil
import sys
import tempfile
import secrets
import threading
import time
from contextlib import nullcontext
from pathlib import Path


def read_record(path):
    try:
        return json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return None


def _remove_owned(path, record):
    for attempt in range(5):
        if read_record(path) != record:
            return
        try:
            path.unlink(missing_ok=True)
            return
        except FileNotFoundError:
            return
        except PermissionError:
            if attempt == 4:
                # Shutdown must not fail because a scanner or reader briefly
                # holds the control record. A stale record cannot claim a live
                # owner without the matching health and control checks.
                return
            time.sleep(.05)


def _control_wait(directory, fallback, *, stop=None, response=None):
    if sys.platform == 'linux':
        from bridge.platforms.linux.directory_events import directory_wait
        if stop is not None:
            stop_name = os.fsencode(stop.name)
            return directory_wait([(directory, lambda name: name.endswith(b'.request')),
                                   (stop.parent, lambda name: name == stop_name)], fallback, cancellable=True)
        expected = os.fsencode(response.name)
        return directory_wait([(directory, lambda name: name == expected)], fallback)
    if sys.platform == 'darwin':
        from bridge.platforms.macos.directory_events import directory_wait
        return directory_wait(directory, fallback)
    return nullcontext(fallback)


class GatewayControl:
    def __init__(self, data_dir):
        self.path = Path(data_dir) / 'gateway-control.json'
        self.request_path = Path(data_dir) / 'gateway.stop'
        self.record = {'pid': os.getpid(), 'token': secrets.token_hex(32)}
        self.closed = threading.Event()
        self.worker = None
        self._wake = None

    def start(self, shutdown, pairing=None, instance_id=None, auth=None, account=None, notifications=None, accounts=None, harness=None, desktop_sessions=None, cli_access=None, restart_impact=None, upgrade=None):
        from bridge.features.accounts.account import AccountError
        self.pairing_dir = Path(tempfile.mkdtemp(prefix=".pairing-", dir=self.path.parent))
        self.record.update(restartImpact=restart_impact is not None, pairingDir=self.pairing_dir.name, instanceId=instance_id, deviceManagement=auth is not None,
                           desktopSessionsManagement=desktop_sessions is not None, harnessManagement=harness is not None, accountsManagement=accounts is not None, accountManagement=account is not None, cliAccessManagement=cli_access is not None, notificationManagement=notifications is not None)
        if upgrade is not None:
            self.record["managedUpgrade"] = 1
        self.request_path.unlink(missing_ok=True)
        private_json(self.path, self.record)
        def watch_requests(wait):
            while not self.closed.is_set():
                if read_record(self.request_path) == self.record:
                    shutdown()
                    return
                if self.record.get("instanceId") or auth or pairing:
                    for request in self.pairing_dir.glob('*.request'):
                        value = read_record(request)
                        request.unlink(missing_ok=True)
                        if not isinstance(value, dict) or value.get('control') != self.record:
                            continue
                        payload = value.get('payload', {})
                        if not isinstance(payload, dict):
                            continue
                        action = payload.get('action')
                        if upgrade and isinstance(action, str) and action.startswith('upgrade-'):
                            try:
                                result = upgrade.control(payload)
                            except Exception as exc:
                                message = str(exc) if isinstance(exc, ValueError) else '无法确认网关状态，已取消切换'
                                private_json(request.with_suffix('.response'), {'ok': False, 'error': message})
                                continue
                            private_json(request.with_suffix('.response'), {'ok': True, 'result': result})
                            if action in ('upgrade-stop', 'upgrade-abort'):
                                shutdown()
                                return
                            continue
                        if upgrade and upgrade.trial and action != 'status':
                            private_json(request.with_suffix('.response'), {'ok': False, 'error': '网关仍在启动自检'})
                            continue
                        if action in ('account', 'accounts', 'harness', 'desktop-sessions', 'cli-access') and (account or accounts or harness or desktop_sessions or cli_access):
                            if upgrade and not upgrade.acquire():
                                private_json(request.with_suffix('.response'), {'ok': False, 'error': '网关正在切换版本'})
                                continue
                            def account_request(request=request, value=value):
                                try:
                                    handler = {'accounts': accounts, 'account': account, 'harness': harness, 'desktop-sessions': desktop_sessions, 'cli-access': cli_access}[value['payload']['action']]
                                    if handler is None:
                                        raise ValueError('请更新网关')
                                    result = {'ok': True, 'result': handler(value['payload'].get('value', {}))}
                                except (AccountError, PermissionError, ValueError) as exc:
                                    result = {'ok': False, 'error': str(exc)}
                                except Exception:
                                    result = {'ok': False, 'error': '本地操作未完成，请检查运行状态后重试'}
                                finally:
                                    if upgrade:
                                        upgrade.release()
                                if not self.closed.is_set():
                                    try:
                                        private_json(request.with_suffix('.response'), result)
                                    except OSError:
                                        pass
                            threading.Thread(target=account_request, daemon=True).start()
                            continue
                        try:
                            payload = value.get('payload', {})
                            if payload.get('action') == 'restart-for-settings' and restart_impact:
                                if payload.get('instanceId') != self.record['instanceId'] or restart_impact() != payload.get('impact'):
                                    raise ValueError('网关或运行任务已变化，请重新保存')
                                private_json(request.with_suffix('.response'), {'ok': True, 'result': {}})
                                shutdown()
                                return
                            if payload.get('action') == 'restart-impact' and restart_impact:
                                result = {'ok': True, 'result': restart_impact()}
                            elif payload.get('action') == 'devices' and auth:
                                result = {'ok': True, 'result': auth.manage(payload.get('value', {}))}
                            elif payload.get('action') == 'notification-watches' and notifications:
                                result = {'ok': True, 'result': notifications(payload.get('value', {}))}
                            elif payload == {'action': 'status'}:
                                result = {'ok': True, 'result': {'instanceId': self.record['instanceId']}}
                            else:
                                raise ValueError('不支持此控制操作')
                        except (ValueError, TypeError, OSError) as exc:
                            result = {'ok': False, 'error': str(exc)}
                        private_json(request.with_suffix('.response'), result)
                wait(getattr(wait, 'rescan_interval', .2))

        def watch():
            with _control_wait(self.pairing_dir, self.closed.wait, stop=self.request_path) as wait:
                self._wake = getattr(wait, 'wake', None)
                watch_requests(wait)
        self.worker = threading.Thread(target=watch, daemon=True)
        self.worker.start()

    def stop_accepting(self):
        if self.closed.is_set():
            return
        self.closed.set()
        if self._wake:
            self._wake()
        if self.worker:
            self.worker.join(timeout=2)
        if hasattr(self, "pairing_dir"):
            shutil.rmtree(self.pairing_dir, ignore_errors=True)

    def close(self):
        self.stop_accepting()
        # Removing the control record acknowledges shutdown. Finish request
        # cleanup first so a new instance cannot race the old owner's cleanup.
        for path in (self.request_path, self.path):
            _remove_owned(path, self.record)


def request_stop(data_dir, timeout=15, *, expected=None):
    path = Path(data_dir) / 'gateway-control.json'
    record = read_record(path)
    if not isinstance(record, dict) or not isinstance(record.get('pid'), int) or not record.get('token'):
        raise RuntimeError('No gateway control record; use Ctrl+C in its terminal if it is running.')
    if expected is not None and expected != record:
        raise ValueError('网关实例已变化，请重试')
    request = path.with_name('gateway.stop')
    private_json(request, record)
    deadline = time.monotonic() + timeout
    acknowledged = False
    try:
        while time.monotonic() < deadline:
            if read_record(path) != record:
                acknowledged = True
                return
            time.sleep(.1)
        raise RuntimeError('Gateway did not acknowledge shutdown; the record may be stale. No process was killed.')
    finally:
        # The owner cleans an accepted request. Competing deletion can fail on
        # Windows after shutdown has already succeeded.
        if not acknowledged and read_record(request) == record:
            request.unlink(missing_ok=True)


def private_json(path, value):
    if os.name == 'nt':
        from bridge.platforms.windows.local_service import write_private
        write_private(path, json.dumps(value).encode('utf-8'))
        return
    descriptor, name = tempfile.mkstemp(prefix=path.name + '.', suffix='.tmp', dir=path.parent)
    temporary = Path(name)
    try:
        with os.fdopen(descriptor, 'w', encoding='utf-8') as stream:
            json.dump(value, stream)
            stream.flush()
            os.fsync(stream.fileno())
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def request_pairing(data_dir, payload, timeout=5, *, expected=None):
    path = Path(data_dir) / 'gateway-control.json'
    record = read_record(path)
    if expected is not None and record != expected:
        raise ValueError('本机实例已变化，未执行操作')
    name = record.get('pairingDir', '') if isinstance(record, dict) else ''
    if not re.fullmatch(r'\.pairing-[a-zA-Z0-9_-]+', name):
        raise ValueError('请重新启动网关以启用扫码登录')
    directory = path.parent / name
    if not directory.is_dir() or directory.is_symlink():
        raise ValueError('网关已停止')
    identifier = secrets.token_hex(16)
    request = directory / (identifier + '.request')
    response = request.with_suffix('.response')
    with _control_wait(directory, time.sleep, response=response) as wait:
        try:
            private_json(request, {'control': record, 'payload': payload})
            deadline = time.monotonic() + timeout
            while (remaining := deadline - time.monotonic()) > 0:
                if read_record(path) != record:
                    if payload.get('action') in ('restart-for-settings', 'upgrade-stop', 'upgrade-abort') and not path.exists():
                        return {}
                    raise ValueError('网关已停止')
                result = read_record(response)
                if isinstance(result, dict):
                    if not result.get('ok'):
                        raise ValueError(result.get('error', '扫码登录操作失败'))
                    return result['result']
                wait(min(.05, remaining))
            raise ValueError('扫码登录操作超时，请重试')
        finally:
            request.unlink(missing_ok=True)
            response.unlink(missing_ok=True)
