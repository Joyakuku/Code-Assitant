"""Prepare an already authenticated gateway artifact. Never modify the source tree."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import tempfile
import zipfile

from bridge.features.releases import launcher


MAX_UNPACKED = 512 * 1024 * 1024
REQUIRED = {'run.py', 'manage.py', 'gateway-version.json', 'bridge/app/lifecycle.py',
            'desktop.py', 'bridge/api/httpd.py', 'scripts/gateway-resources.json', 'bridge/features/releases/launcher.py'}


def version_number(tag):
    if not isinstance(tag, str) or not re.fullmatch(r'v[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}', tag):
        raise ValueError('网关版本号无效')
    return tuple(map(int, tag[1:].split('.')))


def checked_member(info, seen):
    name = info.filename.removesuffix('/')
    parts = name.split('/')
    if (not name or info.orig_filename != info.filename or '\\' in name or ':' in name
            or any(not part or part.endswith((' ', '.')) or part.casefold() in ('.local', '.tmp', '.git')
                   or re.fullmatch(r'(?i:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\..*)?', part)
                   for part in parts)
            or name.casefold() in seen or info.flag_bits & 1
            or stat.S_IFMT(info.external_attr >> 16) not in (0, stat.S_IFREG, stat.S_IFDIR)):
        raise ValueError('网关包路径、类型或命名冲突')
    seen.add(name.casefold())
    return name


def stage(base, release):
    """Recheck bytes on the actual descriptor used by the ZIP reader."""
    version_number(release['tag'])
    sha = release['sha256']
    if not isinstance(sha, str) or not re.fullmatch('[0-9a-f]{64}', sha):
        raise ValueError('网关摘要无效')
    versions = base / 'versions'
    versions.mkdir(mode=0o700, exist_ok=True)
    if versions.resolve() != versions:
        raise ValueError('安装目录不可使用链接')
    final = versions / sha
    temporary = Path(tempfile.mkdtemp(dir=versions))
    try:
        with Path(release['path']).open('rb') as stream:
            digest = hashlib.sha256()
            for chunk in iter(lambda: stream.read(1024 * 1024), b''):
                digest.update(chunk)
            if digest.hexdigest() != sha or stream.tell() != release['size']:
                raise ValueError('网关压缩包与签名清单不符')
            with zipfile.ZipFile(stream) as archive:
                items = archive.infolist()
                if len(items) > 20000 or sum(item.file_size for item in items) > MAX_UNPACKED:
                    raise ValueError('网关解包大小超限')
                seen = set()
                for item in items:
                    name = checked_member(item, seen)
                    if item.is_dir():
                        continue
                    target = temporary / name
                    target.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
                    with archive.open(item) as data, target.open('xb') as output:
                        shutil.copyfileobj(data, output, 128 * 1024)
                    if os.name != 'nt':
                        target.chmod(0o500 if item.external_attr >> 16 & 0o111 else 0o400)
        if not all((temporary / name).is_file() for name in REQUIRED):
            raise ValueError('网关包缺少启动或恢复文件')
        meta = json.loads((temporary / 'gateway-version.json').read_text(encoding='utf-8'))
        if meta.get('tag') != release['tag'] or type(meta.get('dataSchema')) is not int or meta['dataSchema'] != 1:
            raise ValueError('版本或数据格式不兼容，无法安全回退')
        version = {'tag': meta['tag'], 'dataSchema': 1, 'sha256': sha, 'tree': launcher.tree_digest(temporary)}
        if release.get('channel') == 'native':
            from bridge.platforms.host import verify
            host = verify(temporary)
            if not host or any(host[key] != release[key] for key in ('host', 'arch', 'source', 'core')):
                raise ValueError('原生包与签名来源不符')
            binary = temporary / 'native' / ('codex-mobile-gateway.exe' if os.name == 'nt' else 'codex-mobile-gateway')
            if not binary.is_file():
                raise ValueError('原生运行组件缺失')
            version.update(build=release['build'], host=host['host'], arch=host['arch'])
        elif (temporary / 'gateway-host.json').exists():
            raise ValueError('独立平台包必须从原生渠道安装')
        if not final.exists():
            temporary.rename(final)
        launcher.checked_root(base, version)
        return version
    finally:
        if temporary.exists():
            shutil.rmtree(temporary)
