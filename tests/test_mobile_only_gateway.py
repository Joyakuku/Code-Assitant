"""The private origin is an API endpoint, never a public or authenticated website."""
from private_workspace_http import WorkspaceEndpoint


class RetiredPageTests(WorkspaceEndpoint):
    def test_retired_urls_have_no_document_session_or_cache(self):
        for headers in ({}, self.login()):
            for url in ('/', '/index.html', '/icon.png', '/app.js?v=old', '/mobile-channel',
                        '/harness/', '/harness', '/api/harness', '/manifest.json', '/visualize-shell',
                        '/html-preview-shell', '/mermaid-render-shell', '/client-icons/zcode.png',
                        '/vendor/katex/fonts/KaTeX_Main-Regular.woff2', '/vendor/mermaid/mermaid.min.js',
                        '/vendor/pdfjs/cmaps/78-EUC-H.bcmap', '/service-worker.js', '/api/harness/start',
                        '/vendor/katex/fonts/../../../../.local/config.json'):
                with self.subTest(url=url, authenticated=bool(headers)):
                    status, fields, body = self.exchange('GET', url, headers={**headers, 'If-None-Match': '*'})
                    self.assertEqual(status, 404)
                    self.assertNotIn('Set-Cookie', fields)
                    self.assertNotIn('Location', fields)
                    self.assertEqual(fields['Cache-Control'], 'no-store')
                    self.assertIn("default-src 'none'", fields['Content-Security-Policy'])
                    self.assertEqual(fields['X-Frame-Options'], 'DENY')
                    self.assertEqual(fields['Content-Type'].split(';')[0], 'application/json')
                    self.assertLess(len(body), 100)
        self.assertTrue(self.request('GET', '/api/auth', headers=headers)[2]['authenticated'])

    def test_head_and_unsupported_methods_do_not_open_sessions_or_reach_mutations(self):
        for method in ('HEAD', 'PUT', 'PATCH', 'DELETE'):
            with self.subTest(method=method):
                self.assertEqual(self.exchange(method, '/app.js')[0], 404)
                status, fields, _ = self.exchange(method, '/api/auth')
                self.assertEqual(status, 405)
                self.assertNotIn('Set-Cookie', fields)
                self.assertEqual(self.exchange(method, '/api/logout')[0], 405)

    def test_no_exceptions_for_cross_site_navigation_or_opaque_scripts(self):
        for url, kind in (('/', 'document'), ('/mobile-channel', 'document'),
                          ('/vendor/mermaid/mermaid.min.js', 'script'), ('/harness/', 'document')):
            with self.subTest(url=url):
                status, fields, _ = self.exchange('GET', url, headers={
                    'Sec-Fetch-Mode': 'navigate' if kind == 'document' else 'no-cors',
                    'Sec-Fetch-Dest': kind, 'Sec-Fetch-Site': 'cross-site'})
                self.assertEqual(status, 403)
                self.assertNotIn('Set-Cookie', fields)
