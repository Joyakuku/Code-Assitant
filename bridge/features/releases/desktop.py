"""CLI-only administrative operations. No network route may grant trust."""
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
        config = json.loads(args.profile.read_text(encoding='utf-8'))
        try:
            config = (android if args.platform == 'android' else harmony).enroll(config)
        except (KeyError, TypeError) as exc:
            raise ValueError('请核对设备签名配置') from exc
        if input(f'授权 {args.platform} 设备 {args.device} 使用本机签名，输入 YES 确认 > ') != 'YES':
            return 1
        config['grantId'] = secrets.token_hex(16)
        db.execute('INSERT OR REPLACE INTO grants VALUES (?,?,?)', (args.device, args.platform, json.dumps(config)))
    return 0
