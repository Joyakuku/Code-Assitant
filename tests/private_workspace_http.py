"""Workspace requests through the same isolated Serve listener as private gateway tests."""
import http.client
import socket
import sys
import json
import threading
import unittest
from unittest.mock import patch

import test_private_gateway as gateway


def private_socket(path, timeout=3):
    if isinstance(path, gateway.GatewayServer) and isinstance(path.server_address, str):
        path = path.server_address
    if isinstance(path, gateway.GatewayServer):
        # Hand one private pair directly to the production request path.
        # There is no accepting TCP listener and no route to a real user.
        connection, peer = socket.socketpair()
        connection.settimeout(timeout)
        try:
            path.process_request(peer, peer.getpeername())
        except BaseException:
            connection.close()
            peer.close()
            raise
        return connection
    connection = socket.socket(socket.AF_UNIX)
    connection.settimeout(timeout)
    try:
        connection.connect(path)
    except OSError:
        connection.close()
        raise
    return connection


class PrivateConnection(http.client.HTTPConnection):
    """Reconnect only to the isolated fixture, including keep-alive tests."""
    def __init__(self, path, timeout=3):
        super().__init__('localhost', timeout=timeout)
        self.path = path

    def connect(self):
        self.sock = private_socket(self.path, self.timeout)

    def putrequest(self, method, url, **options):
        # Also encode low-level streamed uploads that bypass request().
        return super().putrequest(method, gateway.mobile_path(url), **options)

    def request(self, method, url, body=None, headers=None, **options):
        forwarded = {**gateway.PROXY_HEADERS, **(headers or {})}
        return super().request(method, url, body, forwarded, **options)


class LocalWorkspace:
    host = 'local'
    host_errors = []

    def __init__(self):
        self.closed = threading.Event()

    def for_host(self, host):
        if host != self.host:
            raise KeyError(host)
        return self


class WorkspaceEndpoint(unittest.TestCase):
    def listen(self, address):
        if sys.platform != 'win32' or hasattr(socket, 'AF_UNIX'):
            return gateway.PrivateGateway.listen(self, address)
        server = gateway.GatewayServer(('127.0.0.1', 0), None, self.config, serve_tcp=True)
        server.socket.close()
        self.addCleanup(server.server_close)
        return server

    def setUp(self):
        if sys.platform == 'win32' and not hasattr(socket, 'AF_UNIX'):
            self.config = {'auth': {'mode': 'tailscale'}, 'origins': [gateway.ORIGIN]}
            self.server = self.listen(None)
            self.socket_path = self.server
        else:
            gateway.PrivateGateway.setUp(self)
            self.socket_path = self.path
        self.server.bridge = LocalWorkspace()
        proxy = patch('bridge.api.tailnet.verify_proxy')
        proxy.start()
        self.addCleanup(proxy.stop)

    def exchange(self, method, path, data=None, headers=None):
        connection = PrivateConnection(self.socket_path)
        try:
            request_headers = {**gateway.PROXY_HEADERS, 'Origin': gateway.ORIGIN, 'Connection': 'close', **(headers or {})}
            connection.request(method, path, body=data, headers=request_headers)
            response = connection.getresponse()
            return response.status, dict(response.getheaders()), response.read()
        finally:
            connection.close()

    def request(self, method, path, body=None, headers=None):
        data = json.dumps(body) if body is not None else None
        status, fields, result = self.exchange(method, path, data, headers)
        return status, fields, json.loads(result)

    def login(self):
        status, fields, body = self.request('GET', '/api/auth')
        self.assertEqual(status, 200)
        self.assertTrue(body['authenticated'])
        self.assertIn('HttpOnly', fields['Set-Cookie'])
        self.assertIn('Secure', fields['Set-Cookie'])
        return {'Cookie': fields['Set-Cookie'].split(';')[0], 'X-CSRF-Token': body['csrf']}


def workspace_fixture(case, bridge=None):
    """Share the isolated listener with tests that already have a fixture base class."""
    endpoint = WorkspaceEndpoint()
    case.addCleanup(endpoint.doCleanups)
    endpoint.setUp()
    if bridge is not None:
        endpoint.server.bridge = bridge
    return endpoint
