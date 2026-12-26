"""Local diagnostics and maintenance. Never imported by the mobile RPC surface."""
from __future__ import annotations
from dataclasses import dataclass, replace
import json
import re
import subprocess
import sys
import time

from bridge.app.lifecycle import read_record, request_pairing
from bridge.features.auth.auth import session_file_lock
from bridge.features.releases import launcher


def network_report():
    """Run only on an explicit tray action. Never expose raw network details."""
    try:
        command = 'tailscale'
        options = {}
        if sys.platform == 'win32':
            from bridge.platforms.windows.auto_serve import cli
            command = cli()
            options['creationflags'] = subprocess.CREATE_NO_WINDOW
        output = subprocess.run([command, 'netcheck', '--format=json'], stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=12,
                                check=True, **options).stdout
        data = json.loads(output)
    except subprocess.TimeoutExpired:
        return '测试超时，请检查网络后再试。'
    except FileNotFoundError:
        return '未找到 Tailscale，请先安装。'
    except (ValueError, OSError, subprocess.SubprocessError, RecursionError):
        return '测试未完成，请检查 Tailscale 和网络。'
    # RegionLatency is a map of Go time.Duration values in nanoseconds.
    latency = data.get('RegionLatency') if isinstance(data, dict) else None
    samples = [n for n in latency.values() if type(n) is int and 0 < n <= 12_000_000_000] if isinstance(latency, dict) else []
    if not samples or type(data.get('UDP')) is not bool:
        return '未测到中继延迟，请检查网络后再试。'
    delay = max(1, round(min(samples) / 1_000_000))
    udp = 'UDP 可用' if data['UDP'] else 'UDP 未测通，直连可能受限'
    return f'中继最低延迟 {delay} ms · {udp}'


@dataclass(frozen=True)
class Status:
    label: str
    detail: str
    instance: str = ''
    version: str = '未知'
    mode: str = '未知'
    origin: str = ''
    checked: int = 0
    entries: int | None = None
    desktop: str = '状态未知'
    registered: bool | None = None
    watch_seconds: int = 0

    @property
    def can_register(self):
        return bool(self.instance and self.registered is False)

    @property
    def desktop_detail(self):
        if self.desktop in ('需退出 Codex', '需重新登记'):
            return self.desktop + ' · 启动入口指向其他网关'
        if self.registered is None:
            return self.desktop
        return self.desktop + (' · 已登记下次启动' if self.registered else ' · 未登记启动入口')


def _account_request(manager, info, value, timeout):
    record = read_record(manager.record)
    if (not isinstance(record, dict) or not record.get('accountsManagement') or not info.get('instance')
            or record.get('instanceId') != info['instance'] or info.get('trial')
            or info.get('desktopRegistration') is not True):
        raise ValueError('请检查本机网关版本和运行实例')
    result = request_pairing(manager.directory, {'action': 'accounts', 'value': value},
                             timeout=timeout, expected=record)
    if read_record(manager.record) != record or not isinstance(result, dict):
        raise ValueError('实例或回执已变化，请重新核对状态')
    return result


@dataclass(frozen=True)
class DshStatus:
    title: str = 'DeepSeek Harness'
    label: str = '状态未知'
    detail: str = '请确认网关正在运行，再检查连接。'


