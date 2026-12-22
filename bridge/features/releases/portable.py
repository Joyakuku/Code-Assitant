"""Portable Windows package pinned by the signed stable release inventory."""
import hashlib
import json
from pathlib import Path
import re
import secrets
import shutil
import tempfile
import zipfile

from . import cache, manifest


class AheadOfStable(ValueError):
    """The verified stable inventory predates this manually opened package."""


def native_pin(info):
    prefix = 'Windows-native-SHA256: '
    pins = [line for line in info['notes'].splitlines() if line.startswith('Windows-native-SHA256:')]
    if len(pins) != 1 or not re.fullmatch(prefix + '[0-9a-f]{64}', pins[0]):
        raise ValueError('无法核验便携版原生组件')
    return pins[0][len(prefix):]


def installed_release(target, *, legacy=False):
    """Keep each signed inventory independent of subsequent update checks."""
    proof = target/'portable-release.bin'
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
    pins = [line for line in item['notes'].splitlines() if line.startswith('Windows-x64-SHA256:')]
    if len(pins) != 1 or not re.fullmatch('Windows-x64-SHA256: [0-9a-f]{64}', pins[0]):
        raise ValueError('新版未提供可核验的便携包')
    name = f'Code-Assitant-{tag}-Windows-x64'
    return name, manifest.ROOT + 'windows-' + tag + '/' + name + '.zip', pins[0].split()[1]


def unpack(archive, root, name, tag):
    total, seen = 0, set()
    with zipfile.ZipFile(archive) as bundle:
        for part in bundle.infolist():
            fields = part.filename.split('/')
            total += part.file_size
            if (len(fields) < 2 or fields[0] != name or len(seen) >= 20000 or total > 1536 * cache.MIB
                    or part.filename.casefold() in seen or (part.external_attr >> 16) & 0o170000 == 0o120000
                    or any(not f or f.endswith(('.', ' ')) or ':' in f or '\\' in f or
                           f.casefold() == '.local' for f in fields)):
                raise ValueError('便携包路径或大小异常')
            seen.add(part.filename.casefold())
            dest = root.joinpath(*fields[1:])
            dest.parent.mkdir(parents=True, exist_ok=True)
            with bundle.open(part) as source, dest.open('xb') as target:
                shutil.copyfileobj(source, target)
    if (not (root/'Code-Assitant.exe').is_file() or
            not (root/'gateway/native/codex-mobile-gateway.exe').is_file() or
            json.loads((root/'gateway/gateway-version.json').read_bytes())['tag'] != tag):
        raise ValueError('便携包版本或内容不符')


def stage(directory, current, progress, *, local_archive=None, requested=None):
    store = cache.Cache(directory)
    known = store.load() if requested else None
    refresh = not known or known[0]['tag'] != requested
    item = store.entry('gateway', 'public', refresh, refresh)
    if requested and item['tag'] != requested:
        if (item['compatible'] and item['version'] == item['tag'][1:]
                and version(requested) > version(item['tag'])):
            raise AheadOfStable('该版本尚未列入正式更新清单。原登记已保留。')
        raise ValueError('新目录版本与正式发布清单不匹配，请使用已登记网关的更新功能')
    spec = package(item, current)
    if not spec:
        return None
    name, url, expected = spec
    progress('正在核验 ' + item['tag'] + '…' if local_archive else '正在下载 ' + item['tag'] + '…')
    with tempfile.TemporaryDirectory(dir=directory, prefix='download-') as temporary:
        temp = Path(temporary)
        archive = temp/'windows.zip'
        digest = hashlib.sha256()
        incoming = local_archive.open('rb') if local_archive else cache.fetch(url, {})
        with incoming as response, archive.open('xb') as stream:
            if not local_archive and response.status != 200:
                raise ValueError('更新下载失败')
            while chunk := response.read(cache.MIB):
                if stream.tell() + len(chunk) > 512 * cache.MIB:
                    raise ValueError('下载过大')
                digest.update(chunk)
                stream.write(chunk)
        if digest.hexdigest() != expected:
            raise ValueError('更新摘要不符')
        progress('正在解压并检查新版…')
        unpack(archive, temp/'app', name, item['tag'])
        info, raw, signature, _ = store.load()
        if info['tag'] != item['tag']:
            raise ValueError('版本已变化')
        with (temp/'app/portable-release.bin').open('xb') as proof:
            proof.write(signature + raw)
        target = Path(directory)/('windows-' + item['tag'] + '-' + secrets.token_hex(6))
        (temp/'app').rename(target)
        return target, item['tag']
