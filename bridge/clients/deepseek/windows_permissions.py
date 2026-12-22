"""Restore a denied, receipted DSH plugin on an explicit Windows desktop connection."""
import json
import os
from pathlib import Path
import secrets
import stat

from bridge.clients.deepseek import provenance, setup
from bridge.clients.deepseek.adapter import DeepSeek, PLUGIN_ID
from bridge.clients.lifecycle import inspect_client
from bridge.platforms.windows import local_service as native

SOURCE = 'mobile-host.mjs'
PATCH_BACKUP = 'cordis.patch.before-mobile.yml'
RECORDS = ('installation.json', 'connection.json')
UNVERIFIED = '无法核验 DSH 插件的原登记、凭据或版本，已保留原文件。'
BUSY = 'DSH 正在运行或进程状态不明。请保存任务并完全退出 DSH，再点“连接 DSH”修复权限。'
EXTRA = 'DSH 接入目录有额外文件或链接，请先检查目录，未自动替换。'
CHANGED = 'DSH 接入在修复期间发生变化，请检查后重试。'
DENIED = 'Windows 拒绝访问 DSH 插件 mobile-host.mjs，无法自动修复。请检查当前用户的文件权限。'
LOCKED = 'DSH 插件文件被占用，请完全退出 DSH 后重试。'


def _stamp(path):
    value = path.lstat()
    if (not stat.S_ISREG(value.st_mode) or value.st_nlink != 1 or not value.st_ino
            or value.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT or value.st_size > 1024 * 1024):
        raise ValueError(EXTRA)
    return value.st_dev, value.st_ino, value.st_size, value.st_mtime_ns


def _stopped(descriptor):
    state = inspect_client(descriptor)
    if state.get('unknown', True) or state.get('running', True) or state.get('pids') != []:
        raise ValueError(BUSY)


def _snapshot(adapter, source, metadata):
    directory, home = adapter.directory, adapter.home
    patch = home/'profiles/desktop/cordis.patch.yml'
    provenance.plain_path(directory)
    provenance.plain_path(patch)
    files = {item.name: _stamp(item) for item in directory.iterdir()}
    if set(files) - {SOURCE, *RECORDS, PATCH_BACKUP} or not {SOURCE, *RECORDS} <= files.keys():
        raise ValueError(EXTRA)
    lf = source.replace(b'\r\n', b'\n')
    if files[SOURCE][2] not in {len(lf), len(lf.replace(b'\n', b'\r\n'))}:
        raise ValueError(UNVERIFIED)
    if not native.read_access_denied(directory/SOURCE):
        raise ValueError(CHANGED)
    _stamp(patch)
    text = patch.read_text('utf-8')
    block = setup.insertion(text)
    if not block or len(PLUGIN_ID.findall(text)) != 1 or block[0] != json.loads(adapter._line()[2:]):
        raise ValueError(UNVERIFIED)
    entry = block[0]
    selected, credentials = setup.connector_metadata(entry, home)
    receipt = provenance.read_receipt(home, directory)
    if (selected != directory or not receipt or receipt.get('pendingEndpoint')
            or receipt.get('identity') != provenance.identity(home, directory, entry, credentials)
            or receipt['source'].get('sha256') != provenance.source_digest(source)
            or any(receipt[key] != metadata[key] for key in ('protocol', 'revision'))):
        raise ValueError(UNVERIFIED)
    # Only copy verified, single-link files. The old plugin stays in its backup.
    contents = {name: native.read_private_bytes(directory/name, 65536) for name in RECORDS}
    if PATCH_BACKUP in files:
        contents[PATCH_BACKUP] = (directory/PATCH_BACKUP).read_bytes()
    return directory.stat().st_ino, files, text, receipt, contents


def _restore(adapter, descriptor):
    directory = adapter.directory
    source, metadata = provenance.packaged_source()
    _stopped(descriptor)
    before = _snapshot(adapter, source, metadata)
    container = directory.parent/('.dsh-acl-'+secrets.token_hex(12))
    native.directory(container, create=True)
    replacement = native.directory(container/'replacement', create=True)
    original = container/'original'
    contents = {**before[-1], SOURCE: source}
    for name, data in contents.items():
        native.create_private_file(replacement/name, data)
    # Windows rename refuses an existing destination. Never overwrite a racing
    # installation, or widen the old ACL to make an unreadable program trusted.
    _stopped(descriptor)
    if _snapshot(adapter, source, metadata) != before:
        raise ValueError(CHANGED)
    directory.rename(original)
    try:
        if (original.stat().st_ino != before[0] or
                {f.name: _stamp(f) for f in original.iterdir()} != before[1]):
            raise ValueError(CHANGED)
        _stopped(descriptor)
        patch = adapter.home/'profiles/desktop/cordis.patch.yml'
        if (patch.read_text('utf-8') != before[2] or
                provenance.read_receipt(adapter.home, directory) != before[3]):
            raise ValueError(CHANGED)
        native.directory(replacement)
        if {f.name: native.read_private_bytes(f, 1024*1024) for f in replacement.iterdir()} != contents:
            raise ValueError(CHANGED)
        replacement.rename(directory)
    except Exception:
        if not os.path.lexists(directory):
            original.rename(directory)
        raise
    adapter.use_existing(directory)
    return original


def repair_on_connect(directory, descriptor):
    """No scan, startup task, manual binding or independent profile can authorize this."""
    if (os.name != 'nt' or descriptor.get('id') != 'deepseek' or not descriptor.get('installed')
            or not descriptor.get('dataDirectory') or descriptor.get('nativeProfile')):
        return None
    directory = Path(directory)
    home = Path(descriptor['dataDirectory'])
    if (directory.name != 'deepseek' or directory.parent.name != 'desktop-sessions'
            or not directory.is_absolute() or not home.is_absolute()):
        raise ValueError(UNVERIFIED)
    provenance.plain_path(directory)
    target = directory/SOURCE
    if not target.is_file():
        return None
    try:
        with target.open('rb'):
            return None
    except PermissionError:
        pass
    try:
        if descriptor.get('excludeProfiles') == ['unavailable-registry']:
            raise ValueError(BUSY)
        provenance.plain_path(home)
        if home.resolve(strict=True) != home or directory.resolve(strict=True) != directory:
            raise ValueError(UNVERIFIED)
        return _restore(DeepSeek(directory, home), descriptor)
    except OSError as exc:
        if getattr(exc, 'winerror', None) in (32, 33):
            raise ValueError(LOCKED) from exc
        raise ValueError(DENIED) from exc
