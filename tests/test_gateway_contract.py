import tempfile
import unittest
import uuid
from pathlib import Path

from bridge.features.workspace.uploads import Uploads


class GatewayContract(unittest.TestCase):
    def test_changed_upload_must_not_be_sent(self):
        with tempfile.TemporaryDirectory() as root:
            store = Uploads(root)
            sid, uid = str(uuid.uuid4()), str(uuid.uuid4())
            store.put(sid, uid, '图 片.png', b'\x89PNG\r\n\x1a\nA')
            original = store.resolve(sid, [uid])[0]
            Path(original['localPath']).write_bytes(b'\x89PNG\r\n\x1a\nB')
            with self.assertRaises(ValueError):
                store.resolve(sid, [uid])

    def test_issue_2_old_send_flag_is_not_authority(self):
        from bridge.features.sessions.actions import describe
        meta = dict(id='thread', cwd='workspace', provider='openai', draftAccountIdentity='a'*64,
                    connected=False, status='notLoaded', requests=[],
                    access=dict(source='desktop', canReconnect=True, canSend=True, readOnly=False))
        def actions(**changes):
            return describe(dict(meta, **changes), 'one', 1)
        from types import SimpleNamespace
        from bridge.app.service import Bridge, LiveSession
        bridge = SimpleNamespace(host='local', local=True, _goal_runtime_available=lambda: False)
        access = Bridge._access(bridge, 'desktop', LiveSession('thread'))
        self.assertEqual({k: access[k] for k in meta['access']}, meta['access'])
        self.assertIsNone(access['runtime'])
        detached = actions(access=access)
        self.assertTrue(detached['read'] and detached['attach'])
        self.assertFalse(detached['send'] or detached['approve'] or detached['stop'])
        self.assertTrue(actions()['attach'])
        self.assertFalse(actions()['send'])
        for key in ('loadingHistory', 'attachedParent', 'archived', 'temporary', 'queue', 'requests', 'sideChat'):
            self.assertFalse(actions(**{key: True})['attach'], key)
        for key in ('cwd', 'auth', 'owner', 'draftAccountIdentity', 'provider'):
            self.assertNotEqual(actions(**{key:'other'})['epoch'], actions()['epoch'])
        self.assertNotEqual(describe(meta, 'two', 1)['epoch'], actions()['epoch'])
        self.assertNotEqual(describe(meta, 'one', 2)['epoch'], actions()['epoch'])

    def test_quota_scope_and_unknown_amount(self):
        from bridge.features.accounts.mobile_quota import project
        import time
        def read(value=None, scope='one', **extra):
            return project('codex', 'OpenAI', scope, dict(updatedAt=time.time(), limits=[
                {'name': 'limit', 'windows': [dict(remainingPercent=value)]}], **extra))
        self.assertEqual(read()['status'], 'unavailable')
        self.assertEqual(read(status='unsupported')['status'], 'unsupported')
        self.assertEqual(read(0)['status'], 'exhausted')
        self.assertEqual(read(33)['status'], 'ok')
        self.assertEqual(read(33, error='failed')['windows'], [])
        self.assertNotEqual(read(33)['binding'], read(33, 'two')['binding'])
        z = project('zcode', 'ZCode', 'two', dict(checkedAt=time.time(), limits=[
            {'name':'model', 'windows':[dict(unit='tokens', remaining=100, resetsAt=time.time()+100)]}]))
        self.assertEqual(z['windows'][0]['unit'], 'tokens')

    def test_mobile_quota_lifetime_uses_the_earliest_visible_window(self):
        from unittest.mock import patch
        from bridge.features.accounts.mobile_quota import project
        def read(*windows, checked=900):
            with patch('bridge.features.accounts.mobile_quota.time.time', return_value=1000):
                return project('zcode', 'ZCode', 'a', dict(checkedAt=checked, limits=[dict(windows=windows)]))
        tokens = dict(unit='tokens', remaining=12, validUntil=1018)
        other = dict(remainingPercent=20, resetsAt=1024)
        windows = read(*(dict(other, windowDurationMins=v) for v in (300, 10080, 90)))['windows']
        self.assertEqual([v['label'] for v in windows], ['ZCode · 5 小时', 'ZCode · 7 天', 'ZCode · 90 分钟'])
        self.assertEqual(read(tokens, other)['validFor'], 18)
        self.assertEqual(read(other, checked=703)['validFor'], 3)
        self.assertEqual(read(dict(remainingPercent=30))['validFor'], 200)
        self.assertEqual(read(dict(tokens, validUntil=999))['status'], 'unavailable')
        self.assertEqual(read(dict(tokens, validUntil=1000.5), other)['validFor'], 24)
        self.assertEqual(read(dict(tokens, validUntil=1000), dict(remainingPercent=0))['status'], 'ok')
        self.assertNotIn('validFor', read(other, checked=700))

    def test_photo_limits_and_same_size_swap(self):
        import hashlib
        from bridge.features.workspace.uploads import preview_data
        for download, limit in [(False, 5 << 20), (True, 20 << 20)]:
            for size in [limit-1, limit, limit+1]:
                data = b'x' * size
                item = dict(previewBytes=data, previewSha256=hashlib.sha256(data).hexdigest())
                if size <= limit:
                    self.assertIs(preview_data(item, download), data)
                else:
                    with self.assertRaises(ValueError):
                        preview_data(item, download)
            with self.assertRaises(ValueError):
                preview_data(dict(previewBytes=b'x', previewSha256='0'*64), download)
