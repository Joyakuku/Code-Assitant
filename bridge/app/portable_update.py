"""Local Windows tray update transaction. No request handler dispatches this."""
import json
from pathlib import Path
import re
import time

from bridge.app.lifecycle import private_json, read_record, request_pairing
from bridge.features.releases import portable


class Deferred(Exception):
    pass


def active_app(directory, root, *, pending=False):
    """Only redirect the original shortcut into its own private update directory."""
    record = read_record(directory/('portable-pending.json' if pending else 'portable-current.json'))
    if not isinstance(record, dict):
        return root, root
    name = record.get('folder')
    if not isinstance(name, str) or not re.fullmatch(r'windows-v[0-9]+\.[0-9]+\.[0-9]+-[a-f0-9]{12}', name):
        return root, root
    target = directory/name
    launcher = Path(record.get('launcher') or '')
    if (root not in (launcher, target) or not launcher.is_absolute() or not (target/'Code-Assitant.exe').is_file()
            or (target/'Code-Assitant.exe').resolve() != target/'Code-Assitant.exe'):
        return root, root
    return target, launcher


def pending_app(manager, launcher, current, check, start):
    """Activate a fully staged update only on a clean launch, never by a timer."""
    data = manager.directory
    pending = data/'portable-pending.json'
    if not pending.exists() or manager.record.exists() or (data/'gateway.pid').exists():
        return current
    record = read_record(pending)
    target, _ = active_app(data, launcher, pending=True)
    if target == launcher or not record or record.get('source') != str(current):
        return current
    try:
        check(target)
        if manager.record.exists() or (data/'gateway.pid').exists() or record != read_record(pending):
            return current
        start(manager, target)
    except Exception:
        if manager.record.exists() or (data/'gateway.pid').exists():
            raise
        if record == read_record(pending):
            pending.unlink(missing_ok=True)
        return current
    info, _ = owner(manager, target)
    if info['gateway'] != record['gateway'] or info['version'] != record['version']:
        raise ValueError('新版网关身份或版本不符')
    private_json(data/'portable-current.json', {'folder': target.name, 'launcher': str(launcher)})
    pending.unlink(missing_ok=True)
    return target


def owner(manager, root, instance=None):
    info = manager.inspect()
    record = read_record(manager.record)
    if (not record or not info.get('autoServe') or info['trial'] or
            info['instance'] != record['instanceId'] or Path(info['root']).resolve() != root/'gateway' or
            instance is not None and info['instance'] != instance):
        raise Deferred('网关实例已变化，请重新检查。')
    return info, record


def install(manager, root, instance, progress, check, start, launch):
    if not instance:
        raise Deferred('请先检查本机网关状态。')
    info, record = owner(manager, root, instance)
    current = json.loads((root/'gateway/gateway-version.json').read_bytes())['tag']
    if current != info['version']:
        raise Deferred('当前网关与托盘版本不一致。')
    data = manager.directory
    active, launcher = active_app(data, root)
    pending, _ = active_app(data, launcher, pending=True)
    if pending != launcher and (read_record(data/'portable-pending.json') or {}).get('source') == str(root):
        return '新版已安装，将在网关正常停止、下次启动时生效。'
    staged = portable.stage(data, current, progress)
    if not staged:
        return '已是最新版本 ' + current
    target, tag = staged
    from bridge.clients.codex.desktop_runtime_bundle import bundle_digest
    if portable.native_pin(portable.installed_release(target)) != bundle_digest(target/'gateway/native'):
        raise ValueError('新版网关原生组件摘要不符，保留当前版本')
    check(target)
    progress('正在核对任务和运行实例…')
    if active != root or owner(manager, root, instance)[1] != record:
        raise Deferred('网关实例已变化，取消切换。')
    impact = request_pairing(data, {'action': 'upgrade-impact', 'instanceId': instance}, timeout=30, expected=record)
    if impact:
        private_json(data/'portable-pending.json', {'folder': target.name, 'launcher': str(launcher),
                     'source': str(root), 'gateway': info['gateway'], 'version': tag})
        return tag + ' 已安装。任务未结束或状态未知，下次正常启动网关时生效。'
    try:
        request_pairing(data, {'action': 'upgrade-stop', 'instanceId': instance,
                               'expires': time.time() + 25}, timeout=30, expected=record)
    except (OSError, RuntimeError, ValueError) as exc:
        raise Deferred('暂未切换。请核对运行任务、等待确认的操作和网关状态后重试。') from exc
    limit = time.monotonic() + 40
    while manager.record.exists() and time.monotonic() < limit:
        if read_record(manager.record) != record:
            break
        time.sleep(.1)
    if manager.record.exists():
        raise Deferred('无法确认原网关已退出，请重新检查。')
    progress('正在启动 ' + tag + '…')
    pointer = data/'portable-current.json'
    previous = read_record(pointer)
    try:
        start(manager, target)
        new, _ = owner(manager, target)
        if new['version'] != tag or new['gateway'] != info['gateway']:
            raise ValueError('新版身份核验失败')
        private_json(pointer, {'folder': target.name, 'launcher': str(launcher)})
        launch(target, ['--after-update'])
    except Exception as exc:
        if not manager.record.exists():
            private_json(pointer, previous or {})
            start(manager, root)
            raise Deferred('新版未能启动，已重新启动原版本。') from exc
        raise Deferred('未确认新版启动结果，已保留原版本。请核对网关状态。') from exc
    return ''
