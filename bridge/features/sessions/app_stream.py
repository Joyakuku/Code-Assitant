"""Authenticated tablet intent and one non-resumable, foreground-only lease."""
import base64
import hashlib
import json
from contextlib import suppress
import os
from pathlib import Path
import secrets
import subprocess
import tempfile
import threading
import time
import uuid

from bridge.platforms.window_stream import window_host

LEVELS = ((2560,1440,120,50000),(2560,1440,90,35000),(2560,1440,60,24000),
          (1920,1080,120,30000),(1920,1080,90,20000),(1920,1080,60,14000),
          (1920,1080,30,7500),(1280,720,30,4000))
LEASE = 4.0


def pin_id(pin):
    return hashlib.sha256(json.dumps(pin).encode()).hexdigest()


def public_key(encoded):
    raw = base64.b64decode(encoded, validate=True)
    # SubjectPublicKeyInfo, id-ecPublicKey / prime256v1, uncompressed point
    if len(raw) != 91 or not raw.startswith(bytes.fromhex('3059301306072a8648ce3d020106082a8648ce3d03010703420004')):
        raise ValueError('仅支持设备 P-256 公钥')
    return raw


def verify(host, key, message, signature):
    sig = base64.b64decode(signature, validate=True)
    if not 8 <= len(sig) <= 72:
        return False
    return host.verify(key, message, sig)


def store(path, value):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent,mode='w',delete=False) as f:
        json.dump(value,f)
    try:
        os.replace(f.name,path)
    finally:
        with suppress(FileNotFoundError):
            os.unlink(f.name)


class Registry:
    def __init__(self, root, host=None):
        self.host = host or window_host()
        if not self.host.capabilities.watch:
            raise ValueError('当前系统尚不支持单窗口串流')
        self.root = Path(root)/'window-stream'

    def read(self):
        path = self.root/'apps.json'
        return json.loads(path.read_text()) if path.exists() else {}

    def editing(self):
        return self.host.editing(self.root)

    def revision(self, app):
        if app not in self.host.source.APPS:
            raise ValueError('无效的应用标识')
        path = self.root/('revision-'+app+'.json')
        return json.loads(path.read_text()) if path.exists() else ''

    def register(self, app, remove=False, *, mode='replace'):
        if app not in self.host.source.APPS or mode not in ('add','update','replace'):
            raise ValueError('无效的应用标识')
        with self.editing():
            rows = self.read()
            if remove:
                if app not in rows:
                    return '未登记'
                rows.pop(app)
                result = '已移除'
            else:
                pin = self.host.source.installed(app)
                if rows.get(app) == pin:
                    return '已登记'
                if mode == 'add' and app in rows:
                    raise ValueError('安装身份变化，请先核验再明确更新')
                if mode == 'update' and app not in rows:
                    raise ValueError('应用尚未登记')
                result = '已更新' if app in rows else '已新增'
                rows[app] = pin
            # Rotate before writing. An interrupted edit may revoke an intent,
            # but remove + re-add of the same ELF can never resurrect one.
            store(self.root/('revision-'+app+'.json'), secrets.token_hex(16))
            store(self.root/'apps.json', rows)
            if remove or result == '已更新':
                (self.root/('sizes-'+app+'.json')).unlink(missing_ok=True)
            return result

    def window_size(self, app, pin, identity, *, save=None, clear=False):
        # Layout belongs to the exact Linux window, never to the ticket.
        # Nothing in this file grants permission to start, watch or resize.
        if app not in self.host.source.APPS:
            raise ValueError('无效的应用标识')
        path = self.root/('sizes-'+app+'.json')
        with self.editing():
            if not path.exists() and save is None:
                return None
            if self.read().get(app) != pin:
                raise ValueError('应用登记已变化')
            key = pin_id([self.host.source.boot_id(),pin,identity])
            rows = json.loads(path.read_text()) if path.exists() else {}
            if not isinstance(rows,dict):
                raise ValueError('原尺寸记录错误')
            if clear:
                rows.pop(key,None)
                store(path,rows)
                return None
            size = rows.get(key,save)
            if size is None:
                return None
            if (not isinstance(size,(tuple,list)) or len(size)!=2 or
                    any(type(v) is not int or not 1<=v<=16384 for v in size)):
                raise ValueError('原尺寸记录错误')
            if save is not None and key not in rows:
                while len(rows)>=128:
                    del rows[next(iter(rows))]
                rows[key] = size
                store(path,rows)
            return tuple(size)

    def catalog(self, *, discover=False):
        rows = self.read()
        items = []
        for app,(name,_,ids) in self.host.source.APPS.items():
            if app not in rows and not discover:
                continue
            try:
                pin = self.host.source.installed(app)
                reason = '' if app not in rows or rows[app] == pin else '安装身份已变化'
            except (OSError,ValueError):
                if app not in rows:
                    continue
                pin, reason = None, '未安装或来源无法核实'
            item = dict(app=app,name=name,pin=pin_id(rows.get(app, pin)),registered=app in rows,
                        available=bool(pin and rows.get(app)==pin),reason=reason)
            if discover:
                item.update(desktopIds=ids,source='系统安装',verified=bool(pin))
            else:
                item['icon'] = self.host.apps.icon(app)
            items.append(item)
        return items


