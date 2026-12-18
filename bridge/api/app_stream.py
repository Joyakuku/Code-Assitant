"""Fixed HTTPS routes behind the normal Serve, device, origin and CSRF checks."""
import json
import os
import select
import socket
import time

from bridge.api import websocket

FIELDS = {'challenge': {'app','operation','window','key','levels','codec'},
          'start': {'challenge','signature'}, 'status': {'operation'},
          'remove': {'app'}, 'quality': {'ticket','mode'}, 'stop': {'operation'},
          'permit': {'ticket','scope','width','height'},
          'resize': {'ticket','resizeKey','width','height','deadline'},
          'unfollow': {'ticket','resizeKey'},
          'grant': {'ticket','challenge','signature'},
          'pointer': {'ticket','access','seq','kind','x','y','deadline'},
          'release': {'ticket','access'},
          'renew-control': {'ticket','slow','idr','displayHz','decoded','access'},
          'renew': {'ticket','slow','idr','displayHz','decoded'}}


def _input(handler, streams, owner, csrf, valid):
    handler.check_request(True)
    protocol = 'cmb-input-v1'
    accept = websocket.accept_key(handler.headers, protocol, csrf)
    headers = handler.headers
    tickets = headers.get_all('X-Stream-Ticket', [])
    keys = headers.get_all('X-Stream-Access', [])
    if len(tickets) != 1 or len(keys) != 1 or headers.get_all('X-CSRF-Token', []) != [csrf]:
        raise PermissionError('控制通道无效')
    item, pointer = streams.attach_input(owner, tickets[0], keys[0],
                                         lambda: handler.connection.shutdown(socket.SHUT_RDWR))
    try:
        handler.connection.settimeout(4)
        websocket.upgrade(handler, accept, protocol)
        handler._transport_written = True
        handler.wfile.write(websocket.frame(1, b'0,0'))
        credit, last = 24., time.monotonic()
        while streams.input_current(item, pointer) and valid():
            opcode, raw = websocket.read_frame(handler.rfile, 256)
            now = time.monotonic()
            credit = min(24., credit + (now-last)*150) - 1
            last = now
            if credit < 0 or opcode == 8:
                break
            if opcode == 9:
                handler.wfile.write(websocket.frame(10, raw))
                continue
            if opcode != 1 or not valid():
                break
            event = json.loads(raw.decode('ascii'))
            if (not isinstance(event, list) or len(event) != 5 or type(event[1]) is not str
                    or any(type(event[k]) is not int for k in (0,2,3,4))
                    or not 1 <= event[0] <= 2**53 or not 1 <= event[4] <= 2**53
                    or max(abs(event[2]), abs(event[3])) > 4096):
                break
            started = time.monotonic_ns()
            streams.input_event(item, pointer, *event)
            elapsed = (time.monotonic_ns() - started) // 1000
            handler.wfile.write(websocket.frame(1, f'{event[0]},{elapsed}'.encode()))
    except (OSError, EOFError, ValueError, RecursionError, KeyError, TypeError):
        pass
    finally:
        streams.detach_input(item, pointer)


