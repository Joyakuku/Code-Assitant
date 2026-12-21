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
