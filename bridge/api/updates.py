"""Authenticated invalidations; data and mutations stay on their existing routes."""
import hmac
import json
import re
import select
import struct
import threading
import time

from bridge.api import websocket, session_resume
from bridge.api.update_sources import source_for

PATH = '/api/updates'

PROTOCOL = 'bridge.updates.v1'
EVENT_TYPE = 'text/event-stream'
MAX_BODY = 60000
UUID = re.compile(r'[0-9a-f-]{36}')
PROVIDERS = {'codex', 'claude', 'deepseek', 'zcode', 'antigravity'}
KINDS = {
    'tasks': set(), 'clients': set(), 'notifications': set(), 'quota-continuation': set(), 'display-preferences': set(), 'activity': {'hosts'},
    'list': {'provider', 'entry'}, 'local-list': {'provider', 'entry'},
    **{kind: {'provider', 'entry', 'host', 'id'} for kind in ('session', 'queue', 'agents', 'side-directory')},
    'terminal': {'provider', 'entry', 'host', 'id', 'terminal', 'mode'},
}


def _string(value, limit):
    return isinstance(value, str) and 0 < len(value) <= limit and all(ord(c) >= 32 for c in value)


def parse_specs(body):
    values = body.get('specs') if isinstance(body, dict) and set(body) == {'specs'} else None
    if not isinstance(values, list) or not 1 <= len(values) <= 16:
        raise ValueError('Invalid update subscription count')
    background_targets = []
    for spec in values:
        kind = spec.get('kind') if isinstance(spec, dict) else None
        fields = set(spec) if isinstance(spec, dict) else set()
        if 'background' in fields:
            background_targets.append(spec)
            if (kind != 'session' or spec['background'] is not True or 'continuity' in fields or
                    len(background_targets) > 2 or spec.get('provider') not in ('codex', 'deepseek')):
                raise ValueError('Invalid background target')
            fields.remove('background')
            if 'parent' in fields:
                if spec['provider'] != 'codex' or not isinstance(spec['parent'], str) or not UUID.fullmatch(spec['parent']):
                    raise ValueError('Invalid background parent')
                fields.remove('parent')
        if 'continuity' in fields:
            ticket = spec['continuity']
            if (kind != 'session' or spec.get('provider') != 'codex' or spec.get('host') != 'local'
                    or spec.get('entry') != '' or not isinstance(ticket, str) or not re.fullmatch('[a-f0-9]{32}', ticket)):
                raise ValueError('Invalid continuity ticket')
            fields.remove('continuity')
        if not isinstance(kind, str) or kind not in KINDS or fields != KINDS[kind] | {'kind'}:
            raise ValueError('Invalid update subscription')
        if kind in ('tasks', 'clients', 'notifications', 'quota-continuation', 'display-preferences'):
            continue
        if kind == 'activity':
            groups = spec['hosts']
            if (not isinstance(groups, dict) or not 1 <= len(groups) <= 20 or
                    any(not _string(host, 256) or not isinstance(ids, list) or len(ids) > 500 or
                        any(not isinstance(sid, str) or not UUID.fullmatch(sid) for sid in ids)
                        for host, ids in groups.items())):
                raise ValueError('Invalid update activity scope')
            spec['hosts'] = {host: sorted(set(ids)) for host, ids in sorted(groups.items())}
            continue
        provider, entry = spec['provider'], spec['entry']
        if not isinstance(provider, str) or provider not in PROVIDERS or not isinstance(entry, str):
            raise ValueError('Invalid update provider')
        if provider == 'codex':
            if entry and not (_string(entry, 256) and (entry == 'desktop' or entry.startswith(('codex:', 'wsl:')))):
                raise ValueError('Invalid Codex entry')
        elif entry and not (provider in ('claude', 'deepseek') and re.fullmatch(provider + ':[0-9a-f]{32}', entry)):
            raise ValueError('Invalid desktop entry')
        if kind == 'local-list' and (provider != 'codex' or entry):
            raise ValueError('Invalid local directory')
        if kind in ('list', 'local-list'):
            continue
        host, sid = spec['host'], spec['id']
        if (not _string(host, 256) or not _string(sid, 512) or
                (provider == 'codex' and (not UUID.fullmatch(sid) or entry and entry != host)) or
                (provider != 'codex' and host != 'local') or
                (kind == 'side-directory' and (provider != 'codex' or
                    not (host == 'local' or re.fullmatch(r'codex:[0-9a-f]{32}', host) and entry == host) or
                    not re.fullmatch(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}', sid))) or
                (kind == 'queue' and provider != 'codex') or
                (kind == 'agents' and provider not in ('codex', 'antigravity'))):
            raise ValueError('Invalid update session scope')
        if kind == 'terminal' and (spec['mode'] not in ('pty', 'command') or
                not isinstance(spec['terminal'], str) or not UUID.fullmatch(spec['terminal'])):
            raise ValueError('Invalid update terminal scope')
    if background_targets and any(spec['kind'] not in ('tasks', 'notifications') and not spec.get('background')
                                  for spec in values):
        raise ValueError('Background subscriptions are read-only')
    if len(background_targets) == 2:
        root, child = sorted(background_targets, key=lambda spec: 'parent' in spec)
        if ('parent' in root or root['id'] != child.get('parent') or root['id'] == child['id']
                or any(root[key] != child[key] for key in ('provider', 'entry', 'host'))):
            raise ValueError('Invalid background conversation pair')
    return values


def serve(handler, write, auth, *, specs=None):
    server = handler.server
    handler.close_connection = True
    supplied = specs is not None
    if not supplied and '?' in handler.path:
        raise ValueError('Update subscriptions do not accept query parameters')
    ws = not supplied and not write and handler.headers.get('Upgrade', '').lower() == 'websocket'
    accept = None
    if ws:
        handler.check_request(True)
        accept = websocket.accept_key(handler.headers, PROTOCOL, auth['csrf'])
    elif not supplied and write:
        sizes = handler.headers.get_all('Content-Length', [])
        if len(sizes) != 1 or not sizes[0].isdigit() or len(sizes[0]) > 5 or not 0 < int(sizes[0]) <= MAX_BODY:
            raise ValueError('Invalid update subscription length')
        try:
            specs = parse_specs(handler.read_json())
        except RecursionError:
            raise ValueError('Invalid update subscription') from None
    elif not supplied:
        if (handler.headers.get('Transfer-Encoding') is not None or
                handler.headers.get_all('Content-Length', []) not in ([], ['0'])):
            raise ValueError('Invalid notification subscription')
        specs = [{'kind': 'notifications'}]
        if server.notifications is None:
            return handler.output(503, {'error': '手机通知暂不可用'})

    if not server.updates.streams.acquire(blocking=False):
        return handler.output(429, {'error': 'Update stream capacity reached'})
    wake = threading.Event()
    sources = []
    try:
        handler.connection.settimeout(5)
        if ws:
            websocket.upgrade(handler, accept, PROTOCOL)
            server.release_request_slot()
            try:
                opcode, raw = websocket.read_frame(handler.rfile, MAX_BODY)
                if opcode != 1:
                    return
                specs = parse_specs(json.loads(raw.decode()))
            except (ValueError, RecursionError):
                _ws_close(handler, 1008)
                return
        if any(spec['kind'] == 'side-directory' for spec in specs) and server.auth.config.get('mode') == 'none':
            return _ws_close(handler, 1008) if ws else handler.output(403, {'error': '侧边聊天需要启用网关密码保护'})
        if any(spec['kind'] == 'terminal' for spec in specs) and server.auth.config.get('mode') == 'none':
            return _ws_close(handler, 1008) if ws else handler.output(403, {'error': '终端需要启用网关密码保护'})
        checkpoints = [spec.pop('continuity', None) for spec in specs]
        token = handler.token()
        owner = server.auth.key(token)
        address = handler.client()['ip']
        try:
            sources = server.updates.acquire(specs, lambda spec: source_for(server, spec, owner), wake, owner=owner)
        except OverflowError:
            return _ws_close(handler, 1013) if ws else handler.output(429, {'error': 'Update source capacity reached'})

        if not ws:
            handler.send_response(200)
            handler.headers_common()
            handler.send_header('Content-Type', EVENT_TYPE)
            handler.send_header('X-Accel-Buffering', 'no')
            handler.send_header('Connection', 'close')
            handler.end_headers()
            server.release_request_slot()

        previous, heartbeat = [0] * len(sources), time.monotonic()
        while not server.updates_closed.is_set() and not server.updates.closed:
            session = server.auth.get(token)
            if (not session or not hmac.compare_digest(session['csrf'], auth['csrf']) or
                    handler.headers.get('Host') not in server.hosts or not server.auth.permitted(address)):
                if ws:
                    _ws_close(handler, 4401)
                break
            wake.clear()
            now = time.monotonic()
            changed, unavailable = [], []
            for index, (_, source) in enumerate(sources):
                revision, failed = source.state
                if revision != previous[index]:
                    previous[index] = revision
                    ticket, checkpoints[index] = checkpoints[index], None
                    # The listener is already installed. Any publication racing
                    # the recheck will still differ from previous on the next pass.
                    if ticket and not failed and server.updates.consume(
                            ticket, owner, specs[index], session_resume.stamp(server, specs[index])):
                        continue
                    (unavailable if failed else changed).append(index)
            if changed or unavailable:
                if not ws and not write:
                    if unavailable:
                        return
                    handler.wfile.write(b'data: changed\n\n')
                    heartbeat = now + 12
                    continue
                data = json.dumps({'changed': changed, 'unavailable': unavailable}, separators=(',', ':')).encode('ascii')
                handler.wfile.write(websocket.frame(1, data) if ws else b'data: ' + data + b'\n\n')
                heartbeat = now + 12
            elif now >= heartbeat:
                handler.wfile.write(websocket.frame(1, b'{"heartbeat":true}') if ws else b': heartbeat\n\n')
                heartbeat = now + 12
            if not _has_input(handler):
                wake.wait(.5)
            closing = False
            while _has_input(handler):
                if not ws:
                    closing = True
                    break
                opcode, payload = websocket.read_frame(handler.rfile, 125)
                if opcode == 9:
                    handler.wfile.write(websocket.frame(10, payload))
                elif opcode == 8:
                    handler.wfile.write(websocket.frame(8, payload))
                    closing = True
                    break
                elif opcode != 10:
                    _ws_close(handler, 1008)
                    closing = True
                    break
            if closing:
                break
    except (OSError, EOFError, ValueError):
        pass
    finally:
        server.updates.release(sources, wake)
        server.updates.streams.release()


def _has_input(handler):
    if select.select([handler.connection], [], [], 0)[0]:
        return True
    if not hasattr(handler.rfile, 'peek'):
        return False
    timeout = handler.connection.gettimeout()
    try:
        handler.connection.setblocking(False)
        return bool(handler.rfile.peek(1))
    except (BlockingIOError, OSError):
        return False
    finally:
        handler.connection.settimeout(timeout)


def _ws_close(handler, code):
    handler.wfile.write(websocket.frame(8, struct.pack('!H', code)))
