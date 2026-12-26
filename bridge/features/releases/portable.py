"""Portable Windows package pinned by the signed stable release inventory."""
import base64
import hashlib
import json
from pathlib import Path
import re
import secrets
import shutil
import tempfile
import zipfile

from . import cache, manifest, windows_entry


def _pin(info, name, error, *, optional=False):
    prefix = 'Windows-' + name + '-SHA256:'
    pins = [line for line in info['notes'].splitlines() if line.startswith(prefix)]
    if not pins and optional:
        return None
    if len(pins) != 1 or not re.fullmatch(prefix + ' [0-9a-f]{64}', pins[0]):
        raise ValueError(error)
    return pins[0][len(prefix)+1:]


def native_pin(info):
    return _pin(info, 'native', '无法核验便携版原生组件')


def entry_pin(info):
    # Earlier inventories authenticate the ZIP and native tree only. An old
    # installer may still have pinned the index in its private update record.
    return _pin(info, 'entry', '无法核验便携版文件清单', optional=version(info['tag']) <= (0, 13, 3))


def installed_release(target, *, legacy=False):
    """Keep each signed inventory independent of subsequent update checks."""
    proof = target/windows_entry.PROOF
    if legacy and not proof.exists():
        # v0.12.1/2 kept the signed inventory only in the local release cache.
        current = cache.Cache(target.parent).load()
        if not current:
            raise ValueError('找不到原更新清单')
        return current[0]
    with proof.open('rb') as stream:
        signature = stream.read(64)
        return manifest.verify(stream.read(manifest.LIMIT + 1), signature)


def version(tag):
    if not isinstance(tag, str) or not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', tag):
        raise ValueError('无法识别网关版本')
    return tuple(map(int, tag[1:].split('.')))


def package(item, current):
    tag = item['tag']
    if version(tag) <= version(current):
        return None
    if not item['compatible'] or item['version'] != tag[1:]:
        raise ValueError('请手动升级管理工具')
    # No URL, program name or arguments are taken from release notes.
    digest = _pin(item, 'x64', '新版未提供可核验的便携包')
    name = f'Code-Assitant-{tag}-Windows-x64'
    return name, manifest.ROOT + 'windows-' + tag + '/' + name + '.zip', digest


def unpack(archive, root, name, tag):
    total, seen, index = 0, set(), None
    with zipfile.ZipFile(archive) as bundle:
        for part in bundle.infolist():
            fields = part.filename.split('/')
            total += part.file_size
            if (len(fields) < 2 or fields[0] != name or len(seen) >= 20000 or total > 1536 * cache.MIB
                    or part.filename.casefold() in seen or (part.external_attr >> 16) & 0o170000 == 0o120000
                    or not all(map(windows_entry.valid_component, fields))):
                raise ValueError('便携包路径或大小异常')
            seen.add(part.filename.casefold())
            if fields[1:] == [windows_entry.INDEX]:
                if part.file_size > windows_entry.LIMIT:
                    raise ValueError('网关文件清单过大')
                index = hashlib.sha256(bundle.read(part)).hexdigest()
            dest = root.joinpath(*fields[1:])
            dest.parent.mkdir(parents=True, exist_ok=True)
            with bundle.open(part) as source, dest.open('xb') as target:
                shutil.copyfileobj(source, target)
    if (not (root/'Code-Assitant.exe').is_file() or
            not (root/'gateway/native/codex-mobile-gateway.exe').is_file() or
            json.loads((root/'gateway/gateway-version.json').read_bytes())['tag'] != tag):
        raise ValueError('便携包版本或内容不符')
    return index


def stage(directory, current, progress, *, with_index=False):
    store = cache.Cache(directory)
    item = store.entry('gateway', 'public', True, True)
    spec = package(item, current)
    if not spec:
        return None
    name, url, expected = spec
    expected_index = entry_pin(item)
    progress('正在下载 ' + item['tag'] + '…')
    with tempfile.TemporaryDirectory(dir=directory, prefix='download-') as temporary:
        temp = Path(temporary)
        archive = temp/'windows.zip'
        digest = hashlib.sha256()
        with cache.fetch(url, {}) as response, archive.open('xb') as stream:
            if response.status != 200:
                raise ValueError('更新下载失败')
            while chunk := response.read(cache.MIB):
                if stream.tell() + len(chunk) > 512 * cache.MIB:
                    raise ValueError('下载过大')
                digest.update(chunk)
                stream.write(chunk)
        if digest.hexdigest() != expected:
            raise ValueError('更新摘要不符')
        progress('正在解压并检查新版…')
        index = unpack(archive, temp/'app', name, item['tag'])
        if expected_index and expected_index != index:
            raise ValueError('便携包文件清单与签名不符')
        info, raw, signature, _ = store.load()
        if (info['tag'] != item['tag'] or raw != base64.b64decode(item['manifest'], validate=True)
                or signature != base64.b64decode(item['signature'], validate=True)):
            raise ValueError('版本已变化')
        with (temp/'app'/windows_entry.PROOF).open('xb') as proof:
            proof.write(signature + raw)
        target = Path(directory)/('windows-' + item['tag'] + '-' + secrets.token_hex(6))
        (temp/'app').rename(target)
        if with_index:
            return target, item['tag'], index
        return target, item['tag']
