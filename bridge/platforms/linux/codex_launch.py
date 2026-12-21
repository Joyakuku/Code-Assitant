"""User desktop entry override for a proven unpacked Electron installation."""
import base64
import configparser
import hashlib
import json
import stat
import os
from pathlib import Path
import shlex
import shutil
import tempfile

from .discovery import candidate


def supported(application):
    path = Path(application).resolve()
    return path.is_file() and (path.parent/'resources/app.asar').is_file()


def quoted(value):
    # Desktop Entry Exec has its own escaping, not shell quoting. Percent is
    # a field code even inside quotes and must be doubled for literal paths.
    value = str(value).replace('%', '%%')
    return '"'+''.join('\\'+char if char in '\\"`$' else char for char in value)+'"'


class MissingEntry(ValueError):
    """No selected installation or user override can be proven."""


def _find(application, home, launcher):
    application, home, launcher = Path(application).resolve(), Path(home).resolve(), Path(launcher).resolve()
    if not supported(application):
        raise MissingEntry('此 Linux 安装布局尚未核验普通启动，请通过网关初始化连接')
    data = Path(os.environ.get('XDG_DATA_HOME') or Path.home()/'.local/share')
    roots = [data, *[Path(value) for value in os.environ.get('XDG_DATA_DIRS', '/usr/local/share:/usr/share').split(':') if value]]
    matches, seen = {}, set()
    for root in roots:
        for path in sorted((root/'applications').glob('*.desktop')):
            if path.name in seen:
                continue
            seen.add(path.name)
            config = configparser.ConfigParser(interpolation=None, strict=True)
            config.optionxform = str
            try:
                config.read(path, encoding='utf-8')
                entry = config['Desktop Entry']
                original = entry.get('X-CMB-Original-Exec') or entry.get('Exec', '')
                arguments = shlex.split(original)
                if not arguments:
                    continue
                executable = arguments[0] if Path(arguments[0]).is_absolute() else shutil.which(arguments[0])
                installation = candidate(Path(executable), 'codex') if executable else None
                if not installation or Path(installation['executable']).resolve() != application:
                    continue
                matches[path.name] = (config, original, path)
            except (OSError, ValueError, KeyError, configparser.Error):
                continue
    if not matches:
        raise MissingEntry('无法确认唯一的 Codex 桌面启动入口')
    if len(matches) != 1:
        raise ValueError('无法确认唯一的 Codex 桌面启动入口；可继续使用网关初始化连接')
    name, (config, original, source) = next(iter(matches.items()))
    if not data.is_absolute() or any(char in str(home) + str(launcher) for char in '\r\n'):
        raise ValueError('Codex 启动路径不合法')
    entry = config['Desktop Entry']
    command = '/usr/bin/env '+quoted('CODEX_HOME='+str(home))+' '+quoted('CODEX_CLI_PATH='+str(launcher))+' '+original
    if ('X-CMB-Original-Exec' in entry and
            (entry.get('Exec') != command or source != data/'applications'/name)):
        raise ValueError('已有其他启动器，已保留原配置')
    return data/'applications'/name, source, config, original, command


def _snapshot(path):
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or
            info.st_nlink != 1 or info.st_size > 1024*1024):
        raise ValueError('Codex 用户启动入口身份已变化')
    raw = path.read_bytes()
    current = path.lstat()
    identity = lambda s: (s.st_dev, s.st_ino, s.st_ctime_ns, s.st_mode)
    if identity(info) != identity(current):
        raise ValueError('启动入口正在变化，已保留外部修改')
    return identity(info), raw


def _replace(target, expected, raw, mode=0o600):
    fd, temporary = tempfile.mkstemp(dir=target.parent, prefix='cmb-codex-')
    try:
        with os.fdopen(fd, 'wb') as stream:
            os.fchmod(stream.fileno(), mode)
            stream.write(raw)
            stream.flush()
            os.fsync(stream.fileno())
        if _snapshot(target) != expected:
            raise ValueError('启动入口正在变化，已保留外部修改')
        os.replace(temporary, target)
        parent = os.open(target.parent, os.O_DIRECTORY)
        try:
            os.fsync(parent)
        finally:
            os.close(parent)
    finally:
        Path(temporary).unlink(missing_ok=True)


def _private_record(home):
    root = Path(home).resolve()/'bridge-desktop-runtime'
    root.mkdir(mode=0o700, exist_ok=True)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise ValueError('桌面入口备份目录权限无法确认')
    return root/'desktop-entry.json'


def _digest(content):
    return hashlib.sha256(content).hexdigest()


