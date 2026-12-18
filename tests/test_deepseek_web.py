"""Web profile controls with synthetic sessions and no real model calls."""
import json
import tempfile
import unittest
import uuid
from pathlib import Path
from unittest.mock import Mock

from bridge.clients.deepseek import web
from bridge.clients.errors import BridgeUnavailable
from bridge.clients.manager import DesktopSessions


class WebProfile(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory(dir='.tmp')
        self.addCleanup(root.cleanup)
        self.home = Path(root.name)
        self.adapter = Mock(manual=True, home=self.home, directory=self.home/'profiles/web/bridge',
                            credential='fixture', binding={'profile': 'web', 'instanceId': 'fixture'})
        self.state = {'version': 'a'*24, 'channel': 'b'*24, 'idle': True, 'live': True}
        self.session = {'web': self.state, 'id': 's', 'model': 'vendor/m', 'effort': 'high',
                        'cwd': str(self.home), 'status': 'idle', 'requests': []}
        self.detail = {'session': self.session, 'messages': [], 'turns': []}

    def test_channel_scope_and_stale_proof(self):
        self.assertTrue(web.bound(self.adapter))
        account = web.identity(self.adapter, self.detail)
        self.assertRegex(account, '^[a-f0-9]{64}$')
        body = {'webVersion': self.state['version'], 'webAccount': account, 'mode': 'queue'}
        data = web.prepare(self.adapter, 'send', 's', body, self.detail)
        self.assertEqual(data['webModel'], 'vendor/m')
        self.assertNotIn('webAccount', data)
        (self.home/'settings.yaml').write_text('changed')
        with self.assertRaises(BridgeUnavailable):
            web.prepare(self.adapter, 'send', 's', body, self.detail)
        self.state.pop('channel')
        self.assertEqual(web.identity(self.adapter, self.detail), '')
        self.adapter.binding['profile'] = 'desktop'
        self.assertFalse(web.bound(self.adapter))

    def test_native_projection_drops_committed_preview_and_versions_requests(self):
        self.session.update(status='active', requests=[{'id': 'r', 'tool': 'Read', 'input': {'reason': 'check'}}])
        self.state.update(preview={'turn': 8, 'id': 'a', 'text': 'temporary'}, idle=False)
        self.detail['turns'] = [{'turnId': '8', 'status': 'completed'}]
        web.project(self.detail)
        self.assertNotIn('temporary', json.dumps(self.detail))
        self.assertEqual(self.state['forms'][0]['method'], 'dsh/approval')
        self.assertEqual(self.state['versions'][0]['id'], 'r')
        self.assertTrue(self.session['notFullyIdle'])

    def test_only_invocable_skills_and_native_efforts(self):
        self.adapter.call.side_effect = lambda op, *args: {
            'detail': self.detail,
            'catalog': {'skills': [{'id': 'a', 'kind': 'skill', 'selectable': True},
                                   {'id': 'b', 'kind': 'plugin', 'selectable': False}]},
            'account': {'groups': [{'name': 'Vendor', 'models': [{'id': 'vendor/m', 'efforts': ['custom']}]}]}
        }[op]
        catalog = web.catalog(self.adapter, 's', 'web-models')
        body = {'webVersion': catalog['version'], 'webAccount': catalog['account']}
        self.assertEqual(catalog['models'][0]['name'], 'Vendor · vendor/m')
        with self.assertRaises(ValueError):
            web.prepare(self.adapter, 'settings', 's', {**body, 'model': 'vendor/m', 'effort': 'unknown'})
        with self.assertRaises(ValueError):
            web.prepare(self.adapter, 'send', 's', {**body, 'skills': [web.stamp('b')]})
        self.assertEqual(web.prepare(self.adapter, 'send', 's', {**body, 'skills': [web.stamp('a')]})['plugins'], ['a'])

    def test_unknown_write_is_never_replayed_and_success_echoes_id(self):
        manager = DesktopSessions(self.home/'gateway', gateway_running=True)
        self.addCleanup(manager.close)
        manager.config['enabled'] = {'deepseek': True}
        manager.adapters['deepseek'] = self.adapter
        self.adapter.receipts_path = None
        writes = []
        def call(action, sid, body):
            if action == 'detail':
                return self.detail
            writes.append(body)
            if len(writes) == 1:
                raise TimeoutError()
            return {'status': 'accepted'}
        self.adapter.call.side_effect = call
        def submit(rid):
            return manager.call('deepseek', 'stop', 's', {'id': rid, 'webVersion': self.state['version'],
                                                         'webAccount': web.identity(self.adapter, self.detail)})
        rid = str(uuid.uuid4())
        self.assertEqual(submit(rid)['status'], 'unknown')
        self.assertEqual(submit(rid)['status'], 'unknown')
        self.assertEqual(len(writes), 1)
        rid = str(uuid.uuid4())
        self.assertEqual(submit(rid), {'id': rid, 'status': 'accepted'})
