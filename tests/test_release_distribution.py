"""Synthetic signed releases over the isolated private gateway listener."""
from contextlib import closing
import io
import json
from pathlib import Path
import tempfile
import threading
import time
from unittest.mock import patch

import private_workspace_http as private
from test_release_manifest import Signed
from bridge.features.releases import cache, desktop, manifest
from bridge.features.releases.service import Releases


class Stream(io.BytesIO):
    def __init__(self, data, status=200, **headers):
        super().__init__(data)
        self.status = status
        self.headers = headers


class Distribution(Signed):
    def setUp(self):
        super().setUp()
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = temp.name
        self.svc = Releases(self.folder)
        self.addCleanup(self.svc.close)
        self.store = self.svc.cache
        self.store.accept(*self.signed(), 'a')
        self.args = dict(platform='android', channel='public')
        self.item = self.store.entry('android', 'public')

    def test_local_update_discovery_and_confirmed_grant(self):
        device = '0123456789abcdef'
        local = dict(platform='harmony', channel='local')
        self.svc.request('status', self.args, device, lambda: True)
        self.svc.request('status', local, device, lambda: False)
        self.assertEqual(desktop.device_rows(self.folder), [])
        with self.assertRaises(ValueError):
            self.svc.request('status', dict(local, device=device), device, lambda: True)
        status = self.svc.request('status', local, device, lambda: True)
        self.assertFalse(status['authorized'])
        self.assertEqual(desktop.device_rows(self.folder), [('harmony', device, None)])
        profile = Path(self.folder)/'local.json'
        profile.write_text('{}')
        with patch.object(desktop.harmony, 'enroll', side_effect=lambda _: {'fixture': True}):
            def grant():
                desktop.change_grant(self.folder, 'harmony', device, profile=profile)
                return desktop.device_rows(self.folder)[0][2]
            first = grant()
            with self.assertRaises(ValueError):
                grant()
            status = self.svc.request('status', local, device, lambda: True)
            self.assertTrue(status['authorized'])
            self.assertNotIn(first, json.dumps(status))
            desktop.change_grant(self.folder, 'harmony', device, revoke_id=first)
            second = grant()
            with self.assertRaises(ValueError):
                desktop.change_grant(self.folder, 'harmony', device, revoke_id=first)
            self.assertEqual(desktop.binding(self.store, device, 'harmony')['grantId'], second)
            desktop.change_grant(self.folder, 'harmony', device, revoke_id=second)
            self.assertEqual(desktop.device_rows(self.folder), [])

    def test_local_update_discovery_limits(self):
        with self.assertRaises(ValueError):
            desktop.remember_check(self.store, 'android', 'invalid')
        with patch.object(desktop.time, 'time', return_value=1000) as now:
            for i in range(35):
                desktop.remember_check(self.store, 'android', f'{i:016x}')
            rows = desktop.device_rows(self.folder)
            self.assertEqual(len(rows), 32)
            self.assertNotIn(('android', '0'*16, None), rows)
            now.return_value += 901
            self.assertEqual(desktop.device_rows(self.folder), [])

    def test_one_click_grants_only_the_requested_device_and_survives_restart(self):
        device = '12345678abcdef00'
        local = dict(platform='android', channel='local')
        with patch.object(self.store, 'entry', side_effect=OSError('offline')):
            with self.assertRaises(OSError):
                self.svc.request('check', local, device, lambda: True)
        platform, key, grant, seen = desktop.authorization_rows(self.folder)[0]
        self.assertEqual((platform, key, grant), ('android', device, None))
        with patch.object(desktop.android, 'enroll_debug', return_value={'certificate': 'fixture'}) as enroll:
            for other in [('harmony', device), ('android', 'f'*16)]:
                with self.assertRaises(desktop.ApprovalError):
                    desktop.change_grant(self.folder, *other, request_seen=seen)
            enroll.assert_not_called()
            desktop.change_grant(self.folder, platform, device, request_seen=seen)
            enroll.assert_called_once()
            self.assertTrue(self.svc.request('status', local, device, lambda: True)['authorized'])
            self.assertFalse(self.svc.request('status', local, 'f'*16, lambda: True)['authorized'])
            stored = desktop.binding(cache.Cache(self.folder), device, platform)
            self.assertEqual(stored['certificate'], 'fixture')
            desktop.change_grant(self.folder, platform, device, revoke_id=stored['grantId'])
            with self.assertRaises(desktop.ApprovalError):
                desktop.change_grant(self.folder, platform, device, request_seen=seen)
            self.assertIsNone(desktop.binding(self.store, device, platform))

    def test_one_click_rechecks_expiry_and_signing_errors(self):
        device = '1234567890abcdef'
        with patch.object(desktop.time, 'time', return_value=1000) as now:
            desktop.remember_check(self.store, 'android', device)
            def approve():
                desktop.change_grant(self.folder, 'android', device, request_seen=1000)
            with patch.object(desktop.android, 'enroll_debug', side_effect=ValueError('private detail')):
                with self.assertRaises(desktop.ApprovalError) as error:
                    approve()
                self.assertNotIn('private detail', str(error.exception))
            def slow():
                now.return_value += 901
                return {}
            with patch.object(desktop.android, 'enroll_debug', side_effect=slow) as enroll:
                for _ in range(2):
                    with self.assertRaises(desktop.ApprovalError):
                        approve()
                enroll.assert_called_once()
            self.assertIsNone(desktop.binding(self.store, device, 'android'))
            self.assertFalse(desktop.authorization_rows(self.folder))

    def test_monotonic_persistent(self):
        cache2 = cache.Cache(self.folder)
        cache2.accept(*self.signed(11), 'next')
        with self.assertRaises(ValueError):
            self.store.accept(*self.signed(), '')
        raw = self.signed(11)[0] + b' '
        with self.assertRaises(ValueError):
            self.store.accept(raw, self.key.sign(raw), '')
        self.assertEqual(self.store.entry('android', 'public')['seq'], 11)

    def test_check_only_does_not_get_package(self):
        with patch.object(cache, 'fetch', return_value=Stream(b'', 304)) as fetch:
            for _ in range(3):
                self.svc.request('check', self.args, 'one', lambda: True)
        fetch.assert_called_once_with(cache.LATEST+'update.json', {'If-None-Match': 'a'})
        self.assertFalse(self.store.path(self.item).exists())

    def test_resume(self):
        data = self.item['name'].encode()
        path = self.store.path(self.item)
        path.with_suffix('.part').write_bytes(data[:4])
        stream = Stream(data[4:], 206, **{'Content-Range': f'bytes 4-{len(data)-1}/{len(data)}'})
        with patch.object(cache, 'fetch', return_value=stream) as fetch:
            self.assertEqual(self.store.download(self.item).read_bytes(), data)
            self.assertEqual(self.store.download(self.item), path)
        fetch.assert_called_once_with(self.item['url'], {'Range': 'bytes=4-'})

    def test_bad_ranges_and_content(self):
        data = self.item['name'].encode()
        path = self.store.path(self.item)
        for stream in [Stream(data, 206), Stream(data[::-1]), Stream(data + b'x')]:
            path.with_suffix('.part').write_bytes(data[:3])
            with patch.object(cache, 'fetch', return_value=stream), self.assertRaises(ValueError):
                self.store.download(self.item)
            self.assertFalse(path.exists())

    def test_unsigned_redirects_are_not_forwarded(self):
        for url in ['http://github.com/x', 'https://github.com.evil.test/a', 'https://github.com@localhost/']:
            with self.assertRaises(ValueError):
                cache.trusted(url)

    def test_no_freeform_operation(self):
        for changes in [dict(seq=10,url='file:///'),dict(seq=9),dict(seq=True)]:
            with self.assertRaises(ValueError):
                self.svc.request('download', dict(self.args,**changes), 'one', lambda:True)
        with self.assertRaises(PermissionError):
            self.svc.request('install', dict(self.args, seq=10, sha256=self.item['sha256'],
                                             operation='a'*32), 'one', lambda:True)

    def test_shared_cancel(self):
        waiting = threading.Event()
        started = threading.Event()
        def download(item, cancelled, progress):
            started.set()
            waiting.wait(2)
            if not cancelled():
                self.store.path(item).write_bytes(item['name'].encode())
        with patch.object(self.store, 'download', side_effect=download) as mock:
            self.svc.transfer(self.item, 'one', False, None)
            self.assertTrue(started.wait(2))
            self.svc.transfer(self.item, 'two', False, None)
            self.svc.transfer(self.item, 'one', True, None)
            waiting.set()
            for _ in range(100):
                if not self.svc.tasks[self.item['sha256']]['busy']:
                    break
                time.sleep(.01)
        mock.assert_called_once()
        self.assertTrue(self.store.path(self.item).exists())

    def test_receipt_redelivery_and_revocation(self):
        with closing(desktop.registry(self.store)) as db:
            db.execute("INSERT INTO grants VALUES ('one','harmony',?)", (json.dumps({'grantId':'A'}),))
        item = self.store.entry('harmony','local')
        self.store.path(item).write_bytes(item['name'].encode())
        op = 'a'*32
        args = dict(platform='harmony',channel='local',operation=op)
        install = dict(args,seq=10,sha256=item['sha256'])
        with patch('bridge.features.releases.harmony.install', side_effect=TimeoutError) as call:
            self.svc.request('install', install,'one',lambda:True)
            for _ in range(100):
                if not self.svc.active:
                    break
                time.sleep(.01)
            self.svc = Releases(self.folder)
            r = self.svc.request('install', install,'one',lambda:True)
            self.assertEqual(r['state'], 'unknown')
            with self.assertRaises(ValueError):
                self.svc.request('install',dict(install,operation='b'*32),'one',lambda:True)
            call.assert_called_once()
        with patch('sys.stdin.isatty',return_value=True), patch('builtins.input',return_value='FAILED'), patch('builtins.print'):
            self.assertEqual(desktop.devices(self.folder,['resolve','--operation',op]),0)
        self.assertEqual(self.svc.request('status',args,'one',lambda:True)['state'],'failed')
        with self.assertRaises(PermissionError):
            self.svc.request('status',args,'other',lambda:True)
        with closing(desktop.registry(self.store)) as db:
            db.execute('DELETE FROM grants')
        with self.assertRaises(PermissionError):
            self.svc.request('status',args,'one',lambda:True)