def _validate_folder(path):
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o022:
        raise ValueError('无法核验用户桌面入口目录')


def install(application, home, launcher):
    """Save the exact user file before replacing it. Never rewrite a legacy override."""
    target, source, config, original, command = _find(application, home, launcher)
    target.parent.mkdir(parents=True, exist_ok=True)
    _validate_folder(target.parent)
    before = _snapshot(target)
    if (target == source) != (before is not None):
        raise ValueError('启动入口已变化，已保留外部修改')
    entry = config['Desktop Entry']
    if 'X-CMB-Original-Exec' in entry:
        return
    # Ensure the selected entry is still the one parsed by discovery.
    if target == source:
        current = configparser.ConfigParser(interpolation=None, strict=True)
        current.optionxform = str
        current.read_string(before[1].decode())
        if current != config:
            raise ValueError('启动入口正在变化，已保留外部修改')
    entry['X-CMB-Original-Exec'] = original
    entry['Exec'] = command
    if 'DBusActivatable' in entry:
        entry['DBusActivatable'] = 'false'
    import io
    content = io.StringIO()
    config.write(content, space_around_delimiters=False)
    raw = content.getvalue().encode()
    if len(raw) > 512*1024 or before and len(before[1]) > 512*1024:
        raise ValueError('桌面入口超过可恢复的大小')
    record = _private_record(home)
    prior = _snapshot(record)
    binding = {'application': str(Path(application).resolve()), 'home': str(Path(home).resolve()),
               'launcher': str(Path(launcher).resolve()), 'target': str(target)}
    if prior:
        pending = json.loads(prior[1])
        if (pending['binding'] != binding or pending['original'] !=
                (base64.b64encode(before[1]).decode() if before else None)):
            raise ValueError('已有未恢复的接管记录，保留现有入口')
    mode = before[0][-1] & 0o777 if before else 0o600
    receipt = {'binding': binding, 'mode': mode, 'installedDigest': _digest(raw),
               'original': base64.b64encode(before[1]).decode() if before else None}
    _replace(record, prior, json.dumps(receipt).encode())
    _replace(target, before, raw, mode)


def release(application, home, launcher):
    record = _private_record(home)
    saved = _snapshot(record)
    if saved:
        receipt = json.loads(saved[1])
        binding = receipt['binding']
        target = Path(binding['target'])
        data = Path(os.environ.get('XDG_DATA_HOME') or Path.home()/'.local/share')
        if (not data.is_absolute() or target.parent != data/'applications' or target.suffix != '.desktop'
                or binding['application'] != str(Path(application).resolve())
                or binding['home'] != str(Path(home).resolve())
                or binding['launcher'] != str(Path(launcher).resolve())):
            raise ValueError('桌面接管目标身份已变化，已保留原文件')
        _validate_folder(target.parent)
        current = _snapshot(target)
        original = base64.b64decode(receipt['original'], validate=True) if receipt['original'] is not None else None
        if current and _digest(current[1]) == receipt['installedDigest']:
            if original is None:
                if _snapshot(target) != current:
                    raise ValueError('桌面入口正在变化，已保留原文件')
                target.unlink()
            else:
                _replace(target, current, original, receipt['mode'] & 0o777)
        elif (current[1] if current else None) != original:
            raise ValueError('桌面入口已被外部修改，已保留当前内容与备份')
        if _snapshot(record) == saved:
            record.unlink()
        return bool(current and _digest(current[1]) == receipt['installedDigest'])
    # Old releases saved Exec but neither original DBus activation nor provenance.
    # Restore only the proven command. Never infer which user file to delete.
    try:
        target, source, config, original, command = _find(application, home, launcher)
    except MissingEntry:
        return False
    if target != source or 'X-CMB-Original-Exec' not in config['Desktop Entry']:
        return False
    _validate_folder(target.parent)
    current = _snapshot(target)
    if not current:
        return False
    lines = current[1].decode().splitlines(keepends=True)
    result = []
    in_entry = False
    removed = restored = False
    for line in lines:
        if line.startswith('['):
            in_entry = line.strip() == '[Desktop Entry]'
        if in_entry and line.rstrip('\r\n') == 'X-CMB-Original-Exec='+original:
            removed = True
            continue
        if in_entry and line.rstrip('\r\n') == 'Exec='+command:
            line = 'Exec='+original+line[len('Exec='+command):]
            restored = True
        result.append(line)
    if not (restored and removed):
        raise ValueError('无法精确解除旧版桌面入口，已保留原文件')
    _replace(target, current, ''.join(result).encode(), current[0][-1] & 0o777)
    return True
