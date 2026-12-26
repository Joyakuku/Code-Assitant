"""Build the gateway archive, or inventory verified draft assets for signing."""
import argparse
import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from bridge.features.releases import manifest as m


def version():
    tag = json.loads((ROOT / 'gateway-version.json').read_text())['tag']
    android, build = re.search(r'^version: (\d+\.\d+\.\d+)\+(\d+)', (ROOT / 'mobile/flutter/pubspec.yaml').read_text(), re.M).groups()
    harmony = json.loads((ROOT / 'mobile/harmony/AppScope/app.json5').read_text())['app']
    if harmony['versionName'] != json.loads((ROOT / 'package.json').read_text())['version']:
        raise ValueError('HarmonyOS version mismatch')
    a, b, c = map(int, tag[1:].split('.'))
    if max(b, c) >= 1000:
        raise ValueError('Version segment overflow')
    seq = a * 1000000 + b * 1000 + c
    return tag, seq, {'android': (android, int(build)), 'harmony': (harmony['versionName'], harmony['versionCode']),
                      'gateway': (tag[1:], seq)}


def archive(out):
    files = subprocess.check_output(['git', 'ls-files', '-z', '--', 'bridge', 'desktop.py', 'run.py', 'manage.py', 'stop.py', 'requirements-optional.txt', 'requirements-tray.txt',
                                     'gateway-version.json', 'LICENSE', 'NOTICE', 'scripts/gateway-resources.json'],
                                    cwd=ROOT).decode().split('\0')[:-1]
    if not {'run.py', 'manage.py', 'desktop.py', 'gateway-version.json', 'bridge/app/lifecycle.py'} <= set(files):
        raise ValueError('Incomplete gateway archive')
    with zipfile.ZipFile(out / m.ASSETS['gateway', 'public'], 'w') as z:
        # v0.11.0 requires this filename during staging. It is never served.
        z.writestr(zipfile.ZipInfo('web/assets.json'), b'{}\n')
        for name in sorted(files):
            path = ROOT / name
            if path.is_symlink() or not path.is_file():
                raise ValueError('Unexpected source path')
            info = zipfile.ZipInfo(name)
            info.create_system = 3
            info.external_attr = (0o100755 if os.access(path, os.X_OK) else 0o100644) << 16
            z.writestr(info, path.read_bytes(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)


def android_package():
    # Read the integrated mobile source, including when auditing older release tags.
    source = (ROOT / 'mobile/flutter/android/app/build.gradle.kts').read_text(encoding='utf-8')
    packages = re.findall(r'^\s*applicationId\s*=\s*"([^"]+)"\s*$', source, re.M)
    if len(packages) != 1 or packages[0] not in (
            'io.github.try2love.code_assistant', 'io.github.try2love.code_assistant.preview'):
        raise ValueError('Unexpected Android package')
    return packages[0]


def inventory(out, notes, commit, tag):
    expected, seq, versions = version()
    if tag != expected:
        raise ValueError('Tag and source differ')
    android_id = android_package()
    assets = []
    for (platform, channel), name in m.ASSETS.items():
        path = out / name
        v, build = versions[platform]
        assets.append(dict(platform=platform, channel=channel, version=v, build=build,
                           package={'android': android_id,
                                    'harmony': 'io.github.try2love.codexbridge.harmony.experimental',
                                    'gateway': 'Code-Assitant'}[platform],
                           targets={'android': ['arm64-v8a', 'x86_64'], 'harmony': ['arm64-v8a'],
                                    'gateway': ['linux', 'darwin', 'win32']}[platform],
                           name=name, size=path.stat().st_size, sha256=m.digest(path), url=m.ROOT + tag + '/' + name,
                           minProtocol=1, maxProtocol=1))
    record = dict(schema=1, keyId='v1', seq=seq, tag=tag, commit=commit, notes=notes, assets=assets,
                  publishedAt=datetime.datetime.now(datetime.timezone.utc).isoformat())
    raw = json.dumps(record, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode()
    m.validate(raw)
    checksums = ''.join(item['sha256'] + '  ' + item['name'] + '\n' for item in assets)
    return raw, checksums.encode()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['archive', 'checksums', 'manifest', 'verify'])
    parser.add_argument('out', type=Path)
    parser.add_argument('--tag')
    parser.add_argument('--commit')
    parser.add_argument('--notes', type=Path)
    args = parser.parse_args()
    out = args.out.resolve()
    if args.action == 'archive':
        return archive(out)
    raw, sums = inventory(out, args.notes.read_text(encoding='utf-8') if args.notes else '', args.commit, args.tag)
    if args.action == 'checksums':
        (out / 'SHA256SUMS').write_bytes(sums)
        return
    if sums != (out / 'SHA256SUMS').read_bytes():
        raise ValueError('Draft checksums differ')
    if args.action == 'manifest':
        (out / 'update.json').write_bytes(raw)
        return
    signed = m.verify((out / 'update.json').read_bytes(), (out / 'update.json.sig').read_bytes())
    expected = json.loads(raw)
    expected['publishedAt'] = signed['publishedAt']
    if signed != expected:
        raise ValueError('Release contents differ from signed manifest')
    print('Verified release', args.tag, args.commit)


if __name__ == '__main__':
    main()
