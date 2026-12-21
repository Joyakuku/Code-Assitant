"""Single repository, signed inventory, resumable content-addressed files."""
import base64
from contextlib import closing
import http.client
import os
from pathlib import Path
import shutil
import sqlite3
import threading
import time
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from . import manifest

LATEST = 'https://github.com/' + manifest.REPO + '/releases/latest/download/'
HOSTS = {'github.com', 'release-assets.githubusercontent.com', 'objects.githubusercontent.com'}
NETWORK_ERRORS = (OSError, http.client.HTTPException, TimeoutError)
MIB = 1024 * 1024


def trusted(url):
    parsed = urlsplit(url)
    if parsed.scheme != 'https' or parsed.netloc not in HOSTS or parsed.fragment:
        raise ValueError('更新来源不受信任')
    return url


class Redirects(HTTPRedirectHandler):
    max_redirections = 4

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return super().redirect_request(req, fp, code, msg, headers, trusted(newurl))


def fetch(url, headers):
    request = Request(trusted(url), headers={'User-Agent': 'Code-Assitant-Updater', 'Accept-Encoding': 'identity', **headers})
    try:
        return build_opener(Redirects()).open(request, timeout=15)
    except HTTPError as e:
        if e.code == 304:
            return e
        e.close()
        raise


def read_small(url, limit, etag=''):
    with fetch(url, {'If-None-Match': etag} if etag else {}) as response:
        if response.status == 304 and etag:
            return None, etag
        data = response.read(limit + 1)
        if response.status != 200 or len(data) > limit:
            raise ValueError('更新附件响应异常')
        return data, response.headers.get('ETag', '')


class Cache:
    def __init__(self, directory):
        self.root = Path(directory) / 'releases'
        self.root.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.lock = threading.Lock()
        self.next_check = self.retry = 0
        self.last_attempt = 0
        self.current = None
        with closing(self.db()) as db:
            db.execute('CREATE TABLE IF NOT EXISTS current (id INTEGER PRIMARY KEY, raw BLOB, sig BLOB, etag TEXT)')
        self.load()

    def db(self):
        return sqlite3.connect(self.root / 'state.sqlite', timeout=5, isolation_level=None)

    def load(self):
        with closing(self.db()) as db:
            row = db.execute('SELECT raw,sig,etag FROM current WHERE id=1').fetchone()
        if row and (not self.current or row[:2] != self.current[1:3]):
            self.current = (manifest.verify(*row[:2]), *row)
        return self.current

    def accept(self, raw, sig, etag):
        info = manifest.verify(raw, sig)
        with closing(self.db()) as db:
            db.execute('BEGIN IMMEDIATE')
            prev = db.execute('SELECT raw,sig FROM current WHERE id=1').fetchone()
            if prev and raw != prev[0] and info['seq'] <= manifest.verify(*prev)['seq']:
                raise ValueError('拒绝回退或替换已发布的版本')
            db.execute('INSERT OR REPLACE INTO current VALUES (1,?,?,?)', (raw, sig, etag))
            db.commit()
        self.current = info, raw, sig, etag
        return self.current

    def refresh(self, manual=False):
        with self.lock:
            current = self.load()
            now = time.monotonic()
            if now < self.next_check and (not manual or now - self.last_attempt < 15):
                if self.retry or not current:
                    raise ValueError('更新服务暂不可用，请稍后再试')
                return current
            self.last_attempt = now
            try:
                raw, etag = read_small(LATEST + 'update.json', manifest.LIMIT, current[3] if current else '')
                if raw is not None:
                    # Use only the strictly validated tag to locate the detached
                    # signature. Never follow an unsigned manifest's asset URL.
                    tag = manifest.validate(raw)['tag']
                    sig, _ = read_small(manifest.ROOT + tag + '/update.json.sig', 64)
                    current = self.accept(raw, sig, etag)
            except Exception:
                self.retry = min(3600, (self.retry or 30) * 2)
                self.next_check = time.monotonic() + self.retry
                raise
            self.retry = 0
            self.next_check = time.monotonic() + 6 * 3600
            return current

    def entry(self, platform, channel, check=False, manual=False):
        current = self.refresh(manual) if check else self.load()
        if not current:
            raise ValueError('请先检查版本')
        info, raw, sig, _ = current
        item = next(a for a in info['assets'] if a['platform'] == platform and a['channel'] == channel)
        return dict(item, notes=info['notes'], tag=info['tag'], seq=info['seq'],
                    compatible=item['minProtocol'] <= manifest.PROTOCOL <= item['maxProtocol'],
                    manifest=base64.b64encode(raw).decode(), signature=base64.b64encode(sig).decode())

    def path(self, asset):
        return self.root / (asset['sha256'] + '.pkg')

    def download(self, asset, cancelled=lambda: False, progress=lambda n: None):
        if not asset['compatible']:
            raise ValueError('网关协议不兼容')
        path = self.path(asset)
        if path.is_file() and manifest.digest(path) == asset['sha256']:
            return path
        path.unlink(missing_ok=True)
        # Serialize writers across the CLI and the service, including after a crash.
        with closing(sqlite3.connect(str(path.with_suffix('.lock')), timeout=15)) as lock:
            lock.execute('BEGIN EXCLUSIVE')
            if path.exists() and manifest.digest(path) == asset['sha256']:
                return path
            return self._transfer(asset, path, cancelled, progress)

    def _transfer(self, asset, path, cancelled, progress):
        size = asset['size']
        part = path.with_suffix('.part')
        files = sorted((p for p in self.root.iterdir() if p.suffix in ('.part', '.pkg', '.apk') and p != part),
                       key=lambda p: p.stat().st_mtime)
        total = sum(p.stat().st_size for p in files)
        for old in files:
            if total + size <= 2048 * MIB:
                break
            if old.suffix != '.part' or old.stat().st_mtime < time.time() - 86400:
                total -= old.stat().st_size
                old.unlink(missing_ok=True)
        offset = part.stat().st_size if part.exists() else 0
        if offset >= size:
            part.unlink()
            offset = 0
        if shutil.disk_usage(self.root).free < size - offset + 32 * MIB or total + size > 2048 * MIB:
            raise ValueError('更新缓存空间不足')
        deadline = time.monotonic() + 1800
        headers = {'Range': f'bytes={offset}-'} if offset else {}
        with fetch(asset['url'], headers) as response:
            if response.status == 200:
                offset = 0
            elif not offset or response.status != 206 or response.headers.get('Content-Range') != f'bytes {offset}-{size-1}/{size}':
                part.unlink(missing_ok=True)
                raise ValueError('下载范围已改变，请重新下载')
            if int(response.headers.get('Content-Length', size-offset)) != size - offset:
                part.unlink(missing_ok=True)
                raise ValueError('下载长度不符')
            with part.open('ab' if offset else 'wb') as out:
                while True:
                    if cancelled() or time.monotonic() > deadline:
                        raise InterruptedError()
                    chunk = response.read(min(256 * 1024, size - offset + 1))
                    if not chunk:
                        break
                    offset += len(chunk)
                    if offset > size:
                        raise ValueError('附件超出声明范围')
                    out.write(chunk)
                    progress(offset)
                out.flush()
                os.fsync(out.fileno())
        if offset != size:
            raise OSError('Incomplete transfer')
        if manifest.digest(part) != asset['sha256']:
            part.unlink(missing_ok=True)
            raise ValueError('下载摘要不符')
        if cancelled():
            raise InterruptedError()
        part.replace(path)
        return path
