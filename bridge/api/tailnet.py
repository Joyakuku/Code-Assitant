"""Only accept requests from the local Linux Tailscale Serve daemon."""
import ipaddress
import json
import re
import socket
import struct
import subprocess


def local_origin():
    status = json.loads(subprocess.check_output(['tailscale', 'status', '--json'], timeout=8))
    name = status['Self']['DNSName'].rstrip('.').lower()
    if not re.fullmatch(r'[a-z0-9-]+\.[a-z0-9-]+\.ts\.net', name):
        raise ValueError('需要本机 Tailscale MagicDNS 域名')
    return 'https://' + name


def credentials(sock):
    return struct.unpack('3i', sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))


def verify_proxy(connection):
    if connection.family != socket.AF_UNIX:
        raise PermissionError('仅允许 Tailscale Serve')
    with socket.socket(socket.AF_UNIX) as daemon:
        daemon.settimeout(2)
        daemon.connect('/run/tailscale/tailscaled.sock')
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
