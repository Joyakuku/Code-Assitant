"""Windows Serve must be paused before a loopback listener is released."""
import json
import subprocess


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