def dsh_status(manager, instance, *, refresh=False):
    """Use the local inventory only. Never scan, enable, launch or read sessions."""
    unknown = DshStatus()
    try:
        record = read_record(manager.record)
        if (not instance or not record or record.get('desktopSessionsManagement') is not True
                or record.get('instanceId') != instance):
            return unknown
        info = manager.inspect()
        if info.get('instance') != instance or info.get('trial'):
            return unknown
        # A forced refresh returns the previous inventory while a new one is pending.
        # Only request it once. Subsequent reads join the running check.
        deadline = time.monotonic() + 8
        value = {'action': 'clients', 'refresh': refresh}
        while True:
            result = request_pairing(manager.directory, {'action': 'desktop-sessions', 'value': value},
                                     timeout=3, expected=record)
            if (read_record(manager.record) != record or not isinstance(result, dict)
                    or 'refreshError' in result):
                return unknown
            if result.get('pending') is False:
                if result.get('gatewayRunning') is not True:
                    return unknown
                break
            if result.get('pending') is not True or time.monotonic() >= deadline:
                return unknown
            time.sleep(.4)
            value = {'action': 'clients'}
        rows = [row for row in result['clients'] if row.get('id') == 'deepseek']
        if len(rows) != 1:
            return unknown
        row = rows[0]
        web = row.get('webProfile') is True
        title = 'DSH Web' if web else 'DeepSeek Harness'
        if row.get('enabled') is False:
            if row.get('installed') is False:
                return DshStatus(title, '未发现', '请检查本机安装或原有的插件绑定。')
            return DshStatus(title, '未启用', '请先在电脑上启用对应的 DSH 接入。')
        if row.get('enabled') is not True or row.get('installed') is not True:
            return unknown
        if row.get('setupStatus') == 'restart-required':
            return DshStatus(title, '待重载', '请先保存工作，再在原客户端重载接入插件。')
        if row.get('setupStatus') == 'recovery-required':
            return DshStatus(title, '需恢复', '请检查原客户端的接入插件，确认任务状态后再恢复。')
        if row.get('setupStatus') == 'unconfigured':
            return DshStatus(title, '待设置', '请在原客户端完成首次设置后检查连接。')
        if row.get('connected') is True:
            return DshStatus(title, '已连接', '接入插件已连接，可在移动端查看会话。' if web
                             else '已连接本机接入，账号由原客户端管理。')
        if row.get('connected') is not False:
            return unknown
        if row.get('connectionState') in ('starting', 'connecting'):
            return DshStatus(title, '正在连接', '连接尚未完成，请稍后再检查。')
        return DshStatus(title, '未连接', '请检查原 DSH Web 实例和接入插件，再重试。' if web
                         else '请检查原客户端和已绑定的接入插件，再重试。')
    except Exception:
        # Control errors can contain profile names, paths and account information.
        return unknown


def desktop_status(manager, info, *, probe=False):
    return _desktop_status(manager, info, probe=probe)[:2]


def _desktop_status(manager, info, *, probe=False):
    if info.get('desktopRegistration') is not True:
        return '请升级电脑网关后检查', None, 0
    try:
        value = {'action': 'desktopLaunchStatus'}
        if probe:
            value['probe'] = True
        result = _account_request(manager, info, value, 12 if sys.platform == 'win32' else 5)
        if result.get('state') == 'disabled':
            return '未启用', None, 0
        if result.get('state') == 'connecting':
            return '正在连接', None, 0
        if result.get('state') == 'exitRequired':
            return '需退出 Codex', None, 0
        if result.get('state') == 'migrationPending':
            return '等待迁移', None, 0
        if result.get('state') == 'repairRequired' and result.get('registered') is False:
            return '需重新登记', False, 0
        label = {'connected': '已连接', 'disconnected': '未连接'}.get(result.get('state'))
        if label and type(result.get('registered')) is bool:
            seconds = result.get('watchSeconds', 0)
            if label != '未连接' or not result['registered'] or type(seconds) is not int or not 0 < seconds <= 300:
                seconds = 0
            return label, result['registered'], seconds
    except Exception:
        pass  # Never display account worker errors or allow actions on uncertain state.
    return '状态未知，请重新检查', None, 0


def register_desktop(manager, expected_instance=None):
    info = manager.inspect()
    if expected_instance is not None and info['instance'] != expected_instance:
        raise ValueError('网关实例已变化，请重新检查连接')
    desktop, registered = desktop_status(manager, info)
    if desktop == '需退出 Codex':
        raise ValueError('请保存工作并正常退出 Codex，再重新登记当前网关')
    if registered is None:
        raise ValueError('请检查本机网关版本及 Codex 接入是否启用')
    if not registered:
        result = _account_request(manager, info, {'action': 'registerDesktopLaunch', 'confirmed': True},
                                  300 if sys.platform == 'win32' else 140)
        if result.get('registered') is not True:
            raise ValueError('未确认启动入口，请重新检查连接')


