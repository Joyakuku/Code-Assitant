"""Transport evidence correlates hops without recording conversations or secrets."""
import http.client
import json
import logging
import socketserver
import threading
import time
import unittest
from unittest.mock import Mock, patch

import test_bridge


class TransportTests(unittest.TestCase):
    setUpClass = classmethod(test_bridge.HttpTests.setUpClass.__func__)
    setUp = test_bridge.HttpTests.setUp
    tearDown = test_bridge.HttpTests.tearDown
    request = test_bridge.HttpTests.request
    login = test_bridge.HttpTests.login

    def test_idle_pool_saturation_completes_new_requests_and_reuses_a_verified_connection(self):
        # Scale down the real 48/32 ratio. Hold two verified connections idle,
        # then confirm the extra one is served, told to close and reverified.
        self.server.keepalive_slots = slots = threading.BoundedSemaphore(2)
        auth = self.login()
        # Let the short-lived login worker finish releasing its own slot.
        self.assertTrue(slots.acquire(timeout=2))
        self.assertTrue(slots.acquire(timeout=2))
        slots.release()
        slots.release()
        with patch('bridge.api.tailnet.verify_proxy') as verify:
            pooled = []
            for index in range(6):
                conn = self.private_connection()
                self.addCleanup(conn.close)
                conn.request('GET', '/api/network/probe', headers=auth)
                response = conn.getresponse()
                self.assertEqual(response.status, 200)
                response.read()
                if index < 2:
                    self.assertFalse(response.will_close)
                    pooled.append(conn)
                else:
                    self.assertTrue(response.will_close)
                    conn.close()
            for conn in pooled:
                conn.request('GET', '/api/network/probe', headers=auth)
                response = conn.getresponse()
                self.assertEqual(response.status, 200)
                response.read()
            self.assertEqual(verify.call_count, 6)
            self.assertFalse(self.server.keepalive_slots.acquire(False))

    def test_retired_route_discovery_and_forwarded_cookie_cannot_issue_a_session(self):
        headers = self.login()
        self.server.connection_discovery = discovery = Mock()
        self.assertEqual(self.request('GET', '/api/connection/routes', headers=headers)[0], 404)
        headers['Cookie'] = headers['Cookie'].split('=', 1)[0] + '=cmbroute1_unused'
        self.assertEqual(self.request('GET', '/api/network/probe', headers=headers)[0], 401)
        self.assertEqual(discovery.mock_calls, [])

    def test_retired_asset_never_receives_session_or_routine_info_records(self):
        headers = {'CF-Ray': 'abcdef0123456789-SIN'}
        conn = self.private_connection(3)
        self.addCleanup(conn.close)
        # Python 3.9 has assertLogs but not assertNoLogs.
        with self.assertLogs('bridge.api.httpd', level='INFO') as captured:
            logging.getLogger('bridge.api.httpd').info('capture started')
            conn.request('GET', '/style.css', headers=headers)
            response = conn.getresponse()
            self.assertEqual(response.status, 404)
            self.assertIsNone(response.getheader('Set-Cookie'))
            self.assertIsNone(response.getheader('X-Bridge-Request-Id'))
            self.assertTrue(response.read())
        self.assertEqual([record.getMessage() for record in captured.records], ['capture started'])

    def test_only_local_request_id_correlates_responses_without_private_data(self):
        headers = self.login()
        headers['CF-Ray'] = 'abcdef0123456789-SIN'
        self.server.bridge.send = lambda *a, **k: {'status': 'accepted'}
        with self.assertLogs('bridge.api.httpd', level='INFO') as logs:
            status, response, _ = self.request('POST', '/api/sessions/' + test_bridge.THREAD + '/send',
                {'id': 'ab7bd811-51aa-4a8c-b89f-4ad4d64c0ac0', 'text': 'PRIVATE_MESSAGE', 'mode': 'send'}, headers)
            # Receiving the body can precede the server's final response log.
            deadline = time.monotonic() + 2
            while len(logs.records) < 2 and time.monotonic() < deadline:
                time.sleep(.01)
        self.assertEqual(status, 200)
        identifier = response['X-Bridge-Request-Id']
        self.assertRegex(identifier, r'^[a-f0-9]{16}$')
        self.assertEqual(len(logs.output), 2)
        text = '\n'.join(logs.output)
        self.assertEqual(text.count('id=' + identifier), 2)
        self.assertNotIn(headers['CF-Ray'], text)
        self.assertIn('status=200 written=True', text)
        for private in ('PRIVATE_MESSAGE', test_bridge.THREAD, headers['Cookie'], headers['X-CSRF-Token']):
            self.assertNotIn(private, text)

    def test_invalid_ray_is_not_echoed_and_failed_write_is_distinct_from_acceptance(self):
        headers = self.login()
        headers['CF-Ray'] = 'PRIVATE_NOT_A_RAY'
        accepted = []
        self.server.bridge.send = lambda *a, **k: accepted.append(True) or {'status': 'accepted'}
        original = socketserver._SocketWriter.write
        def interrupted(writer, data):
            if data.startswith(b'{"status": "accepted"'):
                raise BrokenPipeError('PRIVATE_ERROR')
            return original(writer, data)
        with self.assertLogs('bridge.api.httpd', level='INFO') as logs, patch.object(socketserver._SocketWriter, 'write', interrupted):
            with self.assertRaises(http.client.IncompleteRead):
                connection = self.private_connection(3)
                self.addCleanup(connection.close)
                connection.request('POST', '/api/sessions/' + test_bridge.THREAD + '/send',
                    json.dumps({'id': 'ab7bd811-51aa-4a8c-b89f-4ad4d64c0ac0', 'text': 'PRIVATE_MESSAGE', 'mode': 'send'}),
                    {**headers, 'Origin': self.origin, 'Content-Type': 'application/json'})
                connection.getresponse().read()
        self.assertEqual(accepted, [True])
        text = '\n'.join(logs.output)
        self.assertNotIn('ray=', text)
        self.assertIn('status=200 written=False', text)
        self.assertNotIn('PRIVATE_', text)


if __name__ == '__main__':
    unittest.main()
