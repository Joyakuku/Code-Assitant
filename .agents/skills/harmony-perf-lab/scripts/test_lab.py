"""Synthetic host-only checks. No SDK, device or signing credentials required."""
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import build
import device
import lab
from build import Failure


def sample(index, failed=False):
    lines = [f'LAB1,{index},15']
    if index == 0:
        lines += ['cold,0,60,200,5,30,50'] + ['warm,1,15,200,5,0,10'] * 12
    for n in range(device.COUNTS[index]):
        for arm in (n % 2, 1-n % 2):
            count = 2 if failed else 3
            lines.append(f'read,{n},{arm},{count},{120-arm*60},1,1,300')
            if failed:
                break
        if failed:
            break
    if index:
        lines.extend(['dials,20,0,0', 'ip,50,0,2000,60,1,3000'])
    return lines + ['ENDLAB']


class Fake:
    def __init__(self, fail=False):
        self.calls = []
        self.fail = fail

    def install(self, hap):
        self.calls.append(hap)

    def measure(self, order, receive, key):
        self.calls.append(order)
        for i, val in enumerate('0' + order + '0'):
            if self.fail and i == 3:
                raise Failure('batch-timeout')
            receive(i, device.parse(sample(int(val)), int(val)))


class LabTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.tmp = Path(temp.name)

    def test_lock(self):
        with lab.exclusive(self.tmp), self.assertRaisesRegex(Failure, 'busy'), lab.exclusive(self.tmp):
            self.fail()

    def test_hilog(self):
        sink = device.Collector('abcdefgh', '03')
        lines = [f'x PAIR/abcdefgh/1/{i}/{v}' for i, v in enumerate(sample(3))]
        sink.feed('unrelated sensitive content\n' + '\n'.join(lines[1:]))
        self.assertIsNone(sink.ready(1))
        sink.feed('\n'.join(reversed(lines)))
        self.assertEqual(sink.ready(1), device.parse(sample(3), 3))
        with self.assertRaises(Failure):
            sink.feed('PAIR/abcdefgh/1/0/LAB1,3,99')
        with self.assertRaises(Failure):
            sink.feed('PAIR/abcdefgh/1/1/private text')

    def test_bad_rows(self):
        for line in ['text,1', 'read,0,1,3,100,2,3,4', 'read,0,0,3,-1,2,3,4', 'read,0,0,3,5,1,1,secret']:
            rows = sample(2)
            rows[1] = line
            with self.assertRaises(Failure):
                device.parse(rows, 2)
        with self.assertRaises(Failure):
            device.parse(sample(0), 1)
        self.assertFalse(device.parse(sample(4, True), 4)['complete'])

    def test_stats(self):
        row = device.parse(sample(2), 2)
        self.assertEqual(lab.summarize([row])[0][-2:], ['—', '—'])
        self.assertEqual(lab.summarize([row, row, device.parse(sample(2, True), 2)])[0],
                         ['S2', 20, 1, 10, 120, 60, 60, 120, 60])

    def test_restore_resume(self):
        state = dict(mode='matrix', records=[], attempts=[])
        for fail in [True, False]:
            attempt = dict(status='running', seconds=0, checks={}, builds=[])
            state['attempts'].append(attempt)
            fake = Fake(fail)
            def test():
                lab.matrix(fake, 'normal', 'paired', 'key', state, attempt, lambda: lab.report(self.tmp, state))
            if fail:
                with self.assertRaisesRegex(Failure, 'timeout'):
                    test()
            else:
                test()
            self.assertEqual(fake.calls, ['paired', device.ORDER if fail else device.ORDER[2:], 'normal'])
            self.assertEqual(attempt['restore'], 'verified')
        self.assertEqual({r['index'] for r in state['records']}, set(range(8)))
        self.assertEqual(sum(1 for r in state['records'] if r['slot'] >= 0), len(device.ORDER))
        self.assertIn('W0', (self.tmp / 'report.html').read_text())

    def test_unknown_install_not_replayed(self):
        dev = device.Device.__new__(device.Device)
        dev.current = ('id', 1, 2)
        with patch.object(dev, 'inspect', side_effect=[dev.current, ('id', 1, 3)]), \
                patch.object(dev, 'hdc', side_effect=Failure('timeout')) as call, self.assertRaises(Failure):
            dev.install('file')
        call.assert_called_once_with('install', 'install', '-r', 'file', timeout=120)

    def test_identity_and_target(self):
        meta = dict(bundleName='test', versionCode=1, versionName='1')
        info = dict(**meta, signatureInfo={'appId':'test_1'}, installTime=1, updateTime=2)
        self.assertEqual(device.identity('test:\n' + json.dumps(info), meta), ('test_1', 1, 2))
        with patch.dict(os.environ, HPL_TARGET='first'), patch.object(device, 'run', return_value='first\nsecond'), \
                self.assertRaisesRegex(Failure, 'target-count'):
            device.Device(meta)

    def test_hdc_transcript(self):
        dev = device.Device.__new__(device.Device)
        dev.current, dev.bundle = ('id', 1, 2), 'test'
        received = []
        def hdc(label, *args):
            if label == 'launch':
                return 'start ability successfully'
            return '\n'.join([f'PAIR/test/{s}/{n}/{line}' for s, index in enumerate([0, 6, 0])
                              for n, line in enumerate(sample(index))] + ['PAIR/test/done'])
        with patch.object(dev, 'hdc', hdc), patch.object(dev, 'inspect', return_value=dev.current), \
                patch.object(device.time, 'sleep'), patch.object(device.secrets, 'token_hex', return_value='test'):
            dev.measure('6', lambda _, r: received.append(r['index']), 'key')
        self.assertEqual(received, [0, 6, 0])

    def test_json5_only_in_pipe(self):
        profile = self.tmp / 'input'
        profile.write_text("// test\n{app:{name:'fixture',},}")
        self.assertEqual(build.read_profile(profile), {'app': {'name': 'fixture'}})
        profile.write_text("{app: private_fixture,}")
        with self.assertRaisesRegex(Failure, '^signing-json5$'):
            build.read_profile(profile)
        profile.write_text('{"app":{}}')
        with patch.object(build.subprocess, 'run') as node:
            self.assertEqual(build.read_profile(profile), {'app': {}})
            node.assert_not_called()

    def test_cache_ignores_only_warning_time(self):
        def probe(second, jdk='21', version='6.26.22'):
            output = f'\x1b[1;33m[2026-12-16 12:34:{second}]WARNING: JDK {jdk}\x1b[0m\n{version}'
            with patch.object(build, 'run', return_value=output) as call:
                result = build.hvigor_version(self.tmp)
                call.assert_called_once_with('hvigor', ['hvigorw', '--version'], self.tmp)
                return result
        self.assertEqual(probe(20), probe(21))
        self.assertNotEqual(probe(20), probe(21, '17'))
        self.assertNotEqual(probe(20), probe(21, version='6.26.23'))

    def test_recovery_rejects_media_hooks_and_product_requires_real_entries(self):
        rows = {'ets/modules.abc': b'older workbench', 'libs/arm64-v8a/libbridge_cloud.so': b'privateNet',
                'libs/arm64-v8a/libbridge_tsnet.so': b'private'}
        from unittest.mock import Mock
        package = Mock()
        package.read.side_effect = rows.__getitem__
        build.check_variant(package)
        with self.assertRaisesRegex(Failure, 'missing-workbench'):
            build.check_variant(package, product=True)
        rows['libs/arm64-v8a/libbridge_cloud.so'] += b'mediaReset'
        with self.assertRaisesRegex(Failure, 'unexpected-media-probe'):
            build.check_variant(package)
        with self.assertRaisesRegex(Failure, 'missing-overlay'):
            build.check_variant(package, media=True)
        rows['ets/modules.abc'] += b'mediaCaps'
        rows['libs/arm64-v8a/libbridge_cloud.so'] += b'mediaCaps'
        build.check_variant(package, media=True)
        with self.assertRaisesRegex(Failure, 'unexpected-media-probe'):
            build.check_variant(package)

    def test_build_variants_and_cache(self):
        files = []
        for name in ('certpath', 'profile', 'storeFile'):
            file = self.tmp / name
            file.write_text('fixture')
            files.append((name, str(file)))
        profile = self.tmp / 'settings'
        profile.write_text(json.dumps(dict(app=dict(products=[dict(name='default', signingConfig='d')],
            signingConfigs=[dict(name='d', material=dict(files))]))))
        calls = []
        def command(label, args, cwd=None, **options):
            if label in ('untracked', 'stage-pairs'):
                return real(label, args)
            calls.append(label)
            if label == 'build-tsnet':
                args[-1].parent.mkdir(parents=True, exist_ok=True)
                args[-1].write_bytes(b'\x7fELF' + (b'BridgeLab' if (cwd / 'tsnet/lab.go').exists() else b''))
            if label == 'hvigor':
                hap = cwd / 'entry/build/default/outputs/default/entry-default-signed.hap'
                hap.parent.mkdir(parents=True)
                with zipfile.ZipFile(hap, 'w') as z:
                    app = json.loads((cwd / 'AppScope/app.json5').read_text())
                    z.writestr('module.json', json.dumps(app))
                    z.writestr('ets/modules.abc', (cwd / 'entry/src/main/ets/entryability/EntryAbility.ets').read_bytes() +
                               b'WindowPanel SketchBoard windowPlayer')
                    z.writestr('libs/arm64-v8a/libbridge_cloud.so', b'\x7fELF windowPlayer privateNet '
                               b'OH_VideoDecoder_RenderOutputBufferAtTime librcp_c.so libnative_window.so '
                               b'libnative_vsync.so libnative_media_vdec.so')
                    z.write(cwd / 'entry/libs/arm64-v8a/libbridge_tsnet.so', 'libs/arm64-v8a/libbridge_tsnet.so')
                    raw = cwd / 'entry/src/main/resources/rawfile'
                    for path in raw.rglob('*'):
                        if path.is_file():
                            z.write(path, 'resources/rawfile/' + str(path.relative_to(raw)))
            return ''
        real = build.run
        def make(i, paired, native='native', sdk='toolchain'):
            return build.build(self.tmp / str(i), paired, self.tmp / 'cache',
                               (self.tmp, profile, 'trusted', native, sdk), batch_key='a'*32)
        with patch.object(build, 'run', command), patch.object(build, 'signature', return_value='trusted') as verify:
            normal = make(0, False)[0]
            paired = make(1, True)[0]
            self.assertNotEqual(normal, paired)
            self.assertTrue(make(2, True)[2]['hap_hit'])
            self.assertEqual(calls.count('build-tsnet'), 2)
            paired.write_bytes(b'corrupt')
            self.assertTrue(make(3, True)[2]['native_hit'])
            self.assertFalse(make(4, True, 'other', 'new')[2]['native_hit'])
            verify.return_value = 'wrong'
            with self.assertRaisesRegex(Failure, 'signature-mismatch'):
                make(5, False)


if __name__ == '__main__':
    unittest.main()
