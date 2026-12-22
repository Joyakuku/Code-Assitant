"""Windows Serve must be paused before a loopback listener is released."""
import json
import subprocess
import sys


def require_paused():
    result = subprocess.run(['tailscale', 'serve', 'status', '--json'], check=True,
                            timeout=10, capture_output=True)
    status = json.loads(result.stdout)
    if not isinstance(status, dict) or any(status.values()):
        raise ValueError('请在 Windows 的 Serve 窗口暂停前台转发，核对其他映射后再切换')


def foreground(port):
    # Keep this foreground command attached to its own console, just like
    # manual installation. Do not leave a persistent --bg TCP mapping.
    require_paused()
    return subprocess.Popen(['tailscale', 'serve', '--https=443', f'http://127.0.0.1:{port}'],
                            creationflags=subprocess.CREATE_NEW_CONSOLE)


def check_mapping(origin, port):
    """Display-only check. Never pause or mutate an existing foreground rule."""
    if getattr(sys, 'frozen', False):
        from .auto_serve import configuration
        config = configuration()
    else:
        result = subprocess.run(['tailscale', 'serve', 'status', '--json'], check=True,
                                timeout=8, capture_output=True)
        config = json.loads(result.stdout)
    verify_mapping(config, origin, port)


def verify_mapping(config, origin, port):
    host = origin.removeprefix('https://') + ':443'
    rules = [config, *config.get('Foreground', {}).values()]
    mapped = []
    for rule in rules:
        if rule.get('AllowFunnel', {}).get(host):
            raise ValueError('禁止公网转发')
        route = rule.get('Web', {}).get(host, {}).get('Handlers', {}).get('/')
        if route:
            mapped.append(route.get('Proxy'))
    if mapped != [f'http://127.0.0.1:{port}']:
        raise ValueError('请核对当前 Serve 转发端口')
