#!/usr/bin/env python3
"""Run the desktop bridge with Python 3.9+; no package installation required."""
import argparse
import os
import signal
import socket
import sys
import threading
from contextlib import nullcontext
from pathlib import Path

from bridge.api.httpd import GatewayServer
from bridge.api.tailnet import local_origin
from bridge.app.lifecycle import GatewayControl
from bridge.app.service import Bridge
from bridge.features.notifications.channels import Notifications


ROOT = Path(__file__).resolve().parent


def inherited_listener():
    """Take the single systemd descriptor before opening other resources."""
    if os.environ.get('LISTEN_PID') != str(os.getpid()):
        return None
    if os.environ.get('LISTEN_FDS') != '1':
        raise RuntimeError('私网网关只接受一个监听套接字')
    for key in ('LISTEN_PID', 'LISTEN_FDS', 'LISTEN_FDNAMES'):
        os.environ.pop(key, None)
    os.set_inheritable(3, False)
    return socket.socket(fileno=3)


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(description="Code Assitant · Tailscale Serve 私网网关", allow_abbrev=False)
    parser.add_argument("--config", type=Path, default=ROOT / ".local/config.json")
    parser.add_argument("--port", type=int, default=8787, help="本机健康检查端口")
    parser.add_argument("--ipc-path")
    parser.add_argument("--codex-bin", type=Path)
    parser.add_argument("--codex-home", type=Path, default=Path(os.environ.get("CODEX_HOME", str(Path.home() / ".codex"))))
    parser.add_argument('--origin', help='必须与本机 Tailscale HTTPS 源一致')
    args = parser.parse_args()
    if sys.platform != 'linux':
        parser.error('私网网关需要 Linux SO_PEERCRED')
    with inherited_listener() or nullcontext() as listener:
        start_gateway(args, parser, listener)


def start_gateway(args, parser, listener):
    origin = local_origin()
    if args.origin and args.origin != origin:
        parser.error('仅允许本机 Tailscale Serve 地址')
    if not 1 <= args.port <= 65535:
        parser.error('端口无效')
    os.umask(0o077)
    directory = args.config.resolve().parent
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    config = {'auth': {'mode': 'tailscale'}, 'origins': [origin]}
    bridge = Bridge(args.codex_home, directory, ipc_path=args.ipc_path, codex_bin=args.codex_bin,
                    desktop_account_events=True)
    server = GatewayServer(('127.0.0.1', args.port), bridge, config, ROOT / 'web', directory)
    try:
        path = directory / 'serve.sock'
        if listener is None and path.is_socket():
            with socket.socket(socket.AF_UNIX) as probe:
                probe.settimeout(2)
                try:
                    probe.connect(str(path))
                except ConnectionRefusedError:
                    path.unlink()
                else:
                    raise RuntimeError('已有私网网关运行')
        private = GatewayServer(str(path), bridge, config, ROOT / 'web', directory,
                                shared=server, listener=listener)
        try:
            serve(directory, origin, bridge, server, private)
        finally:
            private.server_close()
            if listener is None:
                path.unlink(missing_ok=True)
    finally:
        server.harness.close()
        server.desktop_sessions.close()
        bridge.close()
        server.server_close()


def serve(directory, origin, bridge, server, private):
    pid_file = directory / 'gateway.pid'
    pid_file.write_text(str(os.getpid()), encoding='utf-8')
    control = GatewayControl(directory)
    notifications = Notifications(bridge, directory, lambda: server.origins, lambda: origin, desktop_sessions=server.desktop_sessions)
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
    worker.start()
    try:
        notifications.start()
        bridge.accounts.monitor.start()
        control.start(server.shutdown, instance_id=server.instance_id, auth=server.auth, account=bridge.account.control,
                      notifications=notifications.control, accounts=bridge.accounts_control, harness=server.harness.control,
                      desktop_sessions=server.desktop_sessions.control, cli_access=bridge.cli_access_control,
                      restart_impact=lambda: {**bridge.restart_impact(server.harness),
                                              **(server.streams.restart_impact() if server.streams else {})})
        server.desktop_sessions.start()
        print(f'Code Assitant Serve {origin}', flush=True)
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        private.shutdown()
        worker.join()
        bridge.accounts.monitor.close()
        notifications.close()
        pid_file.unlink(missing_ok=True)
        control.close()


if __name__ == "__main__":
    main()
