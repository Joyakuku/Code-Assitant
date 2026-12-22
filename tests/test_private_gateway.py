import http.client
import json
import os
import subprocess
import sys
from pathlib import Path
import socket
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

from bridge.api.httpd import GatewayServer
from bridge.app.desktop import Desktop

HOST = 'desktop.example.ts.net'
ORIGIN = 'https://' + HOST


PROXY_HEADERS = {'Content-Type': 'application/json', 'Host': 'localhost', 'X-Forwarded-Host': HOST,
                 'X-Forwarded-Proto': 'https', 'X-Forwarded-For': '100.90.0.2'}


def mobile_path(path):
    """Encode a logical resource at the synthetic mobile transport boundary."""
    return '/api/v2/' + path[5:] if path.startswith('/api/') else path


def serve_connection(path):
    """Exercise the private listener with a synthetic Serve peer."""
    client = http.client.HTTPConnection('localhost', timeout=3)
    client.sock = socket.socket(socket.AF_UNIX)
    client.sock.settimeout(3)
    try:
        client.sock.connect(path)
    except OSError:
        client.close()
        raise
    return client


class PrivateAdvertisement(unittest.TestCase):
    def test_only_serve_is_advertised_with_saved_and_pending_addresses(self):
        with tempfile.TemporaryDirectory() as name:
            directory = Path(name)
            desktop = Desktop(directory)
            desktop.status = lambda: {'running': True, 'pid': 12, 'instanceId': 'owned'}
            (directory / 'desktop.json').write_text(json.dumps({
                'port': 8787, 'lan': True, 'lanInterfaces': ['en0'], 'codexHome': name}))
            (directory / 'network-status.json').write_text(json.dumps({
                'pid': 12, 'instanceId': 'owned', 'mode': 'selected', 'enabled': True,
                'addresses': ['192.168.1.7'], 'pendingAddresses': ['192.168.1.8']}))
            with patch('bridge.api.tailnet.local_origin', return_value=ORIGIN):
                result = desktop.snapshot()
            self.assertEqual(result['urls'], [ORIGIN + '/'])
            self.assertEqual(result['notificationUrls'], result['urls'])
            with patch('bridge.api.tailnet.local_origin', side_effect=OSError):
                result = desktop.snapshot()
            self.assertEqual(result['urls'], [])
            self.assertEqual(result['notificationUrls'], [])


