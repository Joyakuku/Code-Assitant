"""Local diagnostics and maintenance. Never imported by the mobile RPC surface."""
from __future__ import annotations
from dataclasses import dataclass
import re
import sys
import time

from bridge.app.lifecycle import read_record
from bridge.features.auth.auth import session_file_lock
from bridge.features.releases import launcher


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


def snapshot(manager):
    if not manager.record.exists():
        return Status('未发现运行实例', '如已配置套接字激活，设备请求仍可唤醒网关。')
    status = Status('无法核验实例', '请在本机运行 manage.py status 检查控制记录与健康端口。')
    try:
        info = manager.inspect()
        if info['trial']:
            return Status('正在验收新版本', '请等待电脑端确认，勿重复切换。')
        version = info.get('version', '')
        if not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', version):
            version = '未知'
        mode = '按需唤醒' if info['socketActivation'] else '用户服务' if info['systemd'] else '独立进程'
        count = info.get('enabledCount')
        if type(count) is not int or count < 0:
            count = None
        status = Status('网关运行中', '私网映射尚未核验', info['instance'], version, mode, entries=count)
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
        return Status('网关运行中', 'Serve 映射已核验，设备在线状态未知', info['instance'],
                      version, mode, origin, int(time.time()), count)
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
