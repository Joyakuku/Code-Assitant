"""User-authorized niri window sizing and relative Wayland pointer gestures."""
from contextlib import contextmanager, ExitStack, suppress
import json
import os
import socket
import struct
import time

from . import window_source as source


def _message(obj, opcode, *args):
    return struct.pack('=II' + 'I'*len(args), obj, ((8+4*len(args)) << 16) | opcode,
                       *(v & 0xffffffff for v in args))


def _read(sock, size):
    buf = bytearray()
    while len(buf) < size:
        block = sock.recv(size-len(buf))
        if not block:
            raise ConnectionError('Wayland closed')
        buf.extend(block)
    return bytes(buf)


class DesktopChecks:
    """Keep the buses, never cache the answers. Fail closed on broker errors."""
    def __init__(self):
        try:
            from gi.repository import Gio, GLib
            self.gio, self.glib = Gio, GLib
            self.system = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
            self.user = Gio.bus_get_sync(Gio.BusType.SESSION, None)
            self.login = self.session()
            self.unit = None
        except Exception as exc:
            raise ValueError('无法验证图形会话') from exc

    def call(self, bus, dest, path, interface, method, arg):
        try:
            return bus.call_sync(dest, path, interface, method, self.glib.Variant('(s)', (arg,)),
                                 None, self.gio.DBusCallFlags.NO_AUTO_START, 120, None).unpack()[0]
        except self.glib.Error as exc:
            raise ValueError('桌面状态无法核对') from exc

    def session(self):
        return self.call(self.system, 'org.freedesktop.login1', '/org/freedesktop/login1',
                         'org.freedesktop.login1.Manager', 'GetSession', 'auto')

    def unlocked(self):
        props = self.call(self.system, 'org.freedesktop.login1', self.login,
                          'org.freedesktop.DBus.Properties', 'GetAll', 'org.freedesktop.login1.Session')
        if (props.get('Active') is not True or props.get('LockedHint') is not False
                or props.get('Type') != 'wayland' or props['User'][0] != os.getuid()
                or self.login != self.session()):
            raise PermissionError('图形会话不可用')

    def service(self, pid):
        if self.unit is None:
            self.unit = self.call(self.user, 'org.freedesktop.systemd1', '/org/freedesktop/systemd1',
                                  'org.freedesktop.systemd1.Manager', 'GetUnit', 'niri.service')
        for interface, key, expected in [('Unit','ActiveState','active'), ('Service','MainPID',pid)]:
            try:
                value = self.user.call_sync('org.freedesktop.systemd1', self.unit,
                    'org.freedesktop.DBus.Properties', 'Get',
                    self.glib.Variant('(ss)', ('org.freedesktop.systemd1.'+interface, key)),
                    None, self.gio.DBusCallFlags.NO_AUTO_START, 120, None).unpack()[0]
            except self.glib.Error as exc:
                raise ValueError('无法验证合成器') from exc
            if value != expected:
                raise PermissionError('合成器已切换')


class Pointer:
    """Minimal wl_registry + wlr virtual pointer v1. No seat or output binding."""
    interface = b'zwlr_virtual_pointer_manager_v1\0'

    def __init__(self, owner):
        self.desktop = DesktopChecks()
        self.ipc = self.reader = None
        self.sock = socket.socket(socket.AF_UNIX)
        try:
            self.sock.settimeout(.25)
            self.sock.connect(os.path.join(os.environ['XDG_RUNTIME_DIR'], os.environ['WAYLAND_DISPLAY']))
            pid, uid, _ = struct.unpack('=3i',self.sock.getsockopt(socket.SOL_SOCKET,socket.SO_PEERCRED,12))
            if (pid,uid) != (owner,os.getuid()):
                raise ValueError('图形会话已切换')
            # display=1, registry=2, sync=3, manager=4, pointer=5.
            name = self._send(_message(1,1,2))
            if not name:
                raise ValueError('当前桌面没有虚拟鼠标')
            interface = self.interface
            bind = _message(2,0,name,len(interface),*struct.unpack('=8I',interface),1,4)
            self._send(bind + _message(4,0,0,5))
            self.ipc, self.peer = source.compositor()
            if self.peer != owner:
                raise PermissionError('合成器已切换')
            self.ipc.settimeout(.12)
            self.reader = self.ipc.makefile('rb')
        except BaseException:
            self.close()
            raise

    def close(self):
        self.sock.close()
        if self.ipc is not None:
            # Wake a blocked reader before closing its buffered file.
            with suppress(OSError):
                self.ipc.shutdown(socket.SHUT_RDWR)
            self.ipc.close()
        if self.reader is not None:
            self.reader.close()

    def _send(self, payload):
        # Wait for the sync callback and its deletion before reusing id 3.
        self.sock.sendall(payload+_message(1,0,3))
        name = None
        done = False
        for _ in range(512):
            obj, tag = struct.unpack('=II',_read(self.sock,8))
            size, opcode = tag >> 16, tag & 65535
            if not 8 <= size <= 4096 or size % 4:
                break
            body = _read(self.sock,size-8)
            if (obj,opcode)==(1,0):
                break
            if (obj,opcode)==(2,0) and len(body)>=12:
                key,length = struct.unpack_from('=II',body)
                if length==len(self.interface) and body[8:8+length]==self.interface:
                    name = key
            if (obj,opcode)==(3,0):
                done = True
            if done and (obj,opcode)==(1,1) and body==struct.pack('=I',3):
                return name
        raise ValueError('无法确认鼠标事件')

    @staticmethod
    def gesture(kind, x, y):
        now = time.monotonic_ns()//1000000
        frame = _message(5,4)
        button = 273 if kind=='right' else 272
        def press(value):
            return _message(5,2,now,button,value)+frame
        if kind=='center' and x==y==0:
            return _message(5,1,now,1,1,2,2)+frame
        if kind in ('left','right') and x==y==0:
            return press(1)+press(0)
        if kind=='scroll' and x==0 and 1<=abs(y)<=8:
            return _message(5,5,0)+_message(5,7,now,0,y*15*256,y)+frame
        if kind in ('move','drag') and 0<max(abs(x),abs(y))<=4096:
            move = _message(5,0,now,x*256,y*256)+frame
            # A network round trip must never separate down and up.
            return press(1)+move+press(0) if kind=='drag' else move
        raise ValueError('不支持的鼠标手势')

    def send(self, payload):
        self._send(payload)