class API(private.WorkspaceEndpoint, Signed):
    def setUp(self):
        private.WorkspaceEndpoint.setUp(self)
        Signed.setUp(self)
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.server.releases = Releases(temp.name)
        self.addCleanup(self.server.releases.close)
        self.cache = self.server.releases.cache
        self.cache.accept(*self.signed(),'')
        self.headers = {**self.login(), 'Content-Type': 'application/json'}
        self.args = dict(platform='android', channel='public')

    def test_auth_csrf_and_authority(self):
        self.assertEqual(self.request('GET','/api/auth',headers=self.headers)[2]['releases'], 1)
        url = '/api/releases/status'
        self.assertEqual(self.request('POST',url,self.args,self.headers)[0],200)
        self.assertEqual(self.request('POST',url,self.args,{**self.headers,'X-CSRF-Token':''})[0],403)
        self.assertEqual(self.request('POST',url,self.args,{**self.headers,'Origin':'https://elsewhere.test'})[0],403)
        self.assertEqual(self.request('POST','/api/releases/restart',self.args,self.headers)[0],409)
        self.assertEqual(self.request('POST','/api/releases/grant',self.args,self.headers)[0],409)

    def test_gateway_can_only_download(self):
        args = dict(platform='gateway',channel='public')
        code, _, item = self.request('POST','/api/releases/status',args,self.headers)
        self.assertEqual(code,200)
        self.assertEqual(item['gatewayVersion'], self.server.releases.version)
        self.assertGreater(item['gatewayBuild'],0)
        payload = dict(args,operation='a'*32,seq=item['seq'],sha256=item['sha256'])
        self.assertEqual(self.request('POST','/api/releases/install',payload,self.headers)[0],403)

    def test_range(self):
        item = self.cache.entry('android','public')
        data = item['name'].encode()
        self.cache.path(item).write_bytes(data)
        url = '/api/releases/file?channel=public&seq=10'
        code, fields, body = self.exchange('GET',url,headers={**self.headers,'Range':'bytes=5-'})
        self.assertEqual((code,body),(206,data[5:]))
        self.assertEqual(fields['ETag'], '"'+item['sha256']+'"')
        self.assertEqual(self.exchange('GET',url,headers={**self.headers,'Range':'bytes=600-'})[0],416)
        self.assertEqual(self.exchange('GET',url,headers={**self.headers,'Range':'bytes=1-','If-Range':'"old"'})[0],200)
        self.assertEqual(self.exchange('GET',url+'&path=x',headers=self.headers)[0],409)
