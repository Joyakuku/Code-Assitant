"""Probe actual ZIP contents away from the original tree, without starting a gateway."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

from gateway_assembly import archive


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('folder', type=Path)
    parser.add_argument('--zip', type=Path, required=True)
    args = parser.parse_args()
    archive(args.folder, args.zip)
    with tempfile.TemporaryDirectory(dir=args.zip.parent) as tmp:
        with zipfile.ZipFile(args.zip) as bundle:
            bundle.extractall(tmp)
            for row in bundle.infolist():
                if row.external_attr >> 16 & 0o111:
                    (Path(tmp)/row.filename).chmod(0o755)
        root = Path(tmp).resolve()
        exe = root / 'native' / ('codex-mobile-gateway.exe' if sys.platform == 'win32' else 'codex-mobile-gateway')
        subprocess.run([sys.executable, '-B', str(root/'run.py'), '--help'], cwd=root, check=True)
        subprocess.run([sys.executable, '-B', str(root/'manage.py'), '--help'], cwd=root, check=True)
        subprocess.run([str(exe), '--check-codex-runtime'], cwd=root, check=True)
        subprocess.run([str(exe), '--check-native-gateway'], cwd=root, check=True, timeout=45)
        # No endpoint is provided. Missing hook dispatch must not become approval.
        decision = subprocess.run([str(exe), 'antigravity-hook', 'pre_tool_use', '--state-dir', str(root/'no-hooks')],
                                  cwd=root, check=True, input=b'{}', stdout=subprocess.PIPE, timeout=10)
        if json.loads(decision.stdout) != {'decision': 'ask'}:
            raise ValueError('Antigravity approval boundary changed')
        descriptor = json.loads((root/'gateway-host.json').read_bytes())
        print(json.dumps(dict(descriptor, size=args.zip.stat().st_size,
                              sha256=hashlib.sha256(args.zip.read_bytes()).hexdigest()), sort_keys=True))


if __name__ == '__main__':
    main()
