"""niri window identity. No process or compositor calls during catalog reads."""
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import time

from . import window_apps

# The desktop app_id is a hint. Authorization also requires the exact pinned ELF.
APPS = {
    **window_apps.EXTRA,
    'firefox': ('Firefox', '/usr/lib/firefox/firefox', ('firefox', 'org.mozilla.firefox')),
    'mpv': ('mpv', '/usr/bin/mpv', ('mpv', 'io.mpv.Mpv')),
    'mousepad': ('Mousepad', '/usr/bin/mousepad', ('org.xfce.mousepad', 'mousepad')),
    'files': ('文件', '/usr/bin/nautilus', ('org.gnome.Nautilus',)),
    'clocks': ('时钟', '/usr/bin/gnome-clocks', ('org.gnome.clocks',)),
    'calendar': ('日历', '/usr/bin/gnome-calendar', ('org.gnome.Calendar',)),
}


@lru_cache(maxsize=1)
def boot_id():
    return Path('/proc/sys/kernel/random/boot_id').read_text().strip()


def lease_clock():
    # A suspended laptop cannot receive renewals. Keep video PTS and rate
    # sampling on the media clock, but count sleep against authorization.
    return time.clock_gettime(time.CLOCK_BOOTTIME)


def binary(path):
    path = Path(path)
    stat = path.stat()
    if stat.st_uid or stat.st_mode & 0o022 or not os.access(path, os.X_OK) or not path.is_file():
        raise ValueError('无法核验应用安装')
    with path.open('rb') as f:
        if f.read(4) != b'\x7fELF':
            raise ValueError('不允许脚本')
    return [stat.st_dev, stat.st_ino, stat.st_size, stat.st_ctime_ns]


def installed(app):
    if app not in APPS:
        raise ValueError('不在可信应用目录中')
    if app in window_apps.EXTRA:
        window_apps.desktop(app)
    return binary(APPS[app][1])


def process(pid):
    root = Path('/proc') / str(pid)
    if type(pid) is not int or pid <= 1 or root.stat().st_uid != os.getuid():
        raise ValueError('进程归属无法确认')
    return (root/'stat').read_text().rsplit(')', 1)[1].split()[19], binary(root/'exe')


class WindowUnavailable(ValueError):
    def __init__(self, reason, message):
        super().__init__(message)
        self.reason = reason


def _private_file(path, uid):
    info = path.lstat()
    if info.st_uid != uid or info.st_mode & 0o022 or path.is_symlink() or not path.is_file():
        raise ValueError('本地合成器文件不可信')
    return info.st_dev, info.st_ino, info.st_size, info.st_ctime_ns


