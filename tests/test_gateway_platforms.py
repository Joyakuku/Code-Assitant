"""Private Serve transport checks. No system Tailscale login or desktop client."""
from contextlib import nullcontext
import http.client
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch
import uuid

from bridge.api import tailnet
from bridge.api.httpd import GatewayServer
from bridge.platforms.macos import serve as mac
from bridge.platforms.windows import serve as win
from test_private_gateway import HOST, ORIGIN, PROXY_HEADERS, mobile_path, serve_connection

CONFIG = {'auth': {'mode': 'tailscale'}, 'origins': [ORIGIN]}
LOOPBACK = '127.0.0.1'
CLIENT, SERVER = (LOOPBACK, 49999), (LOOPBACK, 8788)


def row(client=CLIENT, server=SERVER, state=5, pid=23):
    return struct.pack('<I4sI4sII', state, socket.inet_aton(client[0]), socket.htons(client[1]),
                       socket.inet_aton(server[0]), socket.htons(server[1]), pid)


def table(*rows):
    return struct.pack('<I', len(rows)) + b''.join(rows)


class TransportChecks(unittest.TestCase):
    @patch('bridge.api.tailnet.subprocess.check_output')
    def test_origin_requires_connected_node_and_supported_service(self, status):
        for value in (None, {}, {'BackendState': 'Stopped', 'Self': {'DNSName': HOST}},
                      {'BackendState': 'Running', 'Self': {'DNSName': 'wrong.example.org'}}):
            status.return_value = json.dumps(value)
            with self.assertRaises(ValueError):
                tailnet.local_origin()
        status.return_value = json.dumps({'BackendState': 'Running', 'Self': {'DNSName': HOST + '.'}})
        with patch.object(sys, 'platform', 'win32'), patch.object(win, '_control', side_effect=OSError):
            with self.assertRaisesRegex(ValueError, 'Get-Service'):
                tailnet.local_origin()
        if hasattr(socket, 'AF_UNIX'):
            with patch.object(sys, 'platform', 'darwin'), patch.object(mac, 'CONTROL_SOCKET', '.tmp/missing-' + uuid.uuid4().hex):
                with self.assertRaisesRegex(ValueError, 'tailscaled.socket'):
                    tailnet.local_origin()
        with patch.object(sys, 'platform', 'linux'):
            self.assertEqual(tailnet.local_origin(), ORIGIN)

    def test_owner_requires_unique_live_client_tuple(self):
        wrong = [row(SERVER, CLIENT), row(('127.0.0.2', CLIENT[1])), row(server=('127.0.0.2', SERVER[1])),
                 row((LOOPBACK, 49998)), row(server=(LOOPBACK, 8789))]
        self.assertEqual(win._owner(table(*wrong, row()), CLIENT, SERVER), 23)
        for data in [b'', table(*wrong), table(row(state=8)), table(row(pid=0)), table(row())[:-1],
                     table(row(), row()), table(row(), row(pid=99))]:
            with self.assertRaises(PermissionError):
                win._owner(data, CLIENT, SERVER)

    def test_unknown_or_disconnected_service_never_authorizes(self):
        conn = Mock(family=socket.AF_INET)
        conn.getpeername.return_value, conn.getsockname.return_value = CLIENT, SERVER
        with patch.object(win, '_control', side_effect=OSError), self.assertRaises(OSError):
            win.verify_proxy(conn)
        with patch.object(win, '_control', return_value=nullcontext(None)), \
                patch.object(win, '_service_pid', return_value=23) as pid, \
                patch.object(win, '_tcp_table', return_value=table(row())), \
                patch.object(win, 'pipe_alive', return_value=True) as alive:
            win.verify_proxy(conn)
            pid.return_value = 22
            with self.assertRaises(PermissionError):
                win.verify_proxy(conn)
            pid.return_value = 23
            alive.side_effect = BrokenPipeError
            with self.assertRaises(BrokenPipeError):
                win.verify_proxy(conn)
            conn.getpeername.return_value = ('192.0.2.1', CLIENT[1])
            with self.assertRaises(PermissionError):
                win.verify_proxy(conn)

    def test_reject_non_loopback_backend(self):
        with self.assertRaises(ValueError):
            GatewayServer(('0.0.0.0', 0), None, CONFIG, serve_tcp=True)

    @unittest.skipUnless(hasattr(socket, 'AF_UNIX'), 'Unix identity gate')
    def test_mac_requires_root_and_matching_control_peer(self):
        conn = Mock(family=socket.AF_UNIX)
        with patch.object(sys, 'platform', 'darwin'), patch.object(socket, 'socket') as sock, \
                patch.object(mac, 'credentials') as credentials:
            credentials.side_effect = [(41, 0, 0), (41, 0, 0)]
            tailnet.verify_proxy(conn)
            sock.return_value.__enter__.return_value.connect.assert_called_once_with('/var/run/tailscaled.socket')
            for peer, control in [((42, 0, 0), (41, 0, 0)), ((41, 501, 20), (41, 501, 20))]:
                credentials.side_effect = [peer, control]
                with self.assertRaises(PermissionError):
                    tailnet.verify_proxy(conn)

    @unittest.skipUnless(sys.platform == 'darwin', 'Darwin kernel credentials')
    def test_darwin_reads_native_credentials_in_both_directions(self):
        with tempfile.TemporaryDirectory(dir='.tmp') as folder, socket.socket(socket.AF_UNIX) as server:
            path = str(Path(folder) / 'control.sock')
            server.bind(path)
            server.listen()
            server.settimeout(5)
            script = """import socket, sys, os
from bridge.platforms.macos.serve import credentials
with socket.socket(socket.AF_UNIX) as client:
    client.connect(sys.argv[1])
    assert credentials(client) == (int(sys.argv[2]), os.geteuid(), os.getegid())
    client.sendall(b'x')
    client.recv(1)
"""
            with subprocess.Popen([sys.executable, '-B', '-c', script, path, str(os.getpid())]) as child:
                with server.accept()[0] as peer:
                    peer.settimeout(3)
                    self.assertEqual(peer.recv(1), b'x')
                    self.assertEqual(mac.credentials(peer), (child.pid, os.geteuid(), os.getegid()))
                    peer.sendall(b'x')
                self.assertEqual(child.wait(timeout=5), 0)

    @unittest.skipUnless(os.name == 'nt', 'Windows named pipe and IPv4 owner table')
    def test_windows_native_pipe_and_distinct_tcp_process(self):
        from multiprocessing.connection import Listener
        from bridge.platforms.windows.zcode_pipe import peer_pid
        name = r'\\.\pipe\gateway-test-' + uuid.uuid4().hex
        with Listener(name, family='AF_PIPE') as listener, patch.object(win, '_CONTROL_PIPE', name), \
                win._control() as pipe, listener.accept() as server:
            self.assertEqual(peer_pid(pipe, server=False), os.getpid())
            self.assertTrue(win.pipe_alive(pipe))
            try:
                self.assertEqual(win._service_pid(pipe), os.getpid())
            except PermissionError:
                # A normal interactive test process is outside service session zero.
                from bridge.platforms.windows.zcode_pipe import _native
                self.assertNotEqual(_native().session, 0)
            server.close()
            with self.assertRaises(OSError):
                win.pipe_alive(pipe)
        with socket.socket() as listener:
            listener.bind((LOOPBACK, 0))
            listener.listen()
            listener.settimeout(5)
            # A Windows venv launcher may start a second interpreter. Require
            # the kernel to identify the process that actually opened the socket.
            script = ("import os, socket, sys; print(os.getpid(), os.getppid(), flush=True); "
                      "socket.create_connection(('127.0.0.1', int(sys.argv[1])), timeout=5).recv(1)")
            with subprocess.Popen([sys.executable, '-B', '-c', script, str(listener.getsockname()[1])],
                                  stdout=subprocess.PIPE) as child:
                with listener.accept()[0] as peer:
                    pid, parent = map(int, child.stdout.readline().split())
                    self.assertIn(child.pid, (pid, parent))
                    self.assertNotEqual(pid, os.getpid())
                    self.assertEqual(win._owner(win._tcp_table(), peer.getpeername(), peer.getsockname()), pid)
                    with patch.object(win, '_control', return_value=nullcontext(None)), \
                            patch.object(win, '_service_pid', return_value=os.getpid()), self.assertRaises(PermissionError):
                        win.verify_proxy(peer)
                self.assertEqual(child.wait(timeout=5), 0)


