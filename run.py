#!/usr/bin/env python3
"""Run the desktop bridge with Python 3.9+; no package installation required."""
import argparse
import os
import json
import signal
import socket
import sys
import threading
from contextlib import nullcontext
from pathlib import Path

from bridge.api.httpd import GatewayServer
from bridge.api.tailnet import local_origin
from bridge.app.lifecycle import GatewayControl
from bridge.app.upgrade_gate import UpgradeGate
from bridge.app.service import Bridge
from bridge.features.notifications.channels import Notifications


ROOT = (Path(sys.executable).resolve().parent.parent if getattr(sys, 'frozen', False)
        else Path(__file__).resolve().parent)
BOOTSTRAP_PYTHON = sys.executable


def inherited_listener():
    """Take the single systemd descriptor before opening other resources."""
    if sys.platform != 'linux' or os.environ.get('LISTEN_PID') != str(os.getpid()):
        return None
    if os.environ.get('LISTEN_FDS') != '1':
        raise RuntimeError('私网网关只接受一个监听套接字')
    for key in ('LISTEN_PID', 'LISTEN_FDS', 'LISTEN_FDNAMES'):
        os.environ.pop(key, None)
    os.set_inheritable(3, False)
    return socket.socket(fileno=3)


def runtime_parser():
    parser = argparse.ArgumentParser(description="Code Assitant · Tailscale Serve 私网网关", allow_abbrev=False)
    parser.add_argument("--config", type=Path, default=ROOT / ".local/config.json")
    parser.add_argument("--port", type=int, default=8787, help="本机健康检查端口")
    parser.add_argument("--ipc-path")
    parser.add_argument("--codex-bin", type=Path)
    parser.add_argument("--codex-home", type=Path, default=Path(os.environ.get("CODEX_HOME", str(Path.home() / ".codex"))))
    parser.add_argument('--origin', help='必须与本机 Tailscale HTTPS 源一致')
    if sys.platform == 'win32':
        parser.add_argument('--serve-port', type=int, default=8788, help='Windows 本机 Tailscale Serve 转发端口')
    elif sys.platform not in ('linux', 'darwin'):
        parser.error('私网网关支持 Linux、macOS 与 Windows')
    return parser


def launch_args(args):
    argv = ['--port', str(args.port), '--codex-home', str(args.codex_home.resolve())]
    if args.ipc_path:
        argv.extend(['--ipc-path', args.ipc_path if sys.platform == 'win32' else str(Path(args.ipc_path).resolve())])
    if args.codex_bin:
        argv.extend(['--codex-bin', str(args.codex_bin.resolve())])
    if sys.platform == 'win32':
        argv.extend(['--serve-port', str(args.serve_port)])
    if args.origin:
        argv.extend(['--origin', args.origin])
    return argv


def main():
    from bridge.platforms.host import verify
    verify(ROOT)
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8")
    parser = runtime_parser()
    args = parser.parse_args()
    if sys.platform == 'win32' and (not 1 <= args.serve_port <= 65535 or args.serve_port == args.port):
        parser.error('Serve 端口须为 1–65535 且与健康检查端口不同')
    with inherited_listener() or nullcontext() as listener:
        start_gateway(args, parser, listener)


def _portable_port(port):
    """Keep the configured loopback port when free. Never evict another listener."""
    with socket.socket() as probe:
        try:
            probe.bind(('127.0.0.1', port))
        except OSError as exc:
            if getattr(exc, 'winerror', None) in (10048, 10013):
                return 0
            raise
    return port


def prepare_windows_root(directory):
    from bridge.platforms.windows.creation_owner import ensure_user_owner
    from bridge.platforms.windows.local_service import directory as private_directory
    ensure_user_owner()
    directory.parent.mkdir(parents=True, exist_ok=True)
    private_directory(directory, create=True)


