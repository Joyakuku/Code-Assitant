"""Verify the contents of a portable Windows update against its pinned index."""
from hashlib import sha256
import json
import os
from pathlib import PureWindowsPath
import re
import stat

from . import manifest

INDEX = 'windows-entry.json'
PROOF = 'portable-release.bin'
REQUIRED = {'Code-Assitant.exe', 'gateway/native/codex-mobile-gateway.exe', 'gateway/gateway-version.json'}
LIMIT = 4 * 1024 * 1024


def _plain(path, *, directory=False):
    info = path.lstat()
    if ((getattr(info, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT)
            or not (stat.S_ISDIR if directory else stat.S_ISREG)(info.st_mode)):
        raise ValueError('网关目录含链接或不支持的文件。请重新解压完整安装包。')


def _files(root):
    # Refuse junctions before descent. Do not let an unreadable subtree disappear.
    pending = [root]
    while pending:
        folder = pending.pop()
        _plain(folder, directory=True)
        for file in folder.iterdir():
            if file.is_dir():
                pending.append(file)
                continue
            _plain(file)
            name = file.relative_to(root).as_posix()
            if name != INDEX:
                yield name, file


def valid_component(part):
    reserved = getattr(os.path, 'isreserved', None)
    return (part and not part.endswith(('.', ' ')) and ':' not in part and '\\' not in part
            and part.casefold() not in ('.local', '.tmp', '__pycache__')
            and not (reserved(part) if reserved else PureWindowsPath(part).is_reserved()))


def _parse(raw):
    if len(raw) > LIMIT:
        raise ValueError('网关文件清单过大')
    files = json.loads(raw, object_pairs_hook=manifest.unique)
    if not isinstance(files, dict) or not REQUIRED.issubset(files) or len(files) > 20000:
        raise ValueError('网关文件清单不完整')
    seen = set()
    for name, digest in files.items():
        parts = name.split('/')
        if (name not in ('Code-Assitant.exe', '使用说明.md') and parts[0] not in ('gateway', '_tray', 'notices')
                or not all(map(valid_component, parts)) or name.casefold() in seen
                or not isinstance(digest, str) or not re.fullmatch('[a-f0-9]{64}', digest)):
            raise ValueError('网关文件清单含无效路径或摘要')
        seen.add(name.casefold())
    return files


def build_index(root):
    files = {name: manifest.digest(file) for name, file in _files(root)}
    raw = json.dumps(files, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode()
    _parse(raw)
    with (root/INDEX).open('xb') as output:
        output.write(raw)
    return sha256(raw).hexdigest()


def verify(root, digest, *, installed=False):
    _plain(root, directory=True)
    _plain(root/INDEX)
    with (root/INDEX).open('rb') as stream:
        raw = stream.read(LIMIT + 1)
    if sha256(raw).hexdigest() != digest:
        raise ValueError('已保存的网关入口身份不一致')
    expected = _parse(raw)
    for name, file in _files(root):
        if installed and name == PROOF:
            continue
        if name not in expected or manifest.digest(file) != expected.pop(name):
            raise ValueError('已保存的网关文件已变化，未启动')
    if expected:
        raise ValueError('已保存的网关文件不完整，未启动')
