import sys
import tempfile
import unittest
import uuid
from pathlib import Path
from unittest.mock import Mock, patch

from bridge.features.workspace.uploads import Uploads


@unittest.skipUnless(sys.platform == 'win32', 'Windows process token')
class WindowsCreationOwner(unittest.TestCase):
    def test_group_default_is_changed_to_user_and_checked_again(self):
        import ctypes
        from bridge.platforms.windows import creation_owner as owner
        for checks in ([True], [False, True], [False, False]):
            with self.subTest(checks=checks):
                api, kernel = Mock(), Mock()
                api.EqualSid.side_effect = checks
                user, group = ctypes.c_void_p(1234), ctypes.c_void_p(5678)
                def set_owner(handle, kind, value, size):
                    self.assertEqual(kind, 4)
                    self.assertEqual(size, ctypes.sizeof(user))
                    self.assertEqual(ctypes.cast(value, ctypes.POINTER(ctypes.c_void_p))[0], user.value)
                    return True
                api.SetTokenInformation.side_effect = set_owner
                with patch.object(owner, '_sid_buffer', side_effect=[user, group, user]):
                    if checks[-1]:
                        owner._ensure_owner(api, kernel)
                    else:
                        with self.assertRaises(ValueError):
                            owner._ensure_owner(api, kernel)
                self.assertEqual(api.SetTokenInformation.call_count, len(checks)-1)
                self.assertEqual([c.args[1] for c in api.OpenProcessToken.call_args_list], [8, 128][:len(checks)])
                self.assertEqual(kernel.CloseHandle.call_count, len(checks))

    def test_preparation_failure_precedes_setup_and_upgrade(self):
        import desktop
        import manage
        import run
        with tempfile.TemporaryDirectory() as folder:
            target = Path(folder)/'fresh'/'.local'
            with patch('bridge.platforms.windows.creation_owner.ensure_user_owner', side_effect=ValueError('owner')):
                for start in (lambda: desktop._serve(target, auto_serve=True),
                              lambda: run.prepare_windows_root(target),
                              lambda: manage.run(['--config', str(target/'config.json'), 'install'])):
                    with self.assertRaisesRegex(ValueError, 'owner'):
                        start()
                    self.assertFalse(target.parent.exists())

    def test_native_first_start_and_retry_preserve_records(self):
        import subprocess
        code = """
import run, sys
from pathlib import Path
from bridge.platforms.windows.local_service import directory
root = Path(sys.argv[1])
run.prepare_windows_root(root)
directory(root)
data = root/'desktop-sessions'
data.mkdir(mode=0o700, exist_ok=True)
record = data/'existing'
if sys.argv[2] == 'first':
    record.write_bytes(b'preserve')
elif record.read_bytes() != b'preserve':
    raise ValueError('record changed')
"""
        with tempfile.TemporaryDirectory() as folder:
            for step in ('first', 'login'):
                subprocess.run([sys.executable, '-B', '-c', code, str(Path(folder)/'.local'), step],
                               check=True, timeout=30)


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
