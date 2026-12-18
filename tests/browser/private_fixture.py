"""Disposable HTTPS loopback peer for the test-only Unix gateway."""
from contextlib import contextmanager
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import select
import socket
import ssl
import subprocess
import tempfile
import threading
from unittest.mock import patch

from bridge.api.httpd import GatewayServer


class Forward(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    timeout = 75

    def handle(self):
        try:
            super().handle()
        except (ssl.SSLError, ConnectionResetError, BrokenPipeError):
            # Chromium may reject the disposable certificate on a speculative
            # socket before retrying it under the test context's TLS policy.
            self.close_connection = True

    def log_message(self, *_args):
        pass

    def do_GET(self):
        if (self.headers.get_all('Host') != [self.server.host] or not self.path.startswith('/')
                or self.path.startswith('//') or self.headers.get('Transfer-Encoding')):
            return self.send_error(400)
        if self.headers.get('Origin') not in (None, self.server.origin):
            return self.send_error(403)
        size = int(self.headers.get('Content-Length', 0))
        if size < 0 or size > 8 * 1024 * 1024:
            return self.send_error(413)
        headers = {k: v for k, v in self.headers.items() if k.lower() not in
                   ('connection', 'host', 'proxy-connection', 'upgrade') and not k.lower().startswith('x-forwarded-')}
        headers.update({'Host': 'localhost', 'X-Forwarded-Host': self.server.host, 'X-Forwarded-Proto': 'https',
                        'X-Forwarded-For': self.server.ip, 'Connection': 'close'})
        websocket = self.path == '/api/updates' and self.headers.get('Upgrade', '').lower() == 'websocket'
        if websocket:
            headers.update({'Connection': 'Upgrade', 'Upgrade': 'websocket'})
        upstream = HTTPConnection('localhost')
        try:
            upstream.sock = socket.socket(socket.AF_UNIX)
            upstream.sock.settimeout(75)
            upstream.sock.connect(self.server.path)
            upstream.request(self.command, self.path, self.rfile.read(size) if size else None, headers)
            if websocket:
                # Forward the production handshake and frames intact. No
                # decoded messages, credentials or proxy state are retained.
                self.close_connection = True
                while True:
                    readable, _, _ = select.select([self.connection, upstream.sock], [], [], 1)
                    if self.connection.pending() and self.connection not in readable:
                        readable.append(self.connection)
                    for source in readable:
                        chunk = source.recv(65536)
                        if not chunk:
                            return
                        destination = upstream.sock if source is self.connection else self.connection
                        destination.sendall(chunk)
            response = upstream.getresponse()
            self.send_response_only(response.status)
            for key, value in response.getheaders():
                if key.lower() not in ('connection', 'transfer-encoding'):
                    self.send_header(key, value)
            self.send_header('Connection', 'close')
            self.close_connection = True
            self.end_headers()
            while data := response.read1(65536):
                self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError, TimeoutError, ssl.SSLEOFError):
            self.close_connection = True
        finally:
            upstream.close()

    do_POST = do_GET


@contextmanager
def private_browser(root, web, *, bridge=None, data=None, shared=None):
    with tempfile.TemporaryDirectory(dir=root, prefix='tls-') as work:
        key, cert = Path(work) / 'key', Path(work) / 'cert'
        subprocess.run(['openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1',
                        '-nodes', '-subj', '/CN=127.0.0.1', '-addext', 'subjectAltName=IP:127.0.0.1',
                        '-days', '1', '-keyout', key, '-out', cert], check=True, stderr=subprocess.DEVNULL)
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        try:
            tls.load_cert_chain(cert, key)
        finally:
            key.unlink(missing_ok=True)
            cert.unlink(missing_ok=True)
        # Keep AF_UNIX paths short even for deep Playwright output folders.
        with tempfile.TemporaryDirectory() as folder, ThreadingHTTPServer(('127.0.0.1', 0), Forward) as proxy:
            proxy.path = str(Path(folder) / 'serve.sock')
            proxy.host = '127.0.0.1:' + str(proxy.server_port)
            proxy.origin = 'https://' + proxy.host
            proxy.ip = '100.90.0.3' if shared else '100.90.0.2'
            # Handshake on the worker's first read. An idle browser
            # preconnect must not block accept() or fixture shutdown.
            proxy.socket = tls.wrap_socket(proxy.socket, server_side=True, do_handshake_on_connect=False)
            config = {'auth': {'mode': 'tailscale'}, 'origins': [proxy.origin]}
            with patch('bridge.api.tailnet.verify_proxy'), GatewayServer(
                    proxy.path, bridge, config, web, data, shared=shared) as gateway:
                if shared:
                    gateway.hosts.add(proxy.host)
                    gateway.secure_hosts.add(proxy.host)
                    gateway.origins.add(proxy.origin)
                worker = threading.Thread(target=gateway.serve_forever, args=(0.05,), daemon=True)
                worker.start()
                try:
                    yield gateway, proxy
                finally:
                    gateway.shutdown()
                    worker.join()
