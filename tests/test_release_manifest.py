import base64
import hashlib
import json
import unittest
from unittest.mock import patch

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from bridge.features.releases import android, manifest as m
from scripts import release


def record(seq=10):
    assets = []
    for (platform, channel), name in m.ASSETS.items():
        data = name.encode()
        assets.append(dict(platform=platform, channel=channel, name=name, sha256=hashlib.sha256(data).hexdigest(),
                           size=len(data), version='0.1.0', build=3, minProtocol=1, maxProtocol=1,
                           url=m.ROOT + 'v0.1.0/' + name))
    return dict(schema=1, seq=seq, tag='v0.1.0', keyId='v1', commit='a' * 40, notes='测试', assets=assets)


class AndroidPackage(unittest.TestCase):
    def test_inventory_matches_validated_gradle_package(self):
        for package in (android.ORIGINAL_PACKAGE, android.OFFICIAL_PACKAGE):
            with patch('pathlib.Path.read_text', return_value=f'    applicationId = "{package}"\n'):
                self.assertEqual(release.android_package(), package)
            self.assertEqual(android.package_name(f"package: name='{package}' versionCode='10'"), package)
        with patch('pathlib.Path.read_text', return_value='applicationId = "other"'):
            with self.assertRaises(ValueError):
                release.android_package()

    def test_local_sign_rejects_cross_package_before_signer(self):
        badge = f"package: name='{android.OFFICIAL_PACKAGE}' versionCode='10' versionName='0.5.3'"
        with patch.object(android, 'command', return_value=badge) as command:
            for actual, expected in [(android.OFFICIAL_PACKAGE, android.ORIGINAL_PACKAGE),
                                     (android.ORIGINAL_PACKAGE, android.OFFICIAL_PACKAGE)]:
                with self.assertRaisesRegex(ValueError, '授权来源'):
                    android.sign('input.apk', 'output.apk', {'package': actual},
                                 {'tools': '.', 'package': expected}, lambda: True)
            self.assertEqual([call.args[1] for call in command.call_args_list], ['aapt', 'aapt'])


class Signed(unittest.TestCase):
    def setUp(self):
        self.key = Ed25519PrivateKey.generate()
        key = base64.b64encode(self.key.public_key().public_bytes_raw()).decode()
        replace = patch.object(m, 'PUBLIC_KEY', key)
        replace.start()
        self.addCleanup(replace.stop)

    def signed(self, seq=10):
        raw = json.dumps(record(seq)).encode()
        return raw, self.key.sign(raw)


class Trust(Signed):
    def test_verify_exact_bytes(self):
        raw, sig = self.signed()
        self.assertEqual(m.verify(raw, sig), record())
        for data, signature in [(raw+b' ', sig), (raw[:-1], sig), (raw, sig[:-1]), (raw, b'x'*64)]:
            with self.assertRaises(ValueError):
                m.verify(data, signature)

    def test_other_identity(self):
        raw, sig = self.signed()
        with self.assertRaises(ValueError):
            m.verify(raw, Ed25519PrivateKey.generate().sign(raw))

    def test_duplicate_or_missing(self):
        raw, sig = self.signed()
        with self.assertRaises(ValueError):
            m.validate(b'{"schema":1,' + raw[1:])
        doc = record()
        doc['assets'][-1] = doc['assets'][0]
        with self.assertRaises(ValueError):
            m.validate(json.dumps(doc).encode())

    def test_bad_asset(self):
        for name, value in [('url','https://example.org/test'), ('platform','linux'), ('name','../file'),
                            ('maxProtocol',0), ('minProtocol',2), ('build',True), ('size',2**30), ('sha256','abc')]:
            doc = record()
            doc['assets'][0][name] = value
            with self.assertRaises(ValueError):
                m.validate(json.dumps(doc).encode())

    def test_unknown_key_and_schema(self):
        for field in ['keyId', 'seq', 'schema', 'commit']:
            doc = record()
            doc[field] = 'unknown'
            with self.assertRaises(ValueError):
                m.validate(json.dumps(doc).encode())
