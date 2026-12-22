"""A movable Windows distribution opens its immutable per-user copy."""
from hashlib import sha256
import json
import os
from pathlib import Path, PureWindowsPath
import re
import shutil
import stat
import tempfile

from . import manifest

INDEX = 'windows-entry.json'
ENTRIES = 'portable-apps'
REQUIRED = {'Code-Assitant.exe', 'gateway/native/codex-mobile-gateway.exe', 'gateway/gateway-version.json'}
LIMIT = 4 * 1024 * 1024


def _plain(path, *, directory=False):
    info = path.lstat()
    if ((getattr(info, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT)
            or not (stat.S_ISDIR if directory else stat.S_ISREG)(info.st_mode)):
        raise ValueError('网关目录含链接或不支持的文件。请重新解压完整安装包。')


def _files(root):
    """Only the packaged program belongs here. No profiles, logs or user files."""
    for file in sorted(root.rglob('*')):
        if file.is_dir():
            _plain(file, directory=True)
            continue
        _plain(file)
        name = file.relative_to(root).as_posix()
        if name != INDEX:
            yield name, file


def build_index(root):
    files = {name: manifest.digest(file) for name, file in _files(root)}
    raw = json.dumps(files, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode()
    _parse(raw)
    (root/INDEX).write_bytes(raw)


def _parse(raw):
    if len(raw) > LIMIT:
        raise ValueError('网关文件清单过大')
    files = json.loads(raw, object_pairs_hook=manifest.unique)
    if not isinstance(files, dict) or not REQUIRED.issubset(files) or len(files) > 20000:
        raise ValueError('网关文件清单不完整')
    seen = set()
    reserved = getattr(os.path, 'isreserved', lambda part: PureWindowsPath(part).is_reserved())
    for name, digest in files.items():
        parts = name.split('/')
        if (name not in ('Code-Assitant.exe', '使用说明.md') and parts[0] not in ('gateway', '_tray', 'notices')
                or any(not p or p.endswith(('.', ' ')) or ':' in p or '\\' in p
                       or p.lower() in ('.local', '.tmp', '__pycache__') or reserved(p)
                       for p in parts)
                or name.casefold() in seen or not isinstance(digest, str)
                or not re.fullmatch('[a-f0-9]{64}', digest)):
            raise ValueError('网关文件清单含无效路径或摘要')
        seen.add(name.casefold())
    return files


def _index(root):
    _plain(root, directory=True)
    _plain(root/INDEX)
    with (root/INDEX).open('rb') as stream:
        raw = stream.read(LIMIT + 1)
    return raw, _parse(raw)


def verify(root, digest, *, installed=False):
    raw, expected = _index(root)
    if sha256(raw).hexdigest() != digest:
        raise ValueError('已保存的网关入口身份不一致')
    for name, file in _files(root):
        if installed and name == 'portable-release.bin':
            continue
        if name not in expected or manifest.digest(file) != expected.pop(name):
            raise ValueError('已保存的网关文件已变化，未启动')
    if expected:
        raise ValueError('已保存的网关文件不完整，未启动')


def prepare(data, source, private_directory):
    """Stage once on the data volume. Concurrent first starts may share only identical bytes."""
    if data.resolve(strict=True) != data or source.resolve(strict=True) != source:
        raise ValueError('网关入口路径无法核验')
    entries = private_directory(data/ENTRIES, create=True)
    if source.parent == entries:
        verify(source, source.name)
        return source
    if source.is_relative_to(data):
        raise ValueError('网关入口与数据目录冲突')
    raw, files = _index(source)
    identity = sha256(raw).hexdigest()
    target = entries/identity
    if not target.exists():
        with tempfile.TemporaryDirectory(dir=entries, prefix='stage-') as temporary:
            stage = Path(temporary)/'app'
            stage.mkdir()
            total = 0
            for name, digest in files.items():
                origin = source/name
                _plain(origin)
                total += origin.stat().st_size
                if total > 1536 * 1024 * 1024 or origin.resolve(strict=True) != origin:
                    raise ValueError('网关文件位置或大小异常')
                dest = stage/name
                dest.parent.mkdir(parents=True, exist_ok=True)
                with origin.open('rb') as incoming, dest.open('xb') as outgoing:
                    shutil.copyfileobj(incoming, outgoing, 1024 * 1024)
                if manifest.digest(dest) != digest:
                    raise ValueError('网关文件与打包时不一致，未启动')
            (stage/INDEX).write_bytes(raw)
            try:
                stage.rename(target)
            except OSError:
                if not target.is_dir():
                    raise
    verify(target, identity)
    return target