def watch_snapshot(manager, previous, *, observed=None):
    """Refresh only the desktop during the countdown. Never extend Serve evidence."""
    try:
        info = manager.inspect()
        if (info['instance'] != previous.instance or info.get('trial') or
                previous.origin and (info.get('origin') != previous.origin or
                                     not 0 <= time.time() - previous.checked < 120)):
            return snapshot(manager) if observed is None else snapshot(manager, observed=observed)
        if observed is not None:
            observed.update(info)
        desktop, registered, seconds = _desktop_status(manager, info)
        if (read_record(manager.record) or {}).get('instanceId') != previous.instance:
            return Status('实例已变化', '请重新检查连接。')
        return replace(previous, desktop=desktop, registered=registered, watch_seconds=seconds)
    except Exception:
        return Status('无法核验实例', '请重新检查连接。')


def snapshot(manager, *, probe=False, observed=None):
    if not manager.record.exists():
        return Status('未发现运行实例', '如已配置套接字激活，设备请求仍可唤醒网关。')
    status = Status('无法核验实例', '请在本机运行 manage.py status 检查控制记录与健康端口。')
    try:
        info = manager.inspect()
        if info['trial']:
            return Status('正在验收新版本', '请等待电脑端确认，勿重复切换。')
        if observed is not None:
            observed.update(info)
        version = info.get('version', '')
        if not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', version):
            version = '未知'
        mode = '按需唤醒' if info['socketActivation'] else '用户服务' if info['systemd'] else '独立进程'
        if info.get('autoServe') and info.get('localOnly'):
            mode = '本机模式'
        count = info.get('enabledCount')
        if type(count) is not int or count < 0:
            count = None
        desktop, registered, watch_seconds = _desktop_status(manager, info, probe=probe)
        status = Status('网关运行中', info.get('serveDetail') or '私网映射尚未核验', info['instance'], version, mode,
                        entries=count, desktop=desktop, registered=registered, watch_seconds=watch_seconds)
        origin = info['origin']
        if not re.fullmatch(r'https://[a-zA-Z0-9.-]+[.]ts[.]net', origin):
            return status
        from bridge.api.tailnet import local_origin
        if local_origin() != origin:
            return status
        if sys.platform == 'win32':
            from bridge.platforms.windows.gateway_serve import check_mapping
            check_mapping(origin, info['servePort'])
        else:
            from bridge.platforms.posix.gateway_serve import check_mapping
            check_mapping(origin, manager.directory / 'serve.sock')
        record = read_record(manager.record) or {}
        if record.get('instanceId') != info['instance']:
            return Status('实例已变化', '请重新检查连接。')
        return replace(status, detail='Serve 映射已核验，设备在线状态未知',
                       origin=origin, checked=int(time.time()))
    except Exception:
        # Raw subprocess errors can contain paths, account names and addresses.
        return status


def lifecycle(manager, action, confirm, service=None):
    """Serialize preview and final admission with upgrade/recovery. No deferred retry."""
    if action not in ('start', 'stop', 'restart'):
        raise ValueError('不支持的网关操作')
    with session_file_lock(manager.file):
        state = manager.state()
        if state.get('pending') or state.get('activation'):
            raise ValueError('请先核对上次版本切换')
        if action != 'stop':
            if not state.get('current'):
                raise ValueError('请用原启动命令启动源码版，或先完成托管迁移')
            launcher.checked_root(manager.base, state['current'])
        if action == 'start':
            if manager.record.exists():
                raise ValueError('已有实例记录，请先核对')
            confirm('按已登记配置启动网关', action)
            if state != manager.state() or manager.record.exists():
                raise ValueError('实例或配置已变化')
            if state.get('service'):
                from bridge.platforms.linux.gateway_service import UserService
                manager.service = UserService(state['service'])
            if sys.platform == 'win32':
                from bridge.platforms.windows.gateway_serve import require_paused
                require_paused()
        else:
            info = manager.preflight(state, service)
            if info['socketActivation'] and action == 'stop':
                raise ValueError('按需唤醒仍有效。请在本机停用对应 socket 单元后再核验，不会自动修改登录策略')
            confirm('当前无阻塞任务，将断开移动端连接并' + ('重启' if action == 'restart' else '停止'), action)
            if manager.state() != state or manager.preflight(state, service) != info:
                raise ValueError('实例或运行配置已变化')
            manager._stop(info)
            if action == 'stop':
                return
        manager._start(state)
        manager._verify(state)
        manager._resume_windows(state)
