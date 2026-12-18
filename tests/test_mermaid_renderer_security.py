"""The Mermaid engine only runs in a fixed, authenticated sandboxed page."""
import http.client
import unittest
from pathlib import Path

import test_bridge as support
from bridge.api.mermaid_render import shell_bytes, shell_csp

ROOT = Path(__file__).resolve().parents[1]


class GatewayMermaidTests(unittest.TestCase):
    setUpClass = classmethod(support.HttpTests.setUpClass.__func__)
    setUp = support.HttpTests.setUp
    tearDown = support.HttpTests.tearDown
    login = support.HttpTests.login
    request = support.HttpTests.request

    def raw(self, path, headers=None):
        conn = self.private_connection(3)
        try:
            conn.request('GET', path, headers=headers or {})
            response = conn.getresponse()
            return response.status, dict(response.getheaders()), response.read()
        finally:
            conn.close()

    def test_shell_and_bundle_are_local_and_isolated(self):
        self.assertEqual(self.raw('/mermaid-render-shell')[0], 401)
        login = self.login()
        status, headers, body = self.raw('/mermaid-render-shell', login)
        self.assertEqual(status, 200)
        self.assertEqual(body, shell_bytes(ROOT / 'web'))
        self.assertIn(b'vendor/mermaid/mermaid.min.js?v=', body)
        self.assertIn(b'mermaid-render-frame.js?v=', body)
        self.assertEqual(headers['Content-Security-Policy'], shell_csp(self.origin))
        self.assertIn('sandbox allow-scripts', headers['Content-Security-Policy'])
        self.assertIn("connect-src 'none'", headers['Content-Security-Policy'])
        self.assertNotIn("script-src 'unsafe-inline'", headers['Content-Security-Policy'])
        self.assertEqual(headers['X-Frame-Options'], 'SAMEORIGIN')
        self.assertEqual(self.raw('/mermaid-render-shell?source=x', login)[0], 405)
        for asset in ('/mermaid-renderer.js', '/mermaid-render-frame.js', '/vendor/mermaid/mermaid.min.js'):
            self.assertEqual(self.raw(asset, login)[0], 200, asset)
        status, headers, _ = self.raw('/', login)
        self.assertEqual(status, 200)
        self.assertIn(self.origin + '/mermaid-render-shell ', headers['Content-Security-Policy'])
        self.assertNotIn("script-src 'unsafe-inline'", headers['Content-Security-Policy'])

    def test_opaque_frame_can_fetch_only_fixed_public_scripts(self):
        script_headers = {'Sec-Fetch-Site':'cross-site', 'Sec-Fetch-Dest':'script',
                          'Sec-Fetch-Mode':'no-cors'}
        for path in ('/vendor/mermaid/mermaid.min.js', '/mermaid-render-frame.js'):
            status, _, body = self.raw(path, script_headers)
            self.assertEqual(status, 200, path)
            self.assertTrue(body)
        for path in ('/app.js', '/api/auth', '/mermaid-render-shell'):
            self.assertEqual(self.raw(path, script_headers)[0], 403, path)
        image_headers = dict(script_headers, **{'Sec-Fetch-Dest':'image'})
        self.assertEqual(self.raw('/mermaid-render-frame.js', image_headers)[0], 403)
