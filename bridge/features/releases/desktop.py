"""Local administrative operations. No network route may grant trust."""
import argparse
from contextlib import closing
import json
from pathlib import Path
import re
import sys
import time
import secrets

from . import android, harmony
from .cache import Cache
from .manifest import digest


def gateway_release(directory: Path, download: bool, *, native_host=False) -> dict:
    cache = Cache(directory)
    if native_host:
        from .native import entry
        item = entry(cache)
    else:
        item = cache.entry('gateway', 'public', True, True)
    if not item['compatible']:
        raise ValueError('需要先手动升级管理工具')
    if download:
        item['path'] = cache.download(item)
        if digest(item['path']) != item['sha256']:
            raise ValueError('下载内容已改变')
    return item


def registry(cache):
    db = cache.db()
    db.execute('CREATE TABLE IF NOT EXISTS grants (device TEXT, platform TEXT, value TEXT, PRIMARY KEY(device,platform))')
    return db


def binding(cache, device, platform):
    with closing(registry(cache)) as db:
        row = db.execute('SELECT value FROM grants WHERE device=? AND platform=?', (device, platform)).fetchone()
        return json.loads(row[0]) if row else None


def _device(platform, device):
    if platform not in ('android', 'harmony') or not re.fullmatch('[a-f0-9]{16}', device or ''):
        raise ValueError('请核对平台和 16 位设备编号')


def _recent(db):
    db.execute('CREATE TABLE IF NOT EXISTS recent_updates (device TEXT, platform TEXT, seen INTEGER, '
               'PRIMARY KEY(device,platform))')
    now = int(time.time())
    db.execute('DELETE FROM recent_updates WHERE seen < ? OR seen > ?', (now - 900, now))


def remember_check(cache, platform, device):
    """Short-lived local discovery. Never accept an ID supplied in a request body."""
    _device(platform, device)
    with closing(cache.db()) as db, db:
        if db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='recent_updates'").fetchone():
            last = db.execute('SELECT seen FROM recent_updates WHERE device=? AND platform=?',
                              (device, platform)).fetchone()
            if last and 0 <= time.time() - last[0] < 60:
                return
        db.execute('BEGIN IMMEDIATE')
        _recent(db)
        db.execute('INSERT OR REPLACE INTO recent_updates VALUES (?,?,?)', (device, platform, int(time.time())))
        db.execute('DELETE FROM recent_updates WHERE rowid NOT IN '
                   '(SELECT rowid FROM recent_updates ORDER BY seen DESC,rowid DESC LIMIT 32)')


def authorization_rows(directory):
    with closing(registry(Cache(directory))) as db, db:
        db.execute('BEGIN IMMEDIATE')
        _recent(db)
        rows = [(platform, device, None, seen) for platform, device, seen in db.execute(
            'SELECT r.platform,r.device,r.seen FROM recent_updates r LEFT JOIN grants g USING(device,platform) '
            'WHERE g.device IS NULL ORDER BY r.seen DESC,r.rowid DESC')]
        rows += [(platform, device, json.loads(raw)['grantId'], None) for platform, device, raw in
                 db.execute('SELECT platform,device,value FROM grants ORDER BY platform,device')]
        return rows


def device_rows(directory):
    return [row[:3] for row in authorization_rows(directory)]


class ApprovalError(ValueError):
    """Safe to show locally. Never include SDK diagnostics or private paths."""


def _pending(db, platform, device, seen):
    _recent(db)
    if type(seen) is not int or not db.execute(
            'SELECT 1 FROM recent_updates WHERE device=? AND platform=? AND seen=?',
            (device, platform, seen)).fetchone():
        raise ApprovalError('请求已变化或过期。请在设备上重新检查更新。')


def _automatic(cache, platform, device, seen):
    with closing(registry(cache)) as db:
        _pending(db, platform, device, seen)
    # Only trusted, local inputs. Nothing supplied by a phone selects tools or keys.
    profile = cache.root / (platform + '.json')
    try:
        if profile.is_symlink():
            raise ValueError()
        if profile.exists():
            return _profile(platform, profile)
        if platform == 'android':
            return android.enroll_debug()
        return harmony.enroll_local(cache.root)
    except (OSError, KeyError, TypeError, ValueError) as exc:
        reason = ('未能核验 Android 原调试签名。请检查本机 SDK、JDK 和原调试密钥。'
                  if platform == 'android' else
                  '未能核验鸿蒙原签名。请检查本机签名环境，并仅通过 HDC 连接这台设备。')
        raise ApprovalError(reason) from exc