def serve(handler, path, auth, write):
    server = handler.server
    streams = server.streams
    if (not streams or '?' in handler.path or not auth.get('trustedDevice') or auth.get('source')!='tailscale'
            or '-HarmonyOS ' not in handler.headers.get('User-Agent','')):
        raise PermissionError('需要已授权平板')
    token = handler.token()
    owner = server.auth.key(token)
    ip = handler.client()['ip']
    csrf = auth['csrf']
    def valid():
        live = server.auth.get(token)
        return (live and live.get('ip')==ip and live.get('csrf')==csrf and live.get('trustedDevice') and
                live.get('source')=='tailscale' and
                server.auth.permitted(ip) and not server.updates_closed.is_set())
    if not valid():
        raise PermissionError('工作台授权已失效')
    if path == '/api/app-stream/input' and not write and handler.command == 'GET':
        return _input(handler, streams, owner, csrf, valid)
    if path == '/api/app-stream/media' and not write and handler.command=='GET':
        tickets = handler.headers.get_all('X-Stream-Ticket',[])
        if len(tickets)!=1:
            raise PermissionError('观看已失效')
        geometry = handler.headers.get_all('X-Window-Geometry', [])
        if geometry not in ([], ['1']):
            raise ValueError('窗口尺寸协议无效')
        item = streams.media(owner,tickets[0],geometry=bool(geometry))
        fd = item['media_fd']
        try:
            handler.close_connection = True
            handler.send_response(200)
            handler.headers_common()
            handler.send_header('Content-Type','application/octet-stream')
            handler.send_header('X-Accel-Buffering','no')
            handler.send_header('Connection','close')
            handler.end_headers()
            handler._transport_written = True
            handler.connection.setsockopt(socket.SOL_SOCKET,socket.SO_SNDBUF,131072)
            handler.connection.settimeout(.6)
            # Static windows can stay silent indefinitely. Observe the Serve
            # connection itself so a surviving control stream cannot keep
            # capture alive after the media reader has gone away.
            events = select.poll()
            events.register(fd, select.POLLIN)
            events.register(handler.connection, select.POLLRDHUP)
            # One bounded staging allocation per stream, reused after each synchronous send.
            staging = memoryview(bytearray(65536))
            while streams.valid(item):
                ready = events.poll(250)
                if any(descriptor != fd for descriptor, _ in ready):
                    break
                if not ready:
                    continue
                size = os.readv(fd,[staging])
                if not size or not streams.valid(item):
                    break
                start = time.monotonic()
                handler.wfile.write(staging[:size])
                wait = time.monotonic()-start
                item['send_peak'] = max(item.get('send_peak', 0), round(wait*1000000))
                if wait >= .012:
                    item['blocked'] = min(2, item.get('blocked', 0)+1)
                if wait > .02:
                    item['slow'] = True
        except (OSError,ValueError):
            pass
        finally:
            try:
                os.close(fd)
            finally:
                streams.close(item)
        return
    if path != '/api/app-stream':
        raise ValueError('无效的串流请求')
    if not write:
        return handler.output(200,dict(protocol=1,apps=streams.registry.catalog()))
    data = handler.read_json()
    if not isinstance(data, dict):
        raise ValueError('串流操作无效')
    action = data.get('action')
    if (not isinstance(action,str) or action not in FIELDS or set(data) != FIELDS[action]|{'action'} or
            any(not isinstance(v,str) or len(v)>512 for k,v in data.items() if k not in ('levels','slow','idr','displayHz','decoded','width','height','seq','x','y','deadline'))):
        raise ValueError('串流操作无效')
    if action == 'permit' and (type(data['width']) is not int or type(data['height']) is not int or
            not ((data['scope'] in ('fit','follow') and 1<=data['width']<=16384 and 1<=data['height']<=16384) or
                 (data['scope'] in ('restore','mouse') and data['width']==data['height']==0))):
        raise ValueError('窗口权限无效')
    if action == 'resize' and (any(type(data[k]) is not int for k in ('width','height','deadline')) or
            not 1<=data['width']<=16384 or not 1<=data['height']<=16384 or not 1<=data['deadline']<=2**53):
        raise ValueError('窗口尺寸无效')
    if action == 'pointer' and (any(type(data[k]) is not int for k in ('x','y','seq','deadline')) or
            not 1<=data['seq']<=2**53 or not 1<=data['deadline']<=2**53 or max(abs(data['x']),abs(data['y']))>4096):
        raise ValueError('鼠标事件无效')
    if action in ('renew','renew-control') and (type(data['slow']) is not bool or type(data['idr']) is not bool or
            type(data['displayHz']) is not int or not 1<=data['displayHz']<=480 or
            type(data['decoded']) is not int or not 0<=data['decoded']<=2**53):
        raise ValueError('反馈无效')
    if not valid():
        raise PermissionError('工作台授权已失效')
    if action == 'challenge':
        result = streams.challenge(owner,server.auth.session_sync['gatewayId'],data)
    elif action == 'start':
        result = streams.start(owner,data,valid)
    else:
        result = streams.control(owner,data)
    return handler.output(200,result)
