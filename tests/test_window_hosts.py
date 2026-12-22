"""Host capability contract, independent of native window managers or devices."""
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from bridge.api.app_stream import capabilities
from bridge.features.sessions.app_stream import Streams
from bridge.platforms.window_stream import Capabilities, window_host
import private_workspace_http


class WindowHosts(unittest.TestCase):
    def test_unsupported_hosts_load_no_graphics_modules_and_require_no_registry(self):
        script = """
import sys
class Deny:
    def find_spec(self, fullname, *args):
        if fullname.startswith('bridge.platforms.linux.window_'):
            raise AssertionError(fullname)
sys.meta_path.insert(0, Deny())
from bridge.features.sessions.app_stream import Streams
from bridge.platforms.window_stream import window_host
from bridge.api import httpd
for host in ('Windows','Darwin','unknown'):
    streams = Streams(None, window_host(host))
    assert streams.registry is None
    assert not streams.catalog()['capabilities']['watch']
    assert not streams.restart_impact()
    streams.close()
"""
        subprocess.run([sys.executable, '-B', '-c', script], check=True, timeout=20)

    def test_unsupported_host_has_a_private_reason_and_no_side_effects(self):
        endpoint = private_workspace_http.workspace_fixture(self)
        login = endpoint.login()
        headers = {**login, 'User-Agent': 'BridgeMobile/2.4.0-HarmonyOS BridgeBuild/147'}
        for system in ('Windows', 'Darwin'):
            with self.subTest(system=system), tempfile.TemporaryDirectory() as root:
                endpoint.server.streams = streams = Streams(root, window_host(system))
                auth = endpoint.request('GET','/api/auth',headers=headers)[2]
                self.assertNotIn('windowStream', auth)
                self.assertEqual(auth['windowStreamCapabilities'], Capabilities().wire())
                self.assertNotIn('windowStreamCapabilities',endpoint.request('GET','/api/auth',headers=login)[2])
                path = '/api/app-stream'
                self.assertEqual(endpoint.request('GET',path,headers=headers)[2],
                                 dict(protocol=0, capabilities=Capabilities().wire(), apps=[]))
                self.assertEqual(endpoint.request('GET',path,headers=login)[0], 403)
                self.assertEqual(endpoint.request('POST',path,dict(action='start'),headers)[0], 403)
                with self.assertRaises(PermissionError):
                    streams.challenge('owner', 'gateway', {})
                with self.assertRaises(PermissionError):
                    streams.start('owner', {}, lambda: True)
                self.assertEqual((streams.live, streams.pending, streams.operations), (None, {}, {}))
                self.assertEqual(endpoint.request('GET','/api/auth',headers=headers)[0], 200)

    def test_missing_linux_adapter_does_not_disable_gateway(self):
        with patch.dict(sys.modules, {'bridge.platforms.linux.window_stream': None}):
            host = window_host('Linux')
        self.assertFalse(host.capabilities.watch)
        self.assertEqual(host.capabilities.reason, 'hostUnavailable')
        self.assertFalse(capabilities(None, {}, {}))
