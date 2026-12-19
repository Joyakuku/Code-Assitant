"""Private release routes; local administration never runs in a request."""
import hashlib
import re
import sqlite3
from urllib.parse import parse_qs, urlsplit

from bridge.features.releases import manifest
from bridge.features.releases.cache import NETWORK_ERRORS
from bridge.features.releases.desktop import binding


def serve(handler, path, write, session):
    svc = getattr(handler.server, 'releases', None)
    if svc is None:
        return handler.output(503, {'error': '请在电脑检查更新服务'})
    auth = handler.server.auth
    token = handler.token()
    ip = session['ip']
    device = hashlib.sha256(('release-v1\0' + auth.gateway_id + '\0' + auth.key(token) + '\0' + ip).encode()).hexdigest()[:16]

    def valid():
        current = auth.get(token)
        return bool(current and current['ip'] == ip and auth.permitted(ip))

    try:
        if not write and path == '/api/releases/file':
            return file(handler, svc, device, valid)
        if not write or '?' in handler.path:
            raise ValueError('更新路径无效')
        action = path[len('/api/releases/'):]
        result = svc.request(action, handler.read_json(), device, valid, getattr(handler.server, 'upgrade_gate', None))
        if not valid():
            raise PermissionError('请重新登录')
        return handler.output(200, result)
    except PermissionError:
        return handler.output(403, {'error': '请核对当前登录和设备更新授权'})
    except (ValueError, RecursionError):
        return handler.output(409, {'error': '更新请求或版本校验失败，请重新检查版本'})
    except NETWORK_ERRORS + (sqlite3.Error,):
        if handler._transport_status:
            handler.close_connection = True
            return
        return handler.output(503, {'error': '电脑暂时无法获取更新，请稍后再试'})


def file(handler, service, device, valid):
    query = parse_qs(urlsplit(handler.path).query, keep_blank_values=True, strict_parsing=True)
    if (any(len(v) != 1 for v in query.values()) or set(query) not in
            ({'seq', 'channel'}, {'seq', 'channel', 'operation'})):
        raise ValueError('更新附件参数无效')
    local = query['channel'][0] == 'local'
    args = dict(platform='android', channel=query['channel'][0])
    if local:
        args['operation'] = query.get('operation', [''])[0]
    item = service.request('status', args, device, valid)
    if (not item['authorized'] or not item['compatible'] or str(item['seq']) != query['seq'][0] or
            item['state'] != ('installed' if local else 'ready')):
        raise PermissionError()
    grant = binding(service.cache, device, 'android') if local else None
    path = service.signed_path(args['operation']) if local else service.cache.path(item)
    size = item['signedSize' if local else 'size']
    sha = item['signedSha256' if local else 'sha256']
    if path.stat().st_size != size or manifest.digest(path) != sha:
        path.unlink(missing_ok=True)
        raise ValueError('缓存已改变')
    etag = '"' + sha + '"'
    header = handler.headers.get('Range') if handler.headers.get('If-Range', etag) == etag else None
    start, end = 0, size - 1
    if header is not None:
        match = re.fullmatch(r'bytes=(\d{1,12})-(\d{0,12})', header)
        if match:
            start, end = int(match[1]), min(end, int(match[2] or end))
        if not match or start > end:
            return handler.output(416, {'error': '下载范围无效'})
    if not valid() or local and not grant:
        raise PermissionError()
    with path.open('rb') as stream:
        stream.seek(start)
        remaining = end - start + 1
        handler._transport_status = 206 if header else 200
        handler.send_response(handler._transport_status)
        handler.send_header('Content-Type', 'application/vnd.android.package-archive')
        handler.send_header('Content-Disposition', 'attachment; filename="Code-Assitant.apk"')
        handler.send_header('Content-Length', str(remaining))
        handler.send_header('X-Content-Type-Options', 'nosniff')
        handler.send_header('Accept-Ranges', 'bytes')
        handler.send_header('Cache-Control', 'private, no-store')
        handler.send_header('ETag', etag)
        if header:
            handler.send_header('Content-Range', f'bytes {start}-{end}/{size}')
        handler.end_headers()
        while remaining:
            if not valid() or local and binding(service.cache, device, 'android') != grant:
                handler.close_connection = True
                return
            part = stream.read(min(256 * 1024, remaining))
            if not part:
                handler.close_connection = True
                return
            handler.wfile.write(part)
            remaining -= len(part)
        handler._transport_written = True
