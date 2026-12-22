"""Per-computer downloads and durable, device-scoped installation receipts."""
from contextlib import closing
import hashlib
import json
import re
import sqlite3
from pathlib import Path
import threading
import time

from . import android, harmony, manifest
from .cache import Cache
from .desktop import binding, remember_check


class Releases:
    def __init__(self, directory):
        self.cache = Cache(directory)
        version = Path(__file__).resolve().parents[3] / 'gateway-version.json'
        self.version = json.loads(version.read_text(encoding='utf-8'))['tag'][1:]
        major, minor, patch = map(int, self.version.split('.'))
        self.build = major * 1000000 + minor * 1000 + patch
        self.lock = threading.RLock()
        self.stop = threading.Event()
        self.tasks = {}
        self.active = set()
        self.installing = set()
        with closing(self.cache.db()) as db:
            db.execute('CREATE TABLE IF NOT EXISTS receipts (id TEXT PRIMARY KEY, data TEXT)')
        self.scheduler = None

    def start(self):
        if self.scheduler is None:
            self.scheduler = threading.Thread(target=self._schedule, daemon=True, name='release-check')
            self.scheduler.start()

    def _schedule(self):
        delay = 90
        while not self.stop.wait(delay):
            try:
                self.cache.refresh()
            except Exception:
                pass  # An explicit check reports the failure. Never block startup.
            delay = max(60, self.cache.next_check - time.monotonic())

    def close(self):
        self.stop.set()

    def _thread(self, target, gate):
        if gate and not gate.acquire():
            raise ValueError('网关维护中')
        def work():
            try:
                target()
            finally:
                if gate:
                    gate.release()
        try:
            threading.Thread(target=work, daemon=True, name='release-worker').start()
        except Exception:
            if gate:
                gate.release()
            raise

    def transfer(self, item, device, cancel, gate):
        key = item['sha256']
        with self.lock:
            task = self.tasks.get(key)
            if cancel:
                if task:
                    task['owners'].discard(device)
                return
            if task and task['busy']:
                task['owners'].add(device)
                return
            if sum(t['busy'] for t in self.tasks.values()) >= 2:
                raise ValueError('下载任务繁忙，请稍后再试')
            self.tasks = {k: t for k, t in self.tasks.items() if t['busy'] or t['seq'] == item['seq']}
            task = self.tasks[key] = dict(seq=item['seq'], owners={device}, busy=True, received=0, error='')

            def work():
                def cancelled():
                    return self.stop.is_set() or not task['owners']
                try:
                    self.cache.download(item, cancelled, lambda n: task.update(received=n))
                except Exception:
                    if not cancelled():
                        task['error'] = '下载中断或校验失败，请重新下载'
                finally:
                    with self.lock:
                        task['busy'] = False
            try:
                self._thread(work, gate)
            except Exception:
                self.tasks.pop(key)
                raise

    def _receipt(self, op, device, item):
        with closing(self.cache.db()) as db:
            row = db.execute('SELECT data FROM receipts WHERE id=?', (op,)).fetchone()
        if not row:
            return None
        receipt = json.loads(row[0])
        if any(receipt[k] != v for k, v in [('device', device), ('sha256', item['sha256']), ('seq', item['seq']),
                                            ('platform', item['platform'])]):
            raise PermissionError('更新请求不属于当前设备或版本')
        if receipt['state'] == 'installed' and item['platform'] == 'android' and not self.signed_path(op).is_file():
            receipt.update(state='failed', error='签名文件已清理，请重新确认')
        if receipt['state'] == 'installing' and op not in self.active:
            receipt.update(state='unknown', error='安装结果待核对，请先查看设备版本')
        return receipt

    def signed_path(self, op):
        return self.cache.root / (hashlib.sha256(op.encode()).hexdigest() + '.apk')

    def install(self, item, device, op, session_valid, gate):
        platform = item['platform']
        if item['channel'] != 'local' or not op:
            raise PermissionError('该渠道不支持本机签名')
        with self.lock:
            if self._receipt(op, device, item):
                return
            config = binding(self.cache, device, platform)
            if not config or not session_valid():
                raise PermissionError('请先在电脑授权当前设备')
            source = self.cache.path(item)
            if not source.is_file():
                raise ValueError('请先下载安装包')
            if platform in self.installing:
                raise ValueError('正在处理另一项安装请求')
            key = config['grantId']
            deadline = time.monotonic() + 600
            receipt = dict(device=device, platform=platform, seq=item['seq'], sha256=item['sha256'],
                           grantId=key, build=item['build'], started=time.time(), state='installing', error='')
            with closing(self.cache.db()) as db:
                db.execute('BEGIN IMMEDIATE')
                for (prior,) in db.execute('SELECT data FROM receipts'):
                    old = json.loads(prior)
                    if (old['device'] == device and old['platform'] == platform
                            and old['state'] in ('unknown', 'installing')):
                        raise ValueError('请先在电脑核对上一笔操作')
                db.execute('INSERT INTO receipts VALUES (?,?)', (op, json.dumps(receipt)))
                db.commit()
            self.active.add(op)
            self.installing.add(platform)

            def valid():
                return (not self.stop.is_set() and time.monotonic() < deadline and session_valid() and
                        (binding(self.cache, device, platform) or {}).get('grantId') == key and
                        self.cache.load()[0]['seq'] == item['seq'])

            def complete():
                with self.lock:
                    self.active.discard(op)
                    self.installing.discard(platform)
                    with closing(self.cache.db()) as db:
                        db.execute('UPDATE receipts SET data=? WHERE id=?', (json.dumps(receipt), op))

            def work():
                try:
                    if not valid() or manifest.digest(source) != item['sha256']:
                        raise PermissionError()
                    if platform == 'android':
                        target = self.signed_path(op)
                        android.sign(source, target, item, config, valid)
                        receipt.update(signedSize=target.stat().st_size, signedSha256=manifest.digest(target))
                    else:
                        harmony.install(source, item, config, valid)
                    receipt.update(state='installed')
                except TimeoutError:
                    receipt.update(state='unknown', error='安装结果待核对，请查看设备版本')
                except Exception:
                    receipt.update(state='failed', error='请检查设备授权、连接、签名材料及当前安装版本')
                finally:
                    complete()
            try:
                self._thread(work, gate)
            except Exception:
                receipt.update(state='failed', error='网关维护中')
                complete()
                raise

    def request(self, action, body, device, session_valid, gate=None):
        platform, channel = body.get('platform'), body.get('channel')
        if not all(isinstance(k, str) for k in (platform, channel)) or (platform, channel) not in manifest.ASSETS:
            raise ValueError('不支持的更新渠道')
        fields = {'check': {'manual'}, 'status': {'operation'}, 'download': {'seq'}, 'cancel': {'seq'},
                  'install': {'seq', 'sha256', 'operation'}}
        if action not in fields or set(body) - fields[action] - {'platform', 'channel'} or type(body.get('manual', False)) is not bool:
            raise ValueError('更新请求无效')
        op = body.get('operation', '')
        if not isinstance(op, str) or (op and not re.fullmatch('[a-zA-Z0-9_-]{16,100}', op)):
            raise ValueError('无效的更新操作编号')
        if (channel == 'local' and action in ('check', 'status')
                and re.fullmatch('[a-f0-9]{16}', device) and session_valid()):
            try:
                if not binding(self.cache, device, platform):
                    remember_check(self.cache, platform, device)
            except sqlite3.Error:
                pass  # Discovery is independent of the upstream metadata fetch.
        item = self.cache.entry(platform, channel, action == 'check', body.get('manual', False))
        if action not in ('check', 'status'):
            if not item['compatible'] or type(body.get('seq')) is not int or body['seq'] != item['seq']:
                raise ValueError('版本已改变或不兼容')
            if action == 'install':
                if body.get('sha256') != item['sha256']:
                    raise ValueError('安装文件已变化')
                self.install(item, device, op, session_valid, gate)
            else:
                self.transfer(item, device, action == 'cancel', gate)
        grant = binding(self.cache, device, platform) if channel == 'local' else None
        item.update(gatewayVersion=self.version, gatewayBuild=self.build)
        item.update(device=device, authorized=channel == 'public' or bool(grant), state='idle', received=0, error='')
        with self.lock:
            task = self.tasks.get(item['sha256'])
            if self.cache.path(item).is_file():
                item.update(state='ready', received=item['size'])
            elif task and device in task['owners']:
                item.update(state='downloading' if task['busy'] else 'failed', received=task['received'], error=task['error'])
            if op:
                r = self._receipt(op, device, item)
                if r:
                    if not grant or grant['grantId'] != r['grantId']:
                        raise PermissionError('设备授权已变化')
                    item.update({k: r[k] for k in ('state','error','signedSize','signedSha256') if k in r})
                else:
                    item.update(state='unknown', error='未找到安装结果，请核对设备版本')
        return item