class PrivateGateway(unittest.TestCase):
    def setUp(self):
        if not hasattr(socket, 'AF_UNIX'):
            self.skipTest('Private Serve requires a Unix domain socket')
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = directory.name + '/serve.sock'
        self.config = {'auth': {'mode': 'tailscale'}, 'origins': [ORIGIN]}
        self.server = self.listen(self.path)

    def listen(self, address):
        server = GatewayServer(address, None, self.config)
        self.addCleanup(server.server_close)
        thread = threading.Thread(target=server.serve_forever, args=(.02,), daemon=True)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)
        return server

    def request(self, path='/api/auth', method='GET', **extra):
        client = serve_connection(self.path)
        try:
            client.request(method, mobile_path(path), body='{}' if method == 'POST' else None, headers={**PROXY_HEADERS, **extra})
            response = client.getresponse()
            return response.status, response.getheader('Set-Cookie'), json.loads(response.read())
        finally:
            client.close()

    def test_terminal_upgrade_transfers_capacity_and_releases_on_failure(self):
        from bridge.api import terminal_ws
        for upgrade_error in (True, False):
            with self.subTest(upgrade_error=upgrade_error):
                server = self.server
                server.slots = threading.BoundedSemaphore(1)
                server.terminal_sockets = threading.BoundedSemaphore(1)
                server.slots.acquire()
                server.request_slot.held = True
                handler = Mock(server=server)

                def stream(*args):
                    self.assertFalse(server.terminal_sockets.acquire(False))
                    self.assertTrue(server.slots.acquire(False))
                    server.slots.release()
                    raise OSError('disconnected')

                with patch.object(terminal_ws, 'accept_key'), patch.object(
                        terminal_ws, 'upgrade', side_effect=OSError if upgrade_error else None), patch.object(
                        terminal_ws, '_stream', side_effect=stream) as opened:
                    with self.assertRaises(OSError):
                        terminal_ws.serve(handler, Mock(), 'chat', 'owner', 'pty', 0, 'csrf', lambda: True)
                    self.assertEqual(opened.called, not upgrade_error)
                self.assertEqual(server.request_slot.held, upgrade_error)
                server.release_request_slot()
                for slots in (server.slots, server.terminal_sockets):
                    self.assertTrue(slots.acquire(False))
                    slots.release()

    def test_slow_peer_check_does_not_hold_the_accept_loop(self):
        entered, release = threading.Event(), threading.Event()

        def verify(connection):
            if not entered.is_set():
                entered.set()
                release.wait(5)
                raise PermissionError('untrusted peer')

        with patch('bridge.api.tailnet.verify_proxy', side_effect=verify):
            slow = serve_connection(self.path)
            try:
                slow.request('GET', '/api/v2/auth', headers=PROXY_HEADERS)
                self.assertTrue(entered.wait(2))
                self.assertEqual(self.request()[0], 200)
                self.assertEqual(len(self.server.auth.sessions), 1)
                release.set()
                with self.assertRaises((ConnectionError, http.client.RemoteDisconnected)):
                    slow.getresponse()
            finally:
                release.set()
                slow.close()

    def test_inherited_socket_queues_across_gateway_restart(self):
        path = self.path + '.inherited'
        with socket.socket(socket.AF_UNIX) as listener:
            listener.bind(path)
            listener.listen()
            for _ in range(2):
                # The supervisor holds the socket even while no handler runs.
                client = serve_connection(path)
                self.addCleanup(client.close)
                client.request('GET', '/api/v2/auth', headers=PROXY_HEADERS)
                with GatewayServer(path, None, self.config, shared=self.server,
                                   listener=listener) as server, patch('bridge.api.tailnet.verify_proxy') as verify:
                    server.timeout = 2
                    server.handle_request()
                    response = client.getresponse()
                    self.assertEqual(response.status, 200)
                    self.assertTrue(json.loads(response.read())['authenticated'])
                    verify.assert_called_once()
                    client.close()
                self.assertTrue(Path(path).is_socket())
                self.assertGreaterEqual(listener.fileno(), 0)

    def test_inherited_socket_rejects_wrong_path_type_and_non_listener(self):
        path = self.path + '.wrong'
        with socket.socket(socket.AF_UNIX) as unix, socket.socket() as tcp:
            unix.bind(path)
            tcp.bind(('127.0.0.1', 0))
            tcp.listen()
            for name, listener in [(path, unix), (path, tcp)]:
                with self.assertRaises(ValueError):
                    GatewayServer(name, None, self.config, shared=self.server, listener=listener)
            unix.listen()
            with self.assertRaises(ValueError):
                GatewayServer(self.path, None, self.config, shared=self.server, listener=unix)

    @unittest.skipUnless(sys.platform == 'linux', 'Linux systemd listener')
    def test_only_current_process_may_take_systemd_descriptor(self):
        import run
        with patch.dict(os.environ, LISTEN_PID='0', LISTEN_FDS='1'):
            self.assertIsNone(run.inherited_listener())
        with patch.dict(os.environ, LISTEN_PID=str(os.getpid()), LISTEN_FDS='2'):
            with self.assertRaises(RuntimeError):
                run.inherited_listener()
        # Only the child receives fd 3. The parent keeps its own listener.
        script = """
import os, sys
import run
os.dup2(int(sys.argv[1]), 3)
os.environ.update(LISTEN_PID=str(os.getpid()), LISTEN_FDS='1', LISTEN_FDNAMES='private')
with run.inherited_listener() as listener:
    assert listener.getsockname() == sys.argv[2]
    assert not os.get_inheritable(listener.fileno())
    assert run.inherited_listener() is None
"""
        fd = self.server.socket.fileno()
        subprocess.run([sys.executable, '-B', '-c', script, str(fd), self.path],
                       pass_fds=(fd,), check=True, timeout=10, cwd=Path(__file__).resolve().parents[1])

    def test_local_process_rejected(self):
        with self.assertRaises((ConnectionError, http.client.RemoteDisconnected)):
            self.request()

    def test_tcp_health_only(self):
        server = self.listen(('127.0.0.1', 0))
        for path, expected in [('/api/health', 200), ('/api/auth', 403), ('/harness/', 403), ('/', 403)]:
            client = http.client.HTTPConnection(*server.server_address, timeout=2)
            try:
                client.request('GET', path)
                self.assertEqual(client.getresponse().status, expected)
            finally:
                client.close()

    @patch('bridge.api.tailnet.verify_proxy')
    def test_protocol_is_checked_per_request_including_upgrades_and_writes(self, proxy):
        for method, path in [('GET', '/api/auth'), ('GET', '/api/v1/auth'),
                             ('GET', '/api/releases/check'), ('GET', '/api/updates'),
                             ('POST', '/api/logout'), ('POST', '/api/session/resume'),
                             ('GET', '/api/v20/auth'), ('GET', '/api/%76%32/auth')]:
            with self.subTest(path=path):
                client = serve_connection(self.path)
                try:
                    client.request('GET', '/api/v2/auth', headers=PROXY_HEADERS)
                    response = client.getresponse()
                    self.assertEqual(response.status, 200)
                    headers = {**PROXY_HEADERS, 'Origin': ORIGIN, 'Cookie': response.getheader('Set-Cookie').split(';')[0],
                               'X-CSRF-Token': json.loads(response.read())['csrf']}
                    client.request(method, path, body='{}' if method == 'POST' else None, headers=headers)
                    refused = client.getresponse()
                    self.assertEqual(refused.status, 404)
                    self.assertIsNone(refused.getheader('Set-Cookie'))
                    self.assertEqual(json.loads(refused.read())['code'], 'protocol_mismatch')
                    self.assertTrue(refused.will_close)
                finally:
                    client.close()
                self.assertEqual(self.request('/api/network/probe', **headers)[0], 200)

    @patch('bridge.api.tailnet.verify_proxy')
    def test_probe_is_authenticated_read_only_and_does_not_touch_desktops(self, proxy):
        self.assertEqual(self.request('/api/network/probe')[0], 401)
        _, cookie, auth = self.request()
        headers = {'Cookie': cookie.split(';')[0], 'Origin': ORIGIN, 'X-CSRF-Token': auth['csrf']}
        manager = self.server.desktop_sessions = Mock()
        for _ in range(5):
            self.assertEqual(self.request('/api/network/probe', **headers), (200, None, {'ok': True}))
        self.assertEqual(self.request('/api/network/probe', 'POST', **headers)[0], 405)
        self.assertEqual(self.request('/api/network/probe?host=example.invalid', **headers)[0], 400)
        self.assertEqual(self.request('/api/network/probe', **headers, **{'X-Forwarded-For': '100.90.0.3'})[0], 401)
        self.assertEqual(manager.method_calls, [])
        self.assertEqual(self.request('/api/logout', 'POST', **headers)[0], 200)
        self.assertEqual(self.request('/api/network/probe', **headers)[0], 401)

    @patch('bridge.api.tailnet.verify_proxy')
    def test_revoke_while_waiting_for_client_inventory_discards_result(self, proxy):
        _, cookie, _ = self.request()
        value = cookie.split(';')[0]
        def status(*, wait):
            self.assertEqual(wait, .8)
            self.server.auth.logout(value.split('=', 1)[1])
            return {'clients': ['private']}
        self.server.desktop_sessions = Mock(clients_status=status)
        code, _, answer = self.request('/api/clients', Cookie=value)
        self.assertEqual(code, 401)
        self.assertNotIn('clients', answer)

    @patch('bridge.api.tailnet.verify_proxy')
    def test_device_and_csrf(self, proxy):
        status, cookie, auth = self.request()
        self.assertEqual(status, 200)
        self.assertTrue(auth['authenticated'])
        self.assertEqual(self.request(**{'X-Forwarded-Host': HOST + ':443'})[0], 200)
        self.assertIn('; Secure', cookie)
        headers = {'Cookie': cookie.split(';')[0], 'Origin': ORIGIN}
        self.assertEqual(self.request(**headers)[2]['csrf'], auth['csrf'])
        self.assertEqual(self.request('/api/logout', 'POST', **headers)[0], 403)
        headers['X-CSRF-Token'] = auth['csrf']
        for route in ('/api/mobile/update?current=2.2.3', '/api/mobile/update/packages/' + '0' * 64):
            self.assertEqual(self.request(route, **headers)[0], 410)
        self.assertEqual(self.request('/api/mobile/update/prepare', 'POST', **headers)[0], 410)
        for route in ('/api/login', '/api/pair'):
            self.assertEqual(self.request(route, 'POST', **headers)[0], 404)
        self.assertEqual(self.request('/api/logout', 'POST', **headers, **{'X-Forwarded-For':'100.90.0.3'})[0], 401)
        self.assertEqual(self.request('/api/logout', 'POST', **headers)[0], 200)

    @patch('bridge.api.tailnet.verify_proxy')
    def test_reject_other_sources(self, proxy):
        for header, value in [('Tailscale-Funnel-Request', '?1'), ('Origin', 'https://example.com'),
                              ('X-Forwarded-For', '127.0.0.1'), ('X-Forwarded-Host', 'example.com'),
                              ('X-Forwarded-Proto', 'http')]:
            self.assertEqual(self.request(**{header:value})[0], 403)

    @patch('bridge.api.tailnet.verify_proxy')
    def test_private_session_stream_tracks_desktop_recovery_and_revocation(self, proxy):
        import test_bridge
        desktop = test_bridge.IntegrationTests()
        desktop.setUp()
        self.addCleanup(desktop.doCleanups)
        self.addCleanup(desktop.tearDown)
        self.server.bridge = desktop.bridge
        thread = test_bridge.THREAD
        session = desktop.bridge.session(thread)
        _, cookie, auth = self.request()
        headers = {'Cookie': cookie.split(';')[0], 'Origin': ORIGIN}
        self.assertEqual(self.request('/api/updates', 'POST', **headers)[0], 403)
        headers['X-CSRF-Token'] = auth['csrf']
        spec = {'kind': 'session', 'provider': 'codex', 'host': 'local', 'entry': '', 'id': thread}
        client = serve_connection(self.path)
        self.addCleanup(client.close)
        client.request('POST', '/api/v2/updates', json.dumps({'specs': [spec]}), {**PROXY_HEADERS, **headers})
        response = client.getresponse()
        self.addCleanup(response.close)
        self.assertEqual(response.status, 200)
        self.assertEqual(response.getheader('Content-Type'), 'text/event-stream')

        def change():
            line = response.readline()
            if line.startswith(b':'):
                self.assertEqual(response.readline(), b'\n')
                line = response.readline()
            self.assertTrue(line.startswith(b'data: '), line)
            self.assertEqual(json.loads(line[6:]), {'changed': [0], 'unavailable': []})
            self.assertEqual(response.readline(), b'\n')

        change()
        with session.condition:
            desktop.fixture.client.shutdown(socket.SHUT_RDWR)
            self.assertTrue(session.condition.wait_for(
                lambda: session.connection_epoch and session.connected and not session.connecting, timeout=2))
        change()
        self.assertEqual(session.viewers, 0)
        desktop.opened_desktop.assert_not_called()
        self.assertEqual([row['method'] for row in desktop.fixture.requests], ['initialize', 'initialize'])
        self.assertEqual(self.request('/api/logout', 'POST', **headers)[0], 200)
        # There may be already-published recovery frames before the server closes.
        self.assertNotIn(b': heartbeat', response.read())
