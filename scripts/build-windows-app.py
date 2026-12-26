"""Wrap a local native build with the Windows tray, keeping their runtimes separate."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
QT_LICENSES = {
    'GPL-3.0-only.txt': '8ceb4b9ee5adedde47b31e975c1d90c73ad27b6b165a1dcd80c7c545eb65b903',
    'LGPL-3.0-only.txt': 'da7eabb7bafdf7d3ae5e9f223aa5bdc1eece45ac569dc21b3b037520b4464768',
}


def build(native, dest, cache):
    from bridge.app.tray import QApplication, icon
    from bridge.features.releases import windows_entry
    app = QApplication(['icon'])
    entry = ROOT / 'scripts/windows_app.py'
    cert = native / 'native/_internal/bridge/features/auth/cacert.pem'
    # GUI and gateway must agree on the local control protocol.
    for name in ('desktop.py', 'run.py', 'gateway-version.json', 'scripts/gateway-resources.json',
                 *(p.relative_to(ROOT) for p in (ROOT/'bridge').rglob('*.py'))):
        if (native/name).read_bytes() != (ROOT/name).read_bytes():
            raise ValueError(f'Rebuild the native gateway first: {name}')
    if not (native/'native/codex-mobile-gateway.exe').is_file():
        raise ValueError('Missing native gateway')
    archive = dest.parent / (dest.name + '.zip')
    if dest.exists() or archive.exists():
        raise ValueError('Use a fresh output path')
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as temp:
        work = Path(temp)
        ico = work/'gateway.ico'
        if not icon(True).pixmap(64, 64).save(str(ico), 'ICO'):
            raise RuntimeError('Cannot create icon')
        subprocess.run([sys.executable, '-B', '-m', 'PyInstaller', '--windowed', '--onedir',
                        '--noupx', '--name', 'Code-Assitant', '--contents-directory', '_tray',
                        '--icon', ico, '--paths', ROOT, '--specpath', work, '--workpath', work/'build',
                        '--distpath', work/'dist', '--add-data', str(cert)+':bridge/features/auth', entry],
                       cwd=ROOT, check=True, env=dict(os.environ, PYINSTALLER_CONFIG_DIR=str(work/'cache')))
        folder = work/'dist/Code-Assitant'
        shutil.copytree(native, folder/'gateway')
        notices = folder/'notices'
        notices.mkdir()
        for name, digest in QT_LICENSES.items():
            if cache:
                raw = (cache/name).read_bytes()
            else:
                url = 'https://raw.githubusercontent.com/qt/qtbase/v6.12.1/LICENSES/' + name
                with urllib.request.urlopen(url, timeout=30) as resp:
                    raw = resp.read(100000)
            if hashlib.sha256(raw).hexdigest() != digest:
                raise ValueError('Qt license checksum mismatch')
            (notices/name).write_bytes(raw)
        shutil.copyfile(Path(sys.base_prefix)/'LICENSE.txt', notices/'Python.txt')
        shutil.copyfile(entry, notices/entry.name)
        shutil.copyfile(ROOT/'docs/windows-app.md', folder/'使用说明.md')
        index = windows_entry.build_index(folder)
        subprocess.run([folder/'Code-Assitant.exe', '--self-check'], check=True, timeout=40)
        windows_entry.verify(folder, index)
        with zipfile.ZipFile(work/'app.zip', 'x', compression=zipfile.ZIP_DEFLATED) as out:
            for path in sorted(folder.rglob('*')):
                if path.is_symlink() or path.name in ('.local', '.tmp', '__pycache__') or path.suffix == '.log':
                    raise ValueError('Unexpected local file in package')
                if path.is_file():
                    out.write(path, Path(dest.name)/path.relative_to(folder))
        subprocess.run([sys.executable, '-B', ROOT/'scripts/check-artifact-privacy.py', work/'app.zip'],
                       cwd=ROOT, check=True)
        folder.rename(dest)
        (work/'app.zip').rename(archive)
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        Path(str(archive)+'.sha256').write_text(digest+'  '+archive.name+'\n', encoding='ascii')
        print(archive, digest)
        print('Windows-x64-SHA256:', digest)
        print('Windows-entry-SHA256:', index)
        from bridge.clients.codex.desktop_runtime_bundle import bundle_digest
        print('Windows-native-SHA256:', bundle_digest(dest/'gateway/native'))


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('native', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--license-dir', type=Path)
    args = parser.parse_args()
    os.environ['QT_QPA_PLATFORM'] = 'offscreen'
    build(args.native.resolve(), args.output.resolve(), args.license_dir)
