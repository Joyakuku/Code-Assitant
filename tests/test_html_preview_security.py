"""Synthetic request checks for the fixed, isolated HTML preview shell."""
import gzip
import http.client
import re
import tempfile
import unittest
from pathlib import Path

import test_bridge as support
from bridge.api.html_preview import SHELL_CSP, SHELL_FILE

ROOT = Path(__file__).resolve().parents[1]


class GatewayHtmlPreviewTests(unittest.TestCase):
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

    def test_terminal_style_nonce_is_per_document_and_does_not_allow_inline_scripts(self):
        nonces = []
        for headers in ({}, {'Accept-Encoding': 'gzip'}):
            status, response, body = self.raw('/', headers)
            self.assertEqual(status, 200)
            if response.get('Content-Encoding') == 'gzip':
                body = gzip.decompress(body)
            nonce = re.search(rb'<meta name="bridge-style-nonce" content="([A-Za-z0-9_-]{32})">', body).group(1).decode()
            policy = response['Content-Security-Policy']
            self.assertIn("style-src 'self' 'nonce-" + nonce + "';", policy)
            self.assertIn("script-src 'self';", policy)
            self.assertNotIn("style-src 'self' 'unsafe-inline'", policy)
            self.assertEqual(response['Cache-Control'], 'no-store')
            nonces.append(nonce)
        self.assertNotEqual(*nonces)
        status, response, _ = self.raw('/terminal-panel.js')
        self.assertEqual(status, 200)
        self.assertNotIn('nonce-', response['Content-Security-Policy'])

    def test_fixed_shell_requires_login_and_has_independent_csp(self):
        self.assertEqual(self.raw('/html-preview-shell')[0], 401)
        login = self.login()
        status, headers, body = self.raw('/html-preview-shell', login)
        self.assertEqual(status, 200)
        self.assertEqual(body, (ROOT / 'web' / SHELL_FILE).read_bytes())
        self.assertEqual(headers['Content-Security-Policy'], SHELL_CSP)
        self.assertEqual(headers['X-Frame-Options'], 'SAMEORIGIN')
        self.assertIn("sandbox allow-scripts", SHELL_CSP)
        self.assertIn("connect-src 'none'", SHELL_CSP)
        self.assertIn("form-action 'none'", SHELL_CSP)
        self.assertEqual(self.raw('/html-preview-shell?text=untrusted', login)[0], 405)
        status, headers, _ = self.raw('/', login)
        self.assertEqual(status, 200)
        self.assertIn('frame-src ' + self.origin + '/html-preview-shell ', headers['Content-Security-Policy'])
        self.assertIn("script-src 'self'", headers['Content-Security-Policy'])
        self.assertNotIn("script-src 'unsafe-inline'", headers['Content-Security-Policy'])
        self.assertEqual(headers['X-Frame-Options'], 'DENY')