def _request(sock, reader, request):
    sock.sendall(json.dumps(request,separators=(',',':')).encode()+b'\n')
    response = json.loads(reader.readline(2097152))
    if not isinstance(response,dict) or 'Ok' not in response:
        raise ValueError('桌面拒绝操作')
    return response['Ok']


@contextmanager
def _target(app, pin, identity, current, pointer=None):
    owner, wid, pid, birth = identity
    with ExitStack() as stack:
        if pointer is None:
            source.unlocked()
            sock, peer = source.compositor()
            stack.enter_context(sock)
            reader = stack.enter_context(sock.makefile('rb'))
        else:
            pointer.desktop.unlocked()
            sock, peer, reader = pointer.ipc, pointer.peer, pointer.reader
            source._verify_compositor(peer, os.getuid(), pointer.desktop.service)
        def query(request):
            return _request(sock,reader,request)
        def check():
            if (owner!=peer or source.installed(app)!=pin or source.process(pid)!=(birth,pin)
                    or not current()):
                raise PermissionError('控制对象已变化')
        check()
        if query('OverviewState')['OverviewState']['is_open']:
            raise ValueError('请退出桌面概览')
        rows = query('Windows')['Windows']
        row = next((w for w in rows if w['id']==wid and w['pid']==pid
                    and w['app_id'] in source.APPS[app][2]),None)
        if not row:
            raise ValueError('原窗口已关闭')
        def action(name, **params):
            check()
            if query({'Action':{name:dict(id=wid,**params)}})!='Handled':
                raise ValueError('窗口操作未确认')
        yield row,query,action,check


def enable(app, pin, identity, current):
    with _target(app,pin,identity,current) as (row,_,action,check):
        pointer = Pointer(identity[0])
        try:
            check()
            if not row['is_focused']:
                action('FocusWindow')
            return pointer
        except BaseException:
            pointer.close()
            raise


def send(app, pin, identity, current, pointer, payload, *, center=False):
    with _target(app,pin,identity,current,pointer) as (row,query,action,check):
        if not row['is_focused']:
            raise PermissionError('窗口失去焦点')
        if center:
            # With no wl_output binding, niri uses the global output bounds.
            # Don't guess which head contains the window.
            if len([o for o in query('Outputs')['Outputs'].values() if o.get('logical')])!=1:
                raise ValueError('多屏无法确定中心')
            action('CenterWindow')
        check()
        pointer.send(payload)


def resize(app, pin, identity, current, original, width, height, remember):
    with _target(app,pin,identity,current) as (row,query,action,check):
        w,h = row['layout']['window_size']
        if not all(type(v) is int and 1<=v<=16384 for v in (w,h)):
            raise ValueError('无法核对原尺寸')
        if width:
            workspace = next((ws for ws in query('Workspaces')['Workspaces']
                              if ws['id']==row['workspace_id']),None)
            if not workspace:
                raise ValueError('无法核对显示器')
            output = query('Outputs')['Outputs'][workspace['output']]['logical']
            # niri uses logical units. Tiled windows already have the usable
            # column height, including the user's existing gaps and struts.
            cap = min(4096,output['width'])
            high = min(4096,output['height'], output['height'] if row['is_floating'] else h)
            scale = min(cap/width,high/height)
            target = (max(240,round(scale*width)),max(180,round(scale*height)))
            if not original:
                remember((w,h))
        elif original:
            target = original
        else:
            raise ValueError('没有可恢复的窗口尺寸')
        if target[0]!=w:
            action('SetWindowWidth',change={'SetFixed':target[0]})
        if target[1]!=h:
            action('SetWindowHeight',change={'SetFixed':target[1]})
        check()
        if not width:
            # Handled means accepted. Applications can apply the change
            # later or clamp it. Only forget a confirmed restoration.
            until = time.monotonic() + .22
            while True:
                latest = next((r for r in query('Windows')['Windows']
                               if r['id']==identity[1] and r['pid']==identity[2]
                               and r['app_id'] in source.APPS[app][2]),None)
                check()
                if not latest:
                    raise ValueError('原窗口已关闭')
                if tuple(latest['layout']['window_size']) == target:
                    return target,True
                if time.monotonic() >= until:
                    break
                time.sleep(.025)
        return target,False