@lru_cache(maxsize=4)
def _local_digest(path, identity):
    # The monitor rechecks the executable several times per second. Cache
    # only the bytes' digest, keyed by inode, size and ctime, never the PID.
    with path.open('rb') as f:
        if f.read(4) != b'\x7fELF':
            raise ValueError('合成器格式错误')
        f.seek(0)
        digest = hashlib.sha256()
        for block in iter(lambda: f.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def _local_niri(path, uid):
    folder = path.parent
    if (path.name != 'niri' or folder.parent != Path.home()/'.local/lib' or
            not folder.name.startswith('niri-') or folder.resolve(strict=True) != folder):
        raise ValueError('不支持的合成器路径')
    info = folder.stat()
    if info.st_uid != uid or info.st_mode & 0o022 or not os.access(path, os.X_OK):
        raise ValueError('合成器权限异常')
    identity = _private_file(path, uid)
    manifest = folder/'versions.sha256'
    if _private_file(manifest, uid)[2] > 4096:
        raise ValueError('安装摘要异常')
    rows = [line for line in manifest.read_text().splitlines() if line[64:] == '  '+str(path)]
    if rows != [_local_digest(path, identity)+'  '+str(path)] or _private_file(path, uid) != identity:
        raise ValueError('合成器安装已变更')
    return identity


def _verify_compositor(pid, uid, service_check=None):
    if uid != os.getuid() or pid <= 1:
        raise ValueError('合成器用户异常')
    proc = Path('/proc')/str(pid)
    if proc.stat().st_uid != uid:
        raise ValueError('合成器进程归属异常')
    exe = proc/'exe'
    if exe.samefile('/usr/bin/niri'):
        binary('/usr/bin/niri')
        return
    # A local build must be the current session's niri.service main
    # process. A process name, PATH lookup or socket path alone is insufficient.
    if service_check is not None:
        service_check(pid)
    else:
        state = subprocess.check_output(['/usr/bin/systemctl','--user','show','niri.service',
                                         '-p','MainPID','-p','ActiveState'], text=True,
                                        timeout=.6, stderr=subprocess.DEVNULL)
        if not {f'MainPID={pid}', 'ActiveState=active'} <= set(state.splitlines()):
            raise ValueError('合成器服务不匹配')
    path = Path(os.readlink(exe))
    identity = _local_niri(path, uid)
    live = exe.stat()
    if (live.st_dev, live.st_ino, live.st_size, live.st_ctime_ns) != identity:
        raise ValueError('合成器进程已变化')


def compositor():
    conn = socket.socket(socket.AF_UNIX)
    conn.settimeout(.6)
    try:
        conn.connect(os.environ.get('NIRI_SOCKET', ''))
        pid, uid, _ = struct.unpack('3i', conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
        _verify_compositor(pid, uid)
        return conn, pid
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        conn.close()
        raise WindowUnavailable('compositor', '无法核验 niri 图形会话') from exc
    except BaseException:
        conn.close()
        raise


def unlocked():
    value = subprocess.check_output(['/usr/bin/loginctl','show-session','auto','-p','Active','-p','LockedHint',
                                     '-p','Type','-p','User'],timeout=.6,stderr=subprocess.DEVNULL,text=True)
    if not {'Active=yes','LockedHint=no','Type=wayland',f'User={os.getuid()}'} <= set(value.splitlines()):
        raise WindowUnavailable('locked', '请先在电脑解锁当前图形会话')


def windows(app, pin):
    if installed(app) != pin:
        raise ValueError('安装已变化，请重新登记')
    conn, owner = compositor()
    with conn:
        conn.sendall(b'"Windows"\n')
        with conn.makefile('rb') as reader:
            rows = json.loads(reader.readline(2097152))['Ok']['Windows']
    result = []
    for row in rows:
        if row.get('app_id') not in APPS[app][2]:
            continue
        pid, wid = row.get('pid'), row.get('id')
        birth, actual = process(pid)
        if actual != pin or type(wid) is not int or wid <= 0:
            raise WindowUnavailable('identity', '窗口来源不明确')
        title = ' '.join(str(row.get('title') or '').split())[:96]
        result.append(([owner, wid, pid, birth], title))
    return result


def choose(app, pin, selected, current):
    unlocked()
    rows = windows(app, pin)
    if selected:
        if selected not in [identity for identity, _ in rows]:
            raise WindowUnavailable('changed', '窗口已关闭或已变化')
        return [(selected,'')]
    if rows:
        return rows
    if not current() or installed(app) != pin:
        raise ValueError('已撤销')
    command = [APPS[app][1]]
    if app == 'mpv':
        command.extend(['--idle=yes','--force-window=yes','--no-config'])
    child = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, start_new_session=True)
    until = time.monotonic() + 5
    while current() and time.monotonic() < until:
        rows = windows(app,pin)
        if rows:
            if any(row[0][2] != child.pid for row in rows):
                raise WindowUnavailable('changed', '新窗口与启动实例不一致，请重新选择')
            return rows
        if child.poll() is not None:
            break
        time.sleep(.12)
    raise WindowUnavailable('missing', '未确认新窗口，请检查电脑')


# Feedback shares the private duplex socket, never the media byte stream.
# Monotonic timestamp, post-queue input total, encoded total, source ceiling.
FEEDBACK = struct.Struct('!QQQH')
# Opt in at worker creation so an already-running gateway still receives V1.
DETAIL = struct.Struct('!QQQHQQIII')


def metrics(proc):
    pending = getattr(proc,'window_feedback',None)
    if not isinstance(pending,bytearray):
        return {}
    try:
        block = os.read(proc.stdin.fileno(),4096)
    except BlockingIOError:
        block = None
    if block == b'':
        raise BrokenPipeError('feedback closed')
    if block:
        pending.extend(block)
    # Never count a cached interval as another vote. Consume coalesced
    # reports once, exposing only the most recent pair of snapshots.
    stats = {}
    proc.window_span = None
    packet = DETAIL if getattr(proc,'window_detail',False) is True else FEEDBACK
    while len(pending) >= packet.size:
        current = packet.unpack_from(pending)
        del pending[:packet.size]
        prior = proc.window_prior
        proc.window_prior = current
        stats = {}
        proc.window_span = None
        if prior and current[0] > prior[0] and current[1]>=prior[1] and current[2]>=prior[2]:
            scale = 1000000/(current[0]-prior[0])
            proc.window_span = (prior[0], current[0])
            stats = dict(sampled=round((current[1]-prior[1])*scale),
                         encoded=round((current[2]-prior[2])*scale),sourceHz=current[3])
            if packet is DETAIL and current[4]>=prior[4] and current[5]>=prior[5]:
                stats.update(arrivalHz=round((current[4]-prior[4])*scale),
                             invalidPts=current[5]-prior[5],sourceGapUs=current[6],
                             pipelinePeakUs=current[7],pipeWaitUs=current[8])
    if stats and proc.window_prior and time.monotonic_ns()//1000-proc.window_prior[0] <= 2500000:
        return stats
    return {}


def worker(app, pin, identity, generation, codec, level, rate, *, geometry=False):
    import sys
    # Only a private channel inherited from the authorizing process can
    # deliver the identity. A terminal, file or shell pipeline cannot.
    parent, child = socket.socketpair()
    with parent, child:
        # The PipeWire worker needs the host's GI bindings. A frozen program
        # cannot interpret -m, so launch the shipped source with system Python.
        frozen = getattr(sys, 'frozen', False)
        root = Path(sys.executable).resolve().parent.parent if frozen else Path(__file__).resolve().parents[3]
        environment = dict(os.environ)
        if frozen:
            for key in ('PYTHONHOME', 'PYTHONPATH', 'LD_LIBRARY_PATH'):
                environment.pop(key, None)
            if 'LD_LIBRARY_PATH_ORIG' in environment:
                environment['LD_LIBRARY_PATH'] = environment['LD_LIBRARY_PATH_ORIG']
        proc = subprocess.Popen(['/usr/bin/python3' if frozen else sys.executable,
                                 '-B', '-m', 'bridge.platforms.linux.window_video'],
            stdin=child, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0, cwd=root, env=environment)
        try:
            proc.stdin = parent.makefile('wb', buffering=0)
            proc.window_feedback = bytearray()
            proc.window_prior = None
            proc.window_span = None
            proc.window_detail = True
            parent.sendall((json.dumps([app,pin,identity,generation,codec,level,rate,geometry,2])+'\n').encode())
            return proc
        except BaseException:
            proc.kill()
            proc.wait()
            proc.stdout.close()
            if proc.stdin:
                proc.stdin.close()
            raise
