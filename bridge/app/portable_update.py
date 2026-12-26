"""Local Windows tray update transaction. No request handler dispatches this."""
import json
from pathlib import Path
import re
import time

from bridge.app.lifecycle import private_json, read_record, request_pairing
from bridge.features.releases import portable, windows_entry


class Deferred(Exception):
    pass


def _installed(target, tag, index):
    """Check a staged or installed update again before executing its files."""
    from bridge.clients.codex.desktop_runtime_bundle import bundle_digest
    if (target.resolve(strict=True) != target or
            not re.fullmatch('windows-' + re.escape(tag) + '-[a-f0-9]{12}', target.name)):
        raise ValueError('无法核验已安装网关的路径')
    release = portable.installed_release(target)
    if release['tag'] != tag or json.loads((target/'gateway/gateway-version.json').read_bytes())['tag'] != tag:
        raise ValueError('已安装网关版本不符')
    signed = portable.entry_pin(release)
    if signed and index is not None and index != signed:
        raise ValueError('网关文件清单与签名不符')
    expected = signed or index
    if expected is not None:
        windows_entry.verify(target, expected, installed=True)
    elif (target/windows_entry.INDEX).exists():
        raise ValueError('无法核验旧版网关文件清单')
    if portable.native_pin(release) != bundle_digest(target/'gateway/native'):
        raise ValueError('新版网关原生组件摘要不符，保留当前版本')


def verify_active(directory, target, launcher):
    """Validate both the original shortcut and a direct private update launch."""
    pointer = directory/'portable-current.json'
    record = read_record(pointer)
    if (target.parent != directory or not isinstance(record, dict) or
            target.name != record.get('folder') or record.get('launcher') != str(launcher) or
            launcher == target or not launcher.is_absolute()):
        raise ValueError('网关更新入口已变化')
    match = re.fullmatch(r'windows-(v[0-9]+\.[0-9]+\.[0-9]+)-[a-f0-9]{12}', target.name)
    if not match:
        raise ValueError('网关更新路径无效')
    _installed(target, match[1], record.get('index'))
    if read_record(pointer) != record:
        raise ValueError('网关更新入口已变化')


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
        _installed(target, record['version'], record.get('index'))
        check(target)
        _installed(target, record['version'], record.get('index'))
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
    pointer = {'folder': target.name, 'launcher': str(launcher)}
    if 'index' in record:
        pointer['index'] = record['index']
    private_json(data/'portable-current.json', pointer)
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
    staged = portable.stage(data, current, progress, with_index=True)
    if not staged:
        return '已是最新版本 ' + current
    target, tag, index = staged
    successor = {'folder': target.name, 'launcher': str(launcher)}
    if index is not None:
        successor['index'] = index
    _installed(target, tag, index)
    check(target)
    _installed(target, tag, index)
    progress('正在核对任务和运行实例…')
    if active != root or owner(manager, root, instance)[1] != record:
        raise Deferred('网关实例已变化，取消切换。')
    impact = request_pairing(data, {'action': 'upgrade-impact', 'instanceId': instance}, timeout=30, expected=record)
    if impact:
        private_json(data/'portable-pending.json', {**successor,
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
        _installed(target, tag, index)
        start(manager, target)
        new, _ = owner(manager, target)
        if new['version'] != tag or new['gateway'] != info['gateway']:
            raise ValueError('新版身份核验失败')
        private_json(pointer, successor)
        verify_active(data, target, launcher)
        launch(target, ['--after-update'])
    except Exception as exc:
        if not manager.record.exists():
            private_json(pointer, previous or {})
            start(manager, root)
            raise Deferred('新版未能启动，已重新启动原版本。') from exc
        raise Deferred('未确认新版启动结果，已保留原版本。请核对网关状态。') from exc
    return ''
