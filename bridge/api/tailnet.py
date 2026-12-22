"""Only accept requests from the local system Tailscale Serve daemon."""
import ipaddress
import json
import re
import socket
import struct
import subprocess
import sys


def local_origin():
    command, options = 'tailscale', {}
    if sys.platform == 'win32' and getattr(sys, 'frozen', False):
        from bridge.platforms.windows.auto_serve import cli
        command = cli()
        options['creationflags'] = subprocess.CREATE_NO_WINDOW
    try:
        status = json.loads(subprocess.check_output([command, 'status', '--json'], timeout=8, **options))
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        raise ValueError('无法读取 Tailscale 状态，请检查安装、PATH 和登录状态') from exc
    if not isinstance(status, dict) or status.get('BackendState') != 'Running':
        raise ValueError('请先连接 Tailscale 并确认设备已获批准')
    node = status.get('Self')
    name = node.get('DNSName') if isinstance(node, dict) else None
    name = name.rstrip('.').lower() if isinstance(name, str) else ''
    if not re.fullmatch(r'[a-z0-9-]+\.[a-z0-9-]+\.ts\.net', name):
        raise ValueError('需要本机 Tailscale MagicDNS 域名')
    # Fail early on unsupported installations. This never authorizes a connection.
    if sys.platform == 'darwin':
        from bridge.platforms.macos.serve import check_service
        check_service()
    elif sys.platform == 'win32':
        from bridge.platforms.windows.serve import check_service
        check_service()
    return 'https://' + name


def _linux_credentials(sock):
    return struct.unpack('3i', sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))


def verify_proxy(connection):
    if sys.platform == 'win32':
        from bridge.platforms.windows.serve import verify_proxy as verify_windows
        return verify_windows(connection)
    if sys.platform == 'darwin':
        from bridge.platforms.macos.serve import CONTROL_SOCKET as path, credentials
    elif sys.platform == 'linux':
        path, credentials = '/run/tailscale/tailscaled.sock', _linux_credentials
    else:
        raise PermissionError('不支持当前网关平台')
    if connection.family != socket.AF_UNIX:
        raise PermissionError('仅允许 Tailscale Serve')
    with socket.socket(socket.AF_UNIX) as daemon:
        daemon.settimeout(2)
        daemon.connect(path)
        peer = credentials(connection)
        if peer[1] != 0 or peer != credentials(daemon):
            raise PermissionError('无法确认 Tailscale Serve 进程')


def source(headers, hosts):
    forwarded = headers.get('X-Forwarded-Host', '')
    host = forwarded.removesuffix(':443')
    addresses = headers.get_all('X-Forwarded-For', [])
    if (host not in hosts or headers.get_all('Host') not in (['localhost'], [forwarded])
            or headers.get_all('X-Forwarded-Host') != [forwarded]
            or headers.get_all('X-Forwarded-Proto') != ['https']
            or 'Tailscale-Funnel-Request' in headers or len(addresses) != 1 or '%' in addresses[0]):
        raise PermissionError('需要私网 HTTPS 连接')
    try:
        ip = ipaddress.ip_address(addresses[0])
    except ValueError:
        raise PermissionError('来源地址无效') from None
    if ip not in ipaddress.ip_network('100.64.0.0/10') and ip not in ipaddress.ip_network('fd7a:115c:a1e0::/48'):
        raise PermissionError('需要 Tailscale 设备地址')
    headers.replace_header('Host', host)
    return {'ip': str(ip), 'peer': '127.0.0.1', 'source': 'tailscale'}
