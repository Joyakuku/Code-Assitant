"""Verify an extracted DSH package snapshot or a historical pinned checkout."""
import argparse
import hashlib
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def verify(source, root=ROOT):
    lock = json.loads((root/'bridge/clients/deepseek/plugin-source.json').read_text())
    if 'snapshotVersion' in lock:
        # An unpublished local build has no upstream commit. Compare the exact
        # extracted package and the shipped sources with the reviewed LF hashes.
        names = {path.relative_to(source).as_posix() for path in source.rglob('*') if path.is_file()}
        if names != set(lock['files']) or names != set(lock['sha256']):
            raise ValueError('DSH plugin snapshot file list drift')
        for name, target in lock['files'].items():
            for path in (source/name, root/target):
                payload = path.read_bytes().replace(b'\r\n', b'\n')
                if path.is_symlink() or hashlib.sha256(payload).hexdigest() != lock['sha256'][name]:
                    raise ValueError('DSH plugin source drift: '+name)
        if json.loads((source/'package.json').read_bytes())['version'] != lock['snapshotVersion']:
            raise ValueError('DSH plugin snapshot version drift')
        return 'snapshot '+lock['snapshotVersion']
    commit = lock['commit']
    def original(name):
        return subprocess.check_output(['git', '-C', str(source), 'show', commit+':'+name])
    for name, target in lock['files'].items():
        if (root/target).read_bytes() != original(name):
            raise ValueError('DSH plugin source drift: '+target)
    upstream = json.loads(original('package.json'))
    bundled = json.loads((root/'bridge/clients/deepseek/plugin/package.json').read_text())
    for field in lock['manifestFields']:
        if upstream.get(field) != bundled.get(field):
            raise ValueError('DSH plugin manifest drift: '+field)
    for field, change in lock.get('manifestOverrides', {}).items():
        if (field in lock['manifestFields'] or upstream.get(field) != change['upstream'] or
                bundled.get(field) != change['bundled']):
            raise ValueError('DSH plugin reviewed manifest override drift: '+field)
    return commit


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--plugin-repo', type=Path, required=True)
    args = parser.parse_args()
    print('DSH bundled source matches '+verify(args.plugin_repo))