class Quality:
    def __init__(self, levels):
        self.levels = levels
        self.index = self.bad = self.good = 0
        self.rate = LEVELS[levels[0]][3]
        self.reason = ''
        self.cooldown = 5
        self.quiet = 0
        self.recover = 0
        self.interactive = False

    @classmethod
    def startup(cls, levels):
        # Start within the signed set. A hardware capability bit says
        # nothing about available private-link bandwidth or Surface cadence.
        q = cls(levels)
        q.index = next((i for i, level in enumerate(levels) if level >= 5), len(levels)-1)
        q.rate = min(10000, LEVELS[q.level][3])
        q.reason = '起播'
        return q

    @property
    def level(self):
        return self.levels[self.index]

    def prefer(self, mode):
        if mode not in ('auto','clarity','motion'):
            raise ValueError('无效画质')
        if getattr(self, 'mode', None) == mode:
            return
        current = self.level
        order = (0,3,1,4,2,5,6,7) if mode == 'motion' else (0,1,2,3,4,5,6,7)
        self.levels = [level for level in order if level in self.levels]
        self.index = self.levels.index(current)
        self.mode = mode
        self.good = self.recover = 0
        self.cooldown = 3

    def _lighter(self, hz):
        # Smooth mode interleaves resolutions. Moving from 1080p120 to
        # 1440p90 would increase pixel throughput by a third under pressure.
        width, height, fps, _ = LEVELS[self.level]
        fallback = self.index
        for i in range(self.index + 1, len(self.levels)):
            w, h, f, _ = LEVELS[self.levels[i]]
            if f > fps or w * h * f >= width * height * fps:
                continue
            fallback = i
            if f <= hz + 1:
                break
        return fallback

    def _higher(self, hz):
        w, _, fps, _ = LEVELS[self.level]
        # Smooth order interleaves 1080p and 1440p. Do not step through a
        # higher pixel load and then lower it again to reach the same Hz.
        smooth = any(LEVELS[a][0] < LEVELS[b][0] for a, b in zip(self.levels, self.levels[1:]))
        candidates = [i for i in range(self.index - 1, -1, -1)
                      if fps <= LEVELS[self.levels[i]][2] <= hz + 1]
        if getattr(self,'mode','') == 'clarity':
            wider = [i for i in candidates if LEVELS[self.levels[i]][0] > w]
            if wider:
                return wider[0]
        if smooth:
            for i in candidates:
                width, _, rate, _ = LEVELS[self.levels[i]]
                if width == w and rate > fps:
                    return i
        return candidates[0] if candidates else self.index

    def observe(self, slow, hz, decoded, elapsed, stats, *, lost=False, congested=False):
        # Compare corresponding renewal intervals only. The arrival edges
        # may still differ by network jitter or a few in-flight pictures.
        target = LEVELS[self.level][2]
        threshold = target * .95
        sampled, encoded = stats.get('sampled', 0), stats.get('encoded', 0)
        output = decoded / elapsed
        reason = ''
        if lost:
            reason = '等待关键帧'
            # A broken reference chain after playback began costs every
            # subsequent delta frame. Respond on the first affected interval.
            if not self.bad:
                self.bad = 1
        elif congested:
            reason = '发送阻塞'
            self.bad = max(1, self.bad)
        elif encoded >= threshold and output < target * .85:
            reason = '接收或解码不足'
        elif sampled >= threshold and encoded < target * .85:
            # A partial second at 160 Hz can easily contain 60 samples
            # without covering a full second of 60 Hz output.
            ceiling = stats.get('sourceHz', 0)
            if not ceiling or sampled >= ceiling * .9:
                reason = '编码输出不足'
        full = min(sampled, encoded, output) >= threshold
        self.tick(slow or bool(reason), hz, decoded > 0 or encoded > 0, stats.get('sourceHz', 0),
                  full=full, shortfall=reason, sampled=sampled)

    def tick(self, slow, hz=120, moving=True, source_hz=0, *, full=True, shortfall='', sampled=None):
        # A static document has no new frames. Neither promote on silence
        # nor count the compositor's lack of damage as transport loss.
        limited = LEVELS[self.level][2] > min(hz, source_hz or hz) + 1
        if not slow and (not moving or (not full and sampled is not None and not limited)):
            self.bad = 0
            self.quiet += 1
            if self.quiet > 3:
                self.good = self.recover = 0
            return
        self.quiet = 0
        limit_reason = '采集源刷新率受限' if 0 < source_hz < hz else '屏幕刷新率受限'
        if source_hz:
            hz = min(hz,source_hz)
        slow = slow or limited
        self.bad = self.bad+1 if slow else 0
        if slow and getattr(self,'mode','') == 'motion' and self.bad == 1:
            self.bad = 2
        # A decoder running at its current limit does not establish that
        # enough distinct input buffers exist for the next faster mode.
        candidate = self._higher(hz)
        headroom = sampled is None or sampled >= LEVELS[self.levels[candidate]][2] * .95
        self.good = 0 if slow or not full or not headroom else self.good+1
        # Recover clarity independently when the source lacks headroom
        # for the next frame rate. Never raise bitrate on a quiet window.
        self.recover = 0 if slow or not full else self.recover+1
        if self.bad == 2:
            self.rate = max(2500, self.rate*3//4)
            self.reason = limit_reason if limited else (shortfall or '排队') + '，降低码率'
        if self.bad >= 5:
            lower = self._lighter(hz)
            if lower != self.index:
                self.index = lower
                self.reason = limit_reason if limited else (shortfall or '持续积压') + '，降低档位'
                self.rate = min(self.rate, LEVELS[self.level][3])
                self.cooldown = min(120,self.cooldown*2)
            self.bad = 0
        if self.interactive and not slow:
            self.good = self.recover = 0
            return
        if self.recover >= self.cooldown and self.good < self.cooldown:
            self.rate = min(LEVELS[self.level][3], self.rate * 5 // 4)
            self.reason = '恢复画质'
            self.recover = 0
        if self.good >= self.cooldown:
            self.index = candidate
            # A first stable period at 10 Mbps cannot justify jumping straight
            # to 24–50 Mbps. Increase the budget by at most half per period.
            self.rate = min(LEVELS[self.level][3], self.rate * 3 // 2)
            self.reason = (limit_reason if self.index and LEVELS[self.levels[self.index-1]][2]>hz+1
                           else '链路恢复')
            self.good = self.recover = 0


class Streams:
    def __init__(self, root, host=None):
        self.host = host or window_host()
        self.capabilities = self.host.capabilities
        self.registry = Registry(root, self.host) if self.capabilities.watch else None
        self.lock = threading.RLock()
        self.pending = {}
        self.options = {}
        self.live = None
        self.operations = {}

    def catalog(self):
        return dict(protocol=self.capabilities.protocol, capabilities=self.capabilities.wire(),
                    apps=self.registry.catalog() if self.registry else [])

    def _require_watch(self):
        if not self.capabilities.watch:
            raise PermissionError('当前系统尚不支持单窗口串流')

    def restart_impact(self):
        with self.lock:
            if self.live is None:
                return {}
            # Include opening operations too. Bind the confirmation to the
            # exact operation without disclosing a ticket or window title.
            return {'应用串流': [self.live['op']]}

    def _expire(self):
        now = self.host.source.lease_clock()
        for cache in [self.pending,self.options,self.operations]:
            for k in list(cache):
                if cache[k]['until'] <= now and not (cache is self.operations and self.live and self.live['op']==k):
                    del cache[k]

    def challenge(self, owner, gateway, data):
        self._require_watch()
        with self.lock, self.registry.editing():
            return self._challenge(owner, gateway, data)

    def _challenge(self, owner, gateway, data):
        app = data['app']
        revision = self.registry.revision(app)
        pin = self.registry.read().get(app)
        if not pin or pin != self.host.source.installed(app):
            raise ValueError('请先登记当前安装')
        key = public_key(data['key'])
        selection = data.get('window','')
        op = str(uuid.UUID(data['operation']))
        codec = data['codec']
        levels = data['levels']
        if (codec not in ('hevc','avc') or not isinstance(levels,list) or not 1<=len(levels)<=8 or
                any(type(i) is not int or not 0<=i<len(LEVELS) for i in levels) or len(set(levels))!=len(levels)):
            raise ValueError('无共同解码档位')
        self._expire()
        if len(self.operations) >= 2048:
            raise ValueError('操作过于频繁，请稍后核对')
        opt = self.options.get(selection) if selection else None
        if selection and (not opt or opt['revision'] != revision or (opt['owner'], opt['app'], opt['pin'], opt['key']) !=
                          (owner, app, pin, key)):
            raise ValueError('窗口选择已失效')
        if self.live or op in self.operations or len(self.pending)>=32:
            raise ValueError('已有操作，请核对')
        nonce = secrets.token_hex(24)
        expires = int(time.time()+30)
        message = json.dumps(['view-v1',gateway,owner,app,pin_id(pin),selection,'view-only',op,nonce,
                              expires,codec,levels],separators=(',',':'))
        self.pending[nonce] = dict(revision=revision,gateway=gateway,owner=owner,app=app,pin=pin,key=key,op=op,selected=opt and opt['identity'],
            message=message,until=self.host.source.lease_clock()+30,codec=codec,levels=levels,expires=expires)
        return dict(challenge=nonce,message=message)

    def valid(self, item):
        return self.live is item and item['until'] > self.host.source.lease_clock()

    def close(self, item=None):
        with self.lock:
            if self.live is None or item is not None and self.live is not item:
                return
            old, self.live = self.live, None
            self.operations[old['op']].update(state='closed',until=self.host.source.lease_clock()+3600)
            # Wake the reader even if a worker descendant retains a pipe.
            disconnect = old.pop('disconnect_media', None)
            if disconnect:
                with suppress(OSError):
                    disconnect()
            self._release(old)
            proc = old.get('proc')
            if proc:
                self.host.stop(proc)

    def start(self, owner, data, authorized):
        self._require_watch()
        nonce = data['challenge']
        with self.lock:
            self._expire()
            item = self.pending.get(nonce)
            if not item or item['owner'] != owner or item.get('verifying'):
                raise PermissionError('设备确认无效')
            # Keep the challenge revocable while verification runs outside
            # the lock. A second start cannot claim it concurrently.
            item['verifying'] = True
        try:
            if not verify(self.host, item['key'],item['message'],data['signature']):
                raise PermissionError('设备确认无效')
        except BaseException:
            with self.lock:
                self.pending.pop(nonce, None)
            raise
        app, op = item['app'], item['op']
        def allowed():
            try:
                return (authorized() and self.registry.read().get(app) == item['pin']
                        and self.registry.revision(app) == item['revision'])
            except (ValueError, OSError):
                return False
        with self.lock:
            if (self.pending.pop(nonce, None) is not item or self.live or op in self.operations or
                    len(self.operations)>=2048 or not allowed() or self.host.source.lease_clock()>=item['until'] or
                    time.time() >= item['expires']):
                raise ValueError('操作已失效')
            self.operations[op] = dict(owner=owner,state='opening',until=self.host.source.lease_clock()+3600)
            self.pending.clear()
            self.live = item
            item['until'] = self.host.source.lease_clock()+7
        try:
            if self.host.source.installed(app) != item['pin']:
                raise ValueError('应用安装已变化')
            rows = self.host.source.choose(app,item['pin'],item['selected'],lambda:self.valid(item) and allowed())
            with self.lock:
                if not self.valid(item) or not allowed():
                    raise ValueError('操作已取消')
                if len(rows)>1:
                    choices = []
                    for identity,title in rows[:16]:
                        token = secrets.token_hex(16)
                        self.options[token] = dict(revision=item['revision'],identity=identity,owner=owner,app=app,key=item['key'],pin=item['pin'],
                                                   until=self.host.source.lease_clock()+60)
                        choices.append(dict(window=token,title=title))
                    self.close(item)
                    return dict(windows=choices)
                item.update(allowed=allowed,identity=rows[0][0],target=pin_id(rows[0][0]),token=secrets.token_hex(32),generation=secrets.randbelow(2147483646)+1,
                            quality=Quality.startup(item['levels']),until=self.host.source.lease_clock()+LEASE,slow=False,last=self.host.source.lease_clock())
                item['original'] = self.registry.window_size(app,item['pin'],item['identity'])
                self.operations[op]['state'] = 'ready'
                def watch():
                    try:
                        while self.valid(item) and allowed():
                            if item.get('pointer') and self.host.source.lease_clock()>=item['access_until']:
                                with self.lock:
                                    if item.get('pointer') and self.host.source.lease_clock()>=item['access_until']:
                                        self._release(item)
                            time.sleep(.15)
                    except (OSError,ValueError):
                        pass
                    finally:
                        self.close(item)
                threading.Thread(target=watch,daemon=True).start()
                return dict(ticket=item['token'],target=item['target'],generation=item['generation'],
                            codec=item['codec'],protocol=1,**self._restore_size(item))
        except BaseException as exc:
            with self.lock:
                if self.live is item and isinstance(exc, self.host.source.WindowUnavailable):
                    self.operations[op]['reason'] = exc.reason
                self.close(item)
            raise

    def session(self, owner, token):
        item = self.live
        if (not item or not self.valid(item) or item['owner']!=owner or not item.get('token') or
                not secrets.compare_digest(item['token'],token)):
            raise PermissionError('观看授权已失效')
        if not item['allowed']() or not self.valid(item):
            self.close(item)
            raise PermissionError('设备或应用授权已变化')
        return item

    def media(self, owner, token, *, geometry=False, disconnect=None):
        self._require_watch()
        with self.lock:
            item = self.session(owner,token)
            if 'proc' in item or self.host.source.installed(item['app']) != item['pin']:
                raise PermissionError('不能重连')
            q = item['quality']
            try:
                item['proc'] = self.host.source.worker(item['app'],item['pin'],item['identity'],item['generation'],
                                             item['codec'],LEVELS[q.level][:3],q.rate,geometry=geometry)
                item['media_fd'] = self.host.open_media(item['proc'])
                item['disconnect_media'] = disconnect
            except BaseException:
                self.close(item)
                raise
            return item

    def attach_input(self, owner, ticket, access, disconnect=None):
        self._require_watch()
        with self.lock:
            item = self.session(owner, ticket)
            pointer = item.get('pointer')
            if (not pointer or not item.get('proc') or item['proc'].poll() is not None
                    or not secrets.compare_digest(item['access'], access)
                    or item.get('channel') or item['sequence'] or self.host.source.lease_clock() >= item['access_until']):
                raise PermissionError('鼠标授权无效')
            item.update(channel=pointer, disconnect_input=disconnect)
            return item, pointer

    def input_current(self, item, pointer):
        return (self.valid(item) and item.get('channel') is pointer and item.get('pointer') is pointer
                and self.host.source.lease_clock() < item.get('access_until', 0)
                and item.get('proc') is not None and item['proc'].poll() is None)

    def detach_input(self, item, pointer):
        with self.lock:
            if item.get('channel') is pointer:
                self._release(item)

    def input_event(self, item, pointer, seq, kind, x, y, deadline):
        # Exactly one reader owns this grant. Never hold the lease lock
        # while doing compositor IPC or waiting for the Wayland sync.
        def fresh():
            return (self.input_current(item, pointer) and item['allowed']()
                    and 0 < deadline-time.time()*1000 <= 400
                    and self.input_current(item, pointer))
        with self.lock:
            now = self.host.source.lease_clock()
            credit = min(10., item['credit'] + (now-item['credited'])*120)
            if not self.input_current(item, pointer) or seq != item['sequence']+1 or credit < 1:
                raise PermissionError('鼠标操作过期')
            payload = self.host.controls.Pointer.gesture(kind, x, y)
            item.update(sequence=seq, credit=credit-1, credited=now, input_at=now)
        if not fresh():
            raise PermissionError('控制已失效')
        self.host.controls.send(item['app'], item['pin'], item['identity'], fresh, pointer, payload,
                            center=kind == 'center')
        if not self.input_current(item, pointer):
            raise PermissionError('控制已结束')

    def control(self, owner, data):
        self._require_watch()
        with self.lock:
            action = data['action']
            self._expire()
            if action == 'register':
                raise ValueError('请使用本机登记工具')
            if action == 'remove':
                app = data['app']
                if self.live and self.live['app']==app:
                    self.close()
                self.pending = {n:v for n,v in self.pending.items() if v['app'] != app}
                self.options = {n:v for n,v in self.options.items() if v['app'] != app}
                self.registry.register(app,remove=True)
                return dict(apps=self.registry.catalog())
            if action == 'status':
                result = self.operations.get(data['operation'])
                if not result or result['owner'] != owner:
                    return dict(state='unknown')
                return {k:result[k] for k in ('state','reason') if k in result}
            if action == 'stop':
                op = str(uuid.UUID(data['operation']))
                for nonce, item in list(self.pending.items()):
                    if item['owner']==owner and item['op']==op:
                        del self.pending[nonce]
                if self.live and self.live['owner']==owner and op==self.live['op']:
                    self.close()
                if op not in self.operations:
                    if len(self.operations) >= 2048:
                        raise ValueError('操作过于频繁，请稍后核对')
                    self.operations[op] = dict(owner=owner,state='closed',until=self.host.source.lease_clock()+60)
                return dict(stopped=True)
            item = self.session(owner,data['ticket'])
            if action in ('permit','grant','pointer','release','resize','unfollow'):
                return self._interaction(item,data)
            if action == 'quality':
                item['quality'].prefer(data['mode'])
                return dict(mode=data['mode'])
            if action not in ('renew','renew-control'):
                raise ValueError('未知操作')
            q = item['quality']
            now = self.host.source.lease_clock()
            try:
                stats = self.host.source.metrics(item['proc']) if item.get('proc') else {}
            except OSError:
                self.close(item)
                raise ValueError('编码进程已断开')
            if now-item['last']>=.85:
                previous = item.get('decoded',0)
                count = data['decoded']
                # The worker sends its snapshot *after* reading the last
                # renewal. Pair it with that renewal's decoder delta. Act on
                # current pressure immediately and skip transition intervals.
                interval = item.get('interval')
                before = q.level
                pressure = item['slow'] or data.get('slow') is True
                span = getattr(item.get('proc'), 'window_span', None)
                # Both ends are on Linux CLOCK_MONOTONIC. Reject feedback
                # from a delayed/merged worker read or a missed renewal.
                if (interval and interval[0] == before and stats and span and
                        all(abs(a-b) <= 200000 for a,b in zip(span, interval[3:]))):
                    _, delta, elapsed, _, _ = interval
                    aligned = stats
                else:
                    delta, elapsed, aligned = 0, 1, {}
                q.interactive = (now - item.get('input_at', -10) < 1.25 and
                                 getattr(q, 'mode', 'auto') == 'auto')
                q.observe(pressure, data['displayHz'], delta, elapsed, aligned,
                          lost=bool(data.get('idr') and data.get('slow') and count),
                          congested=item.pop('blocked', 0) >= 2)
                sample_at = time.monotonic_ns() // 1000
                last_at = item.get('sample_at')
                item['interval'] = ((before, count-previous, now-item['last'], last_at, sample_at)
                                    if last_at and before == q.level and count >= previous else None)
                item['sample_at'] = sample_at
                state = (q.level, q.rate, pressure, bool(q.bad), data['displayHz'])
                if state != item.get('reported') or now - item.get('reported_at', 0) >= 15:
                    item.update(reported=state, reported_at=now)
                    import logging
                    logging.getLogger(__name__).info(
                        f"window-adapt level={before} next={q.level} display={data['displayHz']} "
                        f"sampled={aligned.get('sampled',0)} encoded={aligned.get('encoded',0)} "
                        f"decoded={round(delta/elapsed)} slow={int(pressure)} bad={q.bad} good={q.good}")
                item['decoded'] = count
                item.update(last=now,slow=False)
            else:
                item['interval'] = None
                item['sample_at'] = None
            if item.get('proc'):
                if item['proc'].poll() is not None:
                    self.close(item)
                    raise ValueError('窗口已关闭')
                payload = (json.dumps([*LEVELS[q.level][:3],q.rate,bool(data.get('idr'))])+'\n').encode()
                if not self.host.feedback(item['proc'], payload):
                    self.close(item)
                    raise ValueError('编码进程无响应')
            if not self.valid(item):
                self.close(item)
                raise PermissionError('观看授权已到期')
            if item.get('pointer') and self.host.source.lease_clock() >= item['access_until']:
                self._release(item)
            active = bool(action=='renew-control' and item.get('pointer') and
                          secrets.compare_digest(item['access'],data['access']))
            if active:
                item['access_until'] = now+LEASE
            item['until'] = now+LEASE
            return dict(controlling=active,level=q.level,rate=q.rate,reason=q.reason,
                        sendPeakUs=item.pop('send_peak',None),**stats)

    @staticmethod
    def _restore_size(item):
        w,h = item.get('original') or (0,0)
        return dict(restoreWidth=w,restoreHeight=h)

    @staticmethod
    def _release(item):
        item.pop('channel', None)
        disconnect = item.pop('disconnect_input', None)
        if disconnect:
            with suppress(OSError):
                disconnect()
        pointer = item.pop('pointer',None)
        if pointer:
            pointer.close()
        item.pop('access',None)

    def _interaction(self, item, data):
        action = data['action']
        now = self.host.source.lease_clock()
        if action=='release':
            if item.get('access') and secrets.compare_digest(item['access'],data['access']):
                self._release(item)
            return dict(released=True)
        def current():
            return (self.valid(item) and item['allowed']() and item.get('proc') is not None
                    and item['proc'].poll() is None and self.valid(item))
        if not current():
            raise PermissionError('需要活动的观看会话')
        if action=='permit':
            scope, w, h = data['scope'],data['width'],data['height']
            if (scope not in ('mouse','fit','restore','follow') or (scope=='restore' and not item.get('original'))
                    or not (self.capabilities.pointer if scope == 'mouse' else self.capabilities.resize)):
                raise ValueError('当前操作不可用')
            nonce, expiry = secrets.token_hex(24),int(time.time()+30)
            message = json.dumps(['interact-v1',item['gateway'],item['owner'],item['app'],pin_id(item['pin']),
                                  item['op'],item['generation'],item['target'],scope,w,h,nonce,expiry],
                                 separators=(',',':'))
            item['permit'] = (nonce,message,scope,w,h,expiry,now+30)
            return dict(challenge=nonce,message=message)
        args = (item['app'],item['pin'],item['identity'])
        def resize(w, h, permitted, follow):
            def remember(size):
                item['original'] = self.registry.window_size(*args,save=size)
            try:
                target,restored = self.host.controls.resize(*args,permitted,item.get('original'),w,h,remember)
                if restored:
                    item['original'] = self.registry.window_size(*args,clear=True)
                reply = dict(width=target[0],height=target[1],**self._restore_size(item))
                if follow and permitted():
                    # Each size consumes a unique capability bound to this live
                    # window. Neither normal renewal nor a mouse key can resize.
                    item['resize_key'] = reply['resizeKey'] = secrets.token_hex(32)
                    item['resized'] = self.host.source.lease_clock()
                    reply['clock'] = int(time.time()*1000)
                return reply
            except (OSError,ValueError,KeyError,TypeError,subprocess.SubprocessError) as exc:
                raise ValueError('请核对电脑窗口和图形会话') from exc
        if action in ('resize','unfollow'):
            if not item.get('resize_key') or not secrets.compare_digest(item['resize_key'],data['resizeKey']):
                raise PermissionError('持续适配已失效')
            del item['resize_key']
            if action=='unfollow':
                return dict(released=True)
            def timely():
                return current() and 0<data['deadline']-time.time()*1000<=1500
            if now-item['resized'] < .35 or not timely():
                raise PermissionError('尺寸请求已失效')
            return resize(data['width'],data['height'],timely,True)
        if action=='grant':
            permit = item.pop('permit',None)
            if not permit or permit[0]!=data['challenge']:
                raise PermissionError('请重新确认操作')
            _,message,scope,w,h,expiry,until = permit
            def permitted():
                return current() and time.time()<expiry and self.host.source.lease_clock()<until
            if not verify(self.host, item['key'],message,data['signature']) or not permitted():
                raise PermissionError('确认已失效')
            if scope!='mouse':
                item.pop('resize_key',None)
                return resize(w,h,permitted,scope=='follow')
            self._release(item)
            try:
                ptr = self.host.controls.enable(*args,permitted)
                item.update(pointer=ptr,access=secrets.token_hex(32),access_until=self.host.source.lease_clock()+LEASE,
                            sequence=0,credit=10.,credited=self.host.source.lease_clock())
                return dict(access=item['access'],clock=int(time.time()*1000),inputProtocol=1)
            except (OSError,ValueError,KeyError,TypeError,subprocess.SubprocessError) as exc:
                raise ValueError('请核对电脑窗口和图形会话') from exc
        if item.get('channel') or not item.get('access') or not secrets.compare_digest(item['access'],data['access']):
            raise PermissionError('鼠标控制已关闭')
        def fresh():
            return current() and self.host.source.lease_clock()<item['access_until'] and 0<data['deadline']-time.time()*1000<=1200
        try:
            credit = min(10.,item['credit']+(now-item['credited'])*60)
            if data['seq']!=item['sequence']+1 or credit<1 or not fresh():
                raise PermissionError('过期或重复操作')
            payload = self.host.controls.Pointer.gesture(data['kind'],data['x'],data['y'])
            item.update(sequence=data['seq'],credit=credit-1,credited=now)
            item['input_at'] = now
            self.host.controls.send(*args,fresh,item['pointer'],payload,center=data['kind']=='center')
            return dict(seq=data['seq'])
        except (OSError,ValueError,KeyError,TypeError,subprocess.SubprocessError) as exc:
            self._release(item)
            raise PermissionError('鼠标控制已停止') from exc
