import hashlib
import json
from pathlib import Path
import tempfile
from unittest.mock import patch

from bridge.features.releases import manifest, native
from bridge.features.releases.cache import Cache
from bridge.platforms.host import TARGETS
from test_release_manifest import Signed


class HostInventory(Signed):
    def setUp(self):
        super().setUp()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.cache = Cache(Path(tmp.name))
        self.v1 = self.cache.accept(*self.signed(), 'first')

    def inventory(self):
        doc = dict(schema=2, repository=manifest.REPO, seq=self.v1[0]['seq'], keyId='v1',
                   compatibility=hashlib.sha256(self.v1[1]).hexdigest(), tag='v0.1.0', hosts=[])
        for host, arch in TARGETS.items():
            name = native.filename(host)
            doc['hosts'].append(dict(host=host, arch=arch, source='1'*40, core='2'*40, size=25, notes='',
                                    version='v1.0.0', build=1, dataSchema=1, minInstaller=1, channel='native',
                                    minProtocol=1, maxProtocol=1, name=name, sha256='3'*64,
                                    url=manifest.ROOT+'v0.1.0/'+name))
        return doc

    def accept(self, doc):
        raw = json.dumps(doc).encode()
        return native.accept(self.cache, self.v1, raw, self.key.sign(raw))

    def test_windows_only_patch_preserves_other_assets(self):
        previous = self.accept(self.inventory())
        self.v1 = self.cache.accept(*self.signed(11), 'second')
        doc = self.inventory()
        for row in doc['hosts']:
            if row['host'] == 'windows':
                row.update(sha256='b'*64, build=2, version='v1.0.1')
        current = self.accept(doc)
        for old, new in zip(previous['hosts'], current['hosts']):
            self.assertEqual(old == new, old['host'] != 'windows')
        with self.assertRaises(ValueError):
            self.accept(self.inventory())
        self.v1 = self.cache.accept(*self.signed(12), 'third')
        with self.assertRaises(ValueError):
            self.accept(self.inventory())

    def test_block_replacement_and_wrong_target(self):
        self.accept(self.inventory())
        self.v1 = self.cache.accept(*self.signed(11), 'second')
        for field, value in [('arch', 'i386'), ('url', 'https://example.invalid/'), ('build', True),
                             ('source', 'c'*40), ('sha256', 'b'*64)]:
            doc = self.inventory()
            doc['hosts'][0][field] = value
            with self.assertRaises(ValueError, msg=field):
                self.accept(doc)
        doc = self.inventory()
        doc['compatibility'] = 'b'*64
        with self.assertRaises(ValueError):
            self.accept(doc)

    def test_discovery_pins_the_signature_and_keeps_last_good(self):
        raw, signature = self.signed(11)
        with patch('bridge.features.releases.cache.read_small', side_effect=[(raw, 'e'), (signature, '')]) as read:
            self.cache.refresh()
        self.assertEqual(read.call_args.args[0], manifest.ROOT + 'v0.1.0/update.json.sig')
        doc = self.inventory()
        raw = json.dumps(doc).encode()
        with self.assertRaises(ValueError):
            native.accept(self.cache, self.v1, raw, self.key.sign(raw))
        with self.assertRaises(ValueError):
            native.verify(raw, b'a'*64)

    def test_auto_update_uses_main_latest_and_independent_product_versions(self):
        previous = self.v1[0]
        next_release = dict(previous, seq=11, tag='v0.1.1', assets=[
            dict(a, url=manifest.ROOT + 'v0.1.1/' + a['name']) for a in previous['assets']
        ])
        raw = json.dumps(next_release).encode()
        latest = 'https://github.com/Joyakuku/Code-Assitant/releases/latest/download/update.json'
        base = manifest.ROOT + 'v0.1.1/'
        with patch('bridge.features.releases.cache.read_small',
                   side_effect=[(raw, 'new'), (self.key.sign(raw), '')]) as read:
            self.v1 = self.cache.refresh(manual=False)
        self.assertEqual([c.args[0] for c in read.call_args_list], [latest, base + 'update.json.sig'])
        for a in previous['assets']:
            if a['platform'] in ('android', 'harmony'):
                self.assertEqual(self.cache.entry(a['platform'], a['channel'])['build'], a['build'])

        doc = self.inventory()
        doc['tag'] = next_release['tag']
        doc['hosts'] = [row for row in doc['hosts'] if row['host'] in ('windows', 'linux')]
        for row in doc['hosts']:
            row['url'] = base + row['name']
            if row['host'] == 'windows':
                row.update(version='v1.0.1', build=2)
        raw = json.dumps(doc).encode()
        for system, version in [('linux', 'v1.0.0'), ('win32', 'v1.0.1')]:
            with patch.object(native.sys, 'platform', system), patch.object(native.platform, 'machine', return_value='x86_64'), \
                    patch.object(native, 'read_small', side_effect=[(raw, ''), (self.key.sign(raw), '')]) as read:
                self.assertEqual(native.entry(self.cache)['tag'], version)
            self.assertEqual([c.args[0] for c in read.call_args_list],
                             [base + 'update-v2.json', base + 'update-v2.json.sig'])
