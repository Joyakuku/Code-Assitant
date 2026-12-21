#!/usr/bin/env python3
"""Stage only the local terminal and reading engines, icons and notices."""
import argparse
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path
import shutil
import re

ROOT = Path(__file__).resolve().parents[1]
ICONS = ('codex', 'claude', 'antigravity', 'zcode', 'deepseek')


def prepare(destination):
    destination.mkdir(parents=True, exist_ok=True)
    # Upgrade a previously generated tree without deleting unrelated paths.
    for name in ('channel-link.js', 'mobile-offline.js', 'mobile-clipboard.js', 'mobile-ui.js', 'mobile-system-bars.js'):
        (destination / name).unlink(missing_ok=True)
    legacy = destination / 'offline-shell'
    if legacy.is_dir() and not legacy.is_symlink():
        shutil.rmtree(legacy)
    icons = destination / 'client-icons'
    icons.mkdir(exist_ok=True)
    for name in ICONS:
        shutil.copyfile(ROOT / f'mobile/shared/client-icons/{name}.png', icons / f'{name}.png')
    terminal = destination / 'terminal'
    terminal.mkdir(exist_ok=True)
    for name in ('xterm.js', 'xterm.css', 'addon-fit.js', 'LICENSE-xterm', 'LICENSE-fit'):
        shutil.copyfile(ROOT / 'mobile/shared/vendor/xterm' / name, terminal / name)
    shutil.copyfile(ROOT / 'mobile/shared/mermaid-render-shell.html', destination / 'mermaid-render-shell.html')
    licenses = destination / 'licenses'
    licenses.mkdir(exist_ok=True)
    for source, name in (('LICENSE', 'LICENSE'), ('mobile/harmony/tsnet/LICENSE.tailscale', 'LICENSE.tailscale'), ('NOTICE', 'NOTICE'),
                         ('mobile/NOTICE.md', 'Mobile-NOTICE.md')):
        shutil.copyfile(ROOT / source, licenses / name)
    preview = destination / 'preview'
    for package in ('mermaid', 'katex'):
        vendor = preview / 'vendor' / package
        vendor.mkdir(parents=True, exist_ok=True)
        for name in ('LICENSE', f'{package}.min.js'):
            shutil.copyfile(ROOT / 'mobile/shared/vendor' / package / name, vendor / name)
    for name in ('mermaid-renderer.js', 'mermaid-render-frame.js'):
        shutil.copyfile(ROOT / 'mobile/shared' / name, preview / name)
    katex = ROOT / 'mobile/shared/vendor/katex'
    fonts = preview / 'vendor/katex/fonts'
    fonts.mkdir(exist_ok=True)
    mapping = {}
    css = (katex / 'katex.min.css').read_text(encoding='utf-8')
    for name in sorted(set(re.findall(r'url\(fonts/(KaTeX_[A-Za-z0-9_-]+\.woff2)\)', css))):
        data = (katex / 'fonts' / name).read_bytes()
        (fonts / name).write_bytes(data)
        relative = f'fonts/{name}'
        hashed = relative + '?v=' + hashlib.sha256(data).hexdigest()
        css = css.replace(f'url({relative})', f'url({hashed})')
        mapping['vendor/katex/' + hashed] = name
    if not mapping or css.count('.woff2') != css.count('.woff2?v='):
        raise ValueError('Unrecognized KaTeX font reference')
    css = re.sub(r',url\(fonts/KaTeX_[A-Za-z0-9_-]+\.(?:woff|ttf)\) format\("[^"]+"\)', '', css)
    (preview / 'vendor/katex/katex.min.css').write_text(css, encoding='utf-8')
    (destination / 'reading-fonts.json').write_text(json.dumps(mapping) + '\n', encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--destination', type=Path,
                        default=ROOT / 'mobile/harmony/entry/src/main/resources/rawfile/generated')
    parser.add_argument('--native-sdk', type=Path, help='OHOS Native SDK for the embedded tsnet library')
    args = parser.parse_args()
    prepare(args.destination)
    # dev-cli stages the project separately and supplies DEVECO_SDK_HOME.
    entry = args.destination.resolve().parents[4] if args.destination.resolve().parts[-5:] == (
        'src', 'main', 'resources', 'rawfile', 'generated') else None
    sdk = args.native_sdk
    if not sdk and os.environ.get('DEVECO_SDK_HOME') and entry and (entry.parent/'tsnet/build.py').is_file():
        sdk = Path(os.environ['DEVECO_SDK_HOME'])/'default/openharmony/native'
    if sdk:
        if not entry or entry.name != 'entry':
            parser.error('Use an entry/src/main/resources/rawfile/generated destination for a native build')
        subprocess.run([sys.executable, '-B', ROOT/'mobile/harmony/tsnet/build.py', sdk,
                        entry/'libs/arm64-v8a/libbridge_tsnet.so'], check=True)