class NativeGateway(unittest.TestCase):
    def listen(self, address, **options):
        server = GatewayServer(address, None, CONFIG, **options)
        self.addCleanup(server.server_close)
        worker = threading.Thread(target=server.serve_forever, args=(.02,), daemon=True)
        worker.start()
        self.addCleanup(worker.join)
        self.addCleanup(server.shutdown)
        return server

    def test_native_listeners_authentication_and_csrf(self):
        temp = tempfile.TemporaryDirectory(dir='.tmp')
        self.addCleanup(temp.cleanup)
        health = self.listen((LOOPBACK, 0))
        windows = os.name == 'nt'
        address = (LOOPBACK, 0) if windows else str(Path(temp.name) / 'serve.sock')
        private = self.listen(address, shared=health, serve_tcp=windows)
        if windows:
            with socket.socket() as other, self.assertRaises(OSError):
                other.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                other.bind(private.server_address)
        def request(server=private, path='/api/auth', method='GET', **extra):
            target = server.server_address
            conn = serve_connection(target) if isinstance(target, str) else http.client.HTTPConnection(*target, timeout=4)
            try:
                headers = {**PROXY_HEADERS, 'Host': HOST, **extra}
                conn.request(method, mobile_path(path), body='{}' if method == 'POST' else None, headers=headers)
                response = conn.getresponse()
                return response.status, response.getheader('Set-Cookie'), json.loads(response.read())
            finally:
                conn.close()

        self.assertEqual(request(health)[0], 403)
        with patch.object(win, '_CONTROL_PIPE', r'\\.\pipe\missing-' + uuid.uuid4().hex), \
                patch.object(mac, 'CONTROL_SOCKET', str(Path(temp.name) / 'absent')), \
                self.assertRaises((ConnectionError, http.client.RemoteDisconnected)):
            request()
        self.assertFalse(health.auth.sessions)
        if windows:
            # Exercise the actual TCP table. Supply only the synthetic LocalAPI peer.
            from contextlib import ExitStack
            trust = ExitStack()
            trust.enter_context(patch.object(win, '_control', return_value=nullcontext(None)))
            trust.enter_context(patch.object(win, '_service_pid', return_value=os.getpid()))
            trust.enter_context(patch.object(win, 'pipe_alive', return_value=True))
        else:
            trust = patch.object(tailnet, 'verify_proxy')
        with trust:
            for header, value in [('Tailscale-Funnel-Request', '?1'), ('Origin', 'https://other.invalid'),
                                  ('X-Forwarded-For', LOOPBACK), ('X-Forwarded-Proto', 'http')]:
                self.assertEqual(request(**{header: value})[0], 403)
            status, cookie, auth = request()
            self.assertEqual(status, 200)
            self.assertTrue(auth['authenticated'])
            headers = {'Cookie': cookie.split(';')[0], 'Origin': ORIGIN}
            self.assertEqual(request(path='/api/logout', method='POST', **headers)[0], 403)
            headers['X-CSRF-Token'] = auth['csrf']
            self.assertEqual(request(path='/api/logout', method='POST', **headers)[0], 200)
