"""Isolated HAP, identity and HDC protocol tests. No SDK, device or signing key."""
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from bridge.features.releases import harmony as h


class HarmonyReleaseTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.ref = self.package('ref.hap', 144)
        self.source = self.package('new.hap', 146)
        self.profile = self.root / 'build-profile.json5'
        self.profile.touch(mode=0o600)
        self.config = dict(tools=str(self.root), target='fixture', profile=str(self.profile), reference=str(self.ref))
        self.asset = dict(version='2.3.0', build=146, size=self.source.stat().st_size, sha256=h._digest(self.source),
                          platform='harmony', channel='local')
        self.info = dict(name=h.BUNDLE, appId='original', uid=99, installTime=1, updateTime=2,
                         versionCode=144, versionName='2.2.3')
        self.targets = ['fixture']
        self.calls = []
        self.apply = True
        self.timeout = False
        self.extra = ''
        self.mutate = lambda: None
        for key, fn in [('_run', self.run_command), ('_sign', self.sign), ('_signature', lambda *args: 'known')]:
            mock = patch.object(h, key, fn)
            mock.start()
            self.addCleanup(mock.stop)
        self.grant = h.enroll(self.config)

    def package(self, name, build, extra=''):
        file = self.root / name
        with zipfile.ZipFile(file, 'w') as z:
            z.writestr('module.json', json.dumps(dict(app=dict(bundleName=h.BUNDLE, versionCode=build,
                                                               versionName='2.3.0' if build == 146 else '2.2.3'))))
            z.writestr('ets/modules.abc', 'fixed')
            if extra:
                z.writestr(extra, 'sdk-generated')
        return file

    def test_local_discovery_requires_one_target_and_original_signature(self):
        private = self.root/'harmony'
        private.mkdir()
        self.profile.rename(private/'build-profile.json5')
        self.ref.rename(private/'reference.hap')
        hdc = self.root/'sdk/default/openharmony/toolchains'/('hdc.exe' if os.name == 'nt' else 'hdc')
        hdc.parent.mkdir(parents=True)
        hdc.touch()
        with patch.dict(os.environ, {'DEVECO_SDK_HOME': str(self.root/'sdk')}):
            self.targets = ['fixture', 'other']
            with self.assertRaises(ValueError):
                h.enroll_local(self.root)
            self.targets = ['fixture']
            result = h.enroll_local(self.root)
            self.assertEqual((result['target'], result['signature']), ('fixture', 'known'))
            self.info.update(versionCode=9999)
            with self.assertRaises(ValueError):
                h.enroll_local(self.root)

    def run_command(self, argv, **kwargs):
        if argv[1:] == ['list', 'targets']:
            return '\n'.join(self.targets)
        self.assertEqual(argv[1:3], ['-t', 'fixture'])
        if argv[3] == 'shell':
            self.assertEqual(argv[4:], ['bm', 'dump', '-n', h.BUNDLE])
            return 'bundle:\n' + json.dumps(self.info)
        self.assertEqual(argv[3:5], ['install', '-r'])
        self.calls.append(argv)
        if self.apply:
            self.info.update(versionCode=146, versionName='2.3.0', updateTime=3)
        if self.timeout:
            raise ValueError('no acknowledgement')
        return 'success'

    def sign(self, tools, profile, work, asset):
        self.mutate()
        return self.package('signed.hap', 146, self.extra)

    def install(self, active=lambda: True):
        h.install(self.source, self.asset, self.grant, active)

    def test_in_place_verifies_signed_payload_and_installation_after_lost_ack(self):
        self.extra = '.pages.info'
        self.timeout = True
        self.install()
        self.assertEqual(len(self.calls), 1)
        with self.assertRaises(ValueError):
            self.install()
        self.assertEqual(len(self.calls), 1)

    def test_wrong_version_or_new_installation_never_signs(self):
        for field in ('uid', 'installTime', 'appId', 'versionCode'):
            with self.subTest(field=field), patch.dict(self.info, {field: 146}), patch.object(h, '_sign') as sign:
                with self.assertRaises(ValueError):
                    self.install()
                sign.assert_not_called()

    def test_enrollment_rejects_multiple_devices_and_foreign_reference(self):
        self.targets.append('other')
        with self.assertRaises(ValueError):
            h.enroll(self.config)
        self.targets.pop()
        with self.assertRaises(ValueError):
            h.enroll(dict(self.config, reference=str(self.source)))

    def test_hdc_target_changes_during_signing(self):
        self.mutate = lambda: self.targets.append('other')
        with self.assertRaises(ValueError):
            self.install()
        self.assertFalse(self.calls)

    def test_revocation_before_install(self):
        allowed = iter([True, True, False])
        with self.assertRaises(ValueError):
            self.install(lambda: next(allowed))
        self.assertFalse(self.calls)

    def test_rejects_changed_contents_or_signer_or_unsigned_digest(self):
        for field in ('signature', 'sha256', 'extra'):
            self.extra = 'unexpected' if field == 'extra' else ''
            with self.subTest(field=field), patch.dict(self.grant, {field: 'bad'}), patch.dict(self.asset, {field: 'bad'}):
                with self.assertRaises(ValueError):
                    self.install()
        self.assertFalse(self.calls)

    def test_reported_success_without_confirmed_version_remains_unknown(self):
        self.apply = False
        with self.assertRaises(TimeoutError):
            self.install()
        self.assertEqual(len(self.calls), 1)


if __name__ == '__main__':
    unittest.main()