def start_gateway(args, parser, listener):
    portable = sys.platform == 'win32' and getattr(args, 'auto_serve', False)
    try:
        origin = '' if portable else local_origin()
    except ValueError as exc:
        parser.error(str(exc))
    if args.origin and args.origin != origin:
        parser.error('仅允许本机 Tailscale Serve 地址')
    if not 1 <= args.port <= 65535:
        parser.error('端口无效')
    os.umask(0o077)
    directory = args.config.resolve().parent
    if sys.platform != 'win32' and len(os.fsencode(directory / 'serve.sock')) >= (104 if sys.platform == 'darwin' else 108):
        parser.error('Unix 套接字路径过长，请将仓库移到较短路径或用 --config 指定较短的私有目录下的 config.json')
    if sys.platform == 'win32':
        prepare_windows_root(directory)
    else:
        directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    config = {'auth': {'mode': 'tailscale'}, 'origins': [origin] if origin else []}
    bridge = Bridge(args.codex_home, directory, ipc_path=args.ipc_path, codex_bin=args.codex_bin,
                    desktop_account_events=True)
    port = _portable_port(args.port) if portable else args.port
    server = GatewayServer(('127.0.0.1', port), bridge, config, directory)
    if portable:
        args.port = server.server_port
        args.serve_port = _portable_port(args.serve_port)
    control = GatewayControl(directory)
    try:
        windows = sys.platform == 'win32'
        path = None if windows else directory / 'serve.sock'
        if path is not None and listener is None and path.is_socket():
            with socket.socket(socket.AF_UNIX) as probe:
                probe.settimeout(2)
                try:
                    probe.connect(str(path))
                except ConnectionRefusedError:
                    path.unlink()
                else:
                    raise RuntimeError('已有私网网关运行')
        address = ('127.0.0.1', args.serve_port) if windows else str(path)
        private = GatewayServer(address, bridge, config, directory,
                                shared=server, listener=listener, serve_tcp=windows)
        if portable:
            args.serve_port = private.server_port
        try:
            try:
                version = json.loads((ROOT / 'gateway-version.json').read_text(encoding='utf-8'))['tag']
            except (OSError, KeyError, ValueError, TypeError):
                version = ''
            startup = {'version': version,
                       'root': str(ROOT), 'python': BOOTSTRAP_PYTHON, 'cwd': str(Path.cwd()),
                       'argv': launch_args(args), 'port': args.port, 'servePort': getattr(args, 'serve_port', None),
                       'origin': origin, 'socketActivation': listener is not None,
                       'systemd': bool(os.environ.get('INVOCATION_ID'))}
            trial = os.environ.pop('CODE_ASSITANT_GATEWAY_TRIAL', '')
            # The loopback listener serves only health, including the trial
            # probe. Block new work solely on the private business listener.
            from bridge.resources import gateway_resources_ready
            resources_ready = gateway_resources_ready(ROOT)
            private.upgrade_gate = UpgradeGate(
                server, startup, trial,
                ready=lambda: resources_ready and private.private_ready(server, startup['origin']))
            try:
                from bridge.features.releases.service import Releases
                private.releases = Releases(directory)
                private.releases.start()
            except Exception:
                private.releases = None
                print('版本检查不可用，请用 manage.py check 核对本机环境', file=sys.stderr)
            try:
                serve(directory, origin, bridge, server, private, control,
                      auto_serve=windows and getattr(args, 'auto_serve', False))
            finally:
                if private.releases:
                    private.releases.close()
        finally:
            private.server_close()
            if path is not None and listener is None:
                path.unlink(missing_ok=True)
    finally:
        try:
            server.harness.close()
            server.desktop_sessions.close()
            bridge.close()
        finally:
            server.server_close()
            # A caller may start a replacement as soon as this record vanishes.
            control.close()


def serve(directory, origin, bridge, server, private, control, *, auto_serve=False):
    pid_file = directory / 'gateway.pid'
    pid_file.write_text(str(os.getpid()), encoding='utf-8')
    notifications = Notifications(bridge, directory, lambda: server.origins, lambda: origin, desktop_sessions=server.desktop_sessions)
    maintenance = None
    if sys.platform == 'win32':
        from bridge.app.desktop_maintenance import DesktopMaintenance, ACTIONS
        maintenance = DesktopMaintenance(bridge, server.desktop_sessions, private.upgrade_gate)

    def local_accounts(value):
        if maintenance and value.get('action') in ACTIONS:
            return maintenance.control(value)
        if value.get('action') == 'walletScope':
            from bridge.features.accounts.wallet import local_scope
            return local_scope(server, value)
        return bridge.accounts_control(value)

    def valid_push_session(key):
        with server.auth.lock:
            session = server.auth.sessions.get(key)
            return bool(session and server.auth.valid(session) and server.auth.permitted(session["ip"]))
    notifications.mobile_push.session_valid = valid_push_session
    server.notifications = private.notifications = notifications
    def stop_signal(signum, frame):
        raise KeyboardInterrupt()
    signal.signal(signal.SIGTERM, stop_signal)
    worker = threading.Thread(target=private.serve_forever, daemon=True)
    forwarding = None
    worker.start()
    try:
        notifications.start()
        bridge.accounts.monitor.start()
        control.start(server.shutdown, instance_id=server.instance_id, auth=server.auth, account=bridge.account.control,
                      notifications=notifications.control, accounts=local_accounts, harness=server.harness.control,
                      desktop_sessions=server.desktop_sessions.control, cli_access=bridge.cli_access_control,
                      upgrade=private.upgrade_gate, restart_impact=lambda: {**bridge.restart_impact(server.harness),
                                              **(server.streams.restart_impact() if server.streams else {})})
        server.desktop_sessions.start()
        if maintenance:
            maintenance.start()
        if auto_serve:
            from bridge.app import portable_registration
            if not private.upgrade_gate.trial:
                portable_registration.start(directory, bridge, server.desktop_sessions, upgrade=private.upgrade_gate)
            from bridge.platforms.windows.auto_serve import Forwarding, connect, configuration, available
            def ready():
                nonlocal origin
                verified = local_origin()
                if not origin:
                    if not available(configuration()):
                        raise ValueError('已有其他私网转发')
                    # Admit only the first verified node for this instance.
                    # Both listeners share the same sets. Publish the host last.
                    host = verified.removeprefix('https://')
                    server.secure_hosts.add(host)
                    server.origins.add(verified)
                    server.hosts.add(host)
                    origin = forwarding.origin = private.upgrade_gate.startup['origin'] = verified
                return (worker.is_alive() and private.private_ready(server, origin)
                        and verified == origin)
            forwarding = Forwarding(origin, private.server_port, ready, connect_once=connect)
            private.upgrade_gate.forwarding = forwarding
            forwarding.start()
        print(f'Code Assitant Serve {origin}', flush=True)
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        control.stop_accepting()
        if forwarding:
            forwarding.close()
        private.shutdown()
        worker.join()
        bridge.accounts.monitor.close()
        notifications.close()
        pid_file.unlink(missing_ok=True)


if __name__ == "__main__":
    from bridge.resources import native_gateway_command
    native = native_gateway_command(ROOT)
    if native:
        import subprocess
        sys.exit(subprocess.call([*native, *sys.argv[1:]]))
    main()