def _profile(platform, path):
    try:
        config = json.loads(path.read_text(encoding='utf-8-sig'))
        return (android if platform == 'android' else harmony).enroll(config)
    except (KeyError, TypeError) as exc:
        raise ValueError('请核对设备签名配置') from exc


def change_grant(directory, platform, device, *, profile=None, revoke_id=None, request_seen=None):
    """Apply one locally confirmed action. Concurrent grants must be reviewed again."""
    _device(platform, device)
    if sum(v is not None for v in (profile, revoke_id, request_seen)) != 1:
        raise ValueError('请指定单项授权操作')
    cache = Cache(directory)
    if revoke_id is None:
        if binding(cache, device, platform):
            raise ValueError('该设备已经授权')
        config = (_profile(platform, Path(profile)) if profile is not None else
                  _automatic(cache, platform, device, request_seen))
        config['grantId'] = secrets.token_hex(16)
    with closing(registry(cache)) as db, db:
        db.execute('BEGIN IMMEDIATE')
        if request_seen is not None:
            _pending(db, platform, device, request_seen)
        if revoke_id is None:
            result = db.execute('INSERT OR IGNORE INTO grants VALUES (?,?,?)', (device, platform, json.dumps(config)))
        else:
            row = db.execute('SELECT value FROM grants WHERE device=? AND platform=?', (device, platform)).fetchone()
            if not row or not revoke_id or json.loads(row[0]).get('grantId') != revoke_id:
                raise ValueError('授权已变化，请刷新列表')
            result = db.execute('DELETE FROM grants WHERE device=? AND platform=?', (device, platform))
        if result.rowcount != 1:
            raise ValueError('授权已变化，请刷新列表')
        _recent(db)
        db.execute('DELETE FROM recent_updates WHERE device=? AND platform=?', (device, platform))


def devices(directory: Path, argv: list) -> int:
    parser = argparse.ArgumentParser(prog='manage.py devices')
    parser.add_argument('action', choices=['list', 'grant', 'revoke', 'receipts', 'resolve'])
    parser.add_argument('platform', nargs='?', choices=['android', 'harmony'])
    parser.add_argument('device', nargs='?')
    parser.add_argument('--profile', type=Path)
    parser.add_argument('--operation')
    args = parser.parse_args(argv)
    cache = Cache(directory)
    with closing(registry(cache)) as db:
        if args.action == 'list':
            for device, platform in db.execute('SELECT device,platform FROM grants'):
                print(platform, device)
            return 0
        if args.action in ('receipts', 'resolve'):
            db.execute('CREATE TABLE IF NOT EXISTS receipts (id TEXT PRIMARY KEY, data TEXT)')
            if args.action == 'receipts':
                for op, raw in db.execute('SELECT id,data FROM receipts ORDER BY rowid DESC LIMIT 100'):
                    row = json.loads(raw)
                    print(row['device'], row['platform'], row['seq'], row['state'], op)
                return 0
            if not sys.stdin.isatty() or not args.operation:
                raise ValueError('请在本机终端指定 --operation')
            match = db.execute('SELECT data FROM receipts WHERE id=?', (args.operation,)).fetchone()
            if not match:
                raise ValueError('未找到此操作')
            row = json.loads(match[0])
            if (row['state'] != 'unknown' and not
                    (row['state'] == 'installing' and time.time() - row['started'] > 900)):
                raise ValueError('仅允许处理结果未知或中断超过 15 分钟的操作')
            print(row['platform'], row['device'], row['build'])
            if input('已在设备核对原操作未成功且不再进行，输入 FAILED 结束等待 > ') != 'FAILED':
                return 1
            row.update(state='failed', error='电脑端已核对上次安装未完成')
            return 0 if db.execute('UPDATE receipts SET data=? WHERE id=? AND data=?',
                                   (json.dumps(row), args.operation, match[0])).rowcount else 1
        if not args.platform or not re.fullmatch('[a-f0-9]{16}', args.device or ''):
            parser.error('请提供平台及更新页显示的 16 位设备编号')
        if args.action == 'revoke':
            db.execute('DELETE FROM grants WHERE device=? AND platform=?', (args.device, args.platform))
            return 0
        if not sys.stdin.isatty():
            raise ValueError('请在本机终端确认设备授权')
        if not args.profile:
            parser.error('请使用 --profile 指定本机签名配置')
        config = _profile(args.platform, args.profile)
        if input(f'授权 {args.platform} 设备 {args.device} 使用本机签名，输入 YES 确认 > ') != 'YES':
            return 1
        config['grantId'] = secrets.token_hex(16)
        db.execute('INSERT OR REPLACE INTO grants VALUES (?,?,?)', (args.device, args.platform, json.dumps(config)))
    return 0
