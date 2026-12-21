#!/usr/bin/env python3
"""Build an unsigned HarmonyOS HAP and tracked source ZIP with an existing SDK."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
LOCAL_ASSETS = ('mobile/shared/vendor/xterm', 'mobile/shared/vendor/katex', 'mobile/shared/vendor/mermaid', 'mobile/shared/client-icons',
                'mobile/shared/mermaid-render-shell.html', 'mobile/shared/mermaid-renderer.js',
                'mobile/shared/mermaid-render-frame.js')
SOURCE_PATHS = ('mobile/harmony', *LOCAL_ASSETS, 'package.json',
                'scripts/build-mobile-harmony.py', 'scripts/prepare-harmony.py',
                'mobile/NOTICE.md', 'mobile/licenses', 'LICENSE', 'NOTICE')
REQUIRED_SOURCES = ('mobile/harmony/AppScope/app.json5', 'mobile/harmony/build-profile.json5',
                    'mobile/harmony/entry/src/main/module.json5', 'mobile/harmony/README.md',
                    'mobile/harmony/INSTALL.md', 'scripts/build-mobile-harmony.py',
                    'scripts/prepare-harmony.py', 'mobile/shared/vendor/katex/katex.min.css', 'mobile/shared/vendor/mermaid/mermaid.min.js',
                    'mobile/shared/vendor/xterm/xterm.js', 'mobile/shared/mermaid-render-shell.html', 'package.json', 'LICENSE',
                    'mobile/harmony/entry/src/main/cpp/bridge_cloud.cpp',
                    'mobile/harmony/entry/src/main/cpp/CMakeLists.txt',
                    'mobile/harmony/entry/src/main/cpp/exports.map',
                    'mobile/harmony/entry/src/main/cpp/private_net.h',
                    'mobile/harmony/entry/src/main/ets/services/PrivateNetwork.ets',
                    *('mobile/harmony/tsnet/'+name for name in
                      ('build.py', 'overlay.py', 'go.mod', 'go.sum', 'main.go', 'input.go', 'route.go', 'store.go', 'tunnel.go', 'LICENSE.tailscale')),
)


def source_archive(root, destination):
    names = subprocess.check_output(['git', 'ls-files', '-z', '--', *SOURCE_PATHS], cwd=root).decode().split('\0')
    names = sorted(name for name in names if name)
    if not set(REQUIRED_SOURCES).issubset(names):
        raise RuntimeError('HarmonyOS source archive is missing project resources.')
    for name in names:
        file = root/name
        if (file.is_symlink() or not file.is_file() or not file.resolve().is_relative_to(root.resolve())
                or any(part in ('.idea', '.hvigor', 'oh_modules', 'build', 'signing') for part in Path(name).parts)
                or file.suffix.lower() in ('.so', '.p12', '.pfx', '.pem', '.jks', '.keystore', '.p7b', '.cer', '.hap')
                or file.name == 'local.properties'):
            raise RuntimeError('HarmonyOS source archive only accepts regular tracked source files: '+name)
    with zipfile.ZipFile(destination, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
        for name in names:
            archive.write(root/name, name)
    return names


def verify_hap(file, metadata, generated):
    with zipfile.ZipFile(file) as archive:
        if archive.testzip() is not None:
            raise RuntimeError('Invalid HarmonyOS HAP.')
        app = json.loads(archive.read('module.json'))['app']
        if any(app.get(key) != metadata[key] for key in ('bundleName', 'versionName', 'versionCode')):
            raise RuntimeError('HarmonyOS package identity/version mismatch.')
        if not archive.read('ets/modules.abc'):
            raise RuntimeError('HarmonyOS package has no compiled entry module.')
        for component in ('cloud', 'tsnet'):
            native = f'libs/arm64-v8a/libbridge_{component}.so'
            if native not in archive.namelist() or not archive.read(native).startswith(b'\x7fELF'):
                raise RuntimeError(f'HarmonyOS package has no native {component} library.')
        allowed = {'reading/preview.html', 'reading/preview.js', 'terminal/screen.html', 'terminal/screen.js'}
        allowed.update('generated/'+p.relative_to(generated).as_posix() for p in generated.rglob('*') if p.is_file())
        raw = {name.removeprefix('resources/rawfile/') for name in archive.namelist()
               if name.startswith('resources/rawfile/') and not name.endswith('/')}
        if raw != allowed or any('offline-shell/' in name or name.endswith(('assistant.js', 'mobile-offline.js',
                'mobile-ui.js', 'mobile-download.js', 'offline-reader.html', 'index.html')) for name in raw):
            raise RuntimeError('Unexpected HarmonyOS raw assets: '+str(sorted(raw ^ allowed)))
        for source in generated.rglob('*'):
            if source.is_file() and archive.read('resources/rawfile/generated/'+source.relative_to(generated).as_posix()) != source.read_bytes():
                raise RuntimeError('HarmonyOS package resources do not match the source.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-only', action='store_true')
    parser.add_argument('--output-dir', type=Path, default=ROOT/'dist/mobile-preview')
    parser.add_argument('--tools', type=Path, default=ROOT/'.local/tools/harmony/command-line-tools')
    parser.add_argument('--work-dir', type=Path, default=ROOT/'.tmp/harmony-build')
    args = parser.parse_args()
    version = json.loads((ROOT/'package.json').read_text())['version']
    metadata = json.loads((ROOT/'mobile/harmony/AppScope/app.json5').read_text())['app']
    if metadata['versionName'] != version:
        raise RuntimeError('HarmonyOS version must match package.json before building.')
    output = args.output_dir.resolve(); output.mkdir(parents=True, exist_ok=True)
    prefix = 'Code-Assitant-'+version+'-HarmonyOS'
    source = output/(prefix+'-source.zip')
    names = source_archive(ROOT, source)
    print('Tracked HarmonyOS source files:', len(names), flush=True)
    if not args.source_only:
        tools, work = args.tools.resolve(), args.work_dir.resolve()
        if not work.as_posix().isascii():
            raise RuntimeError('Hvigor requires an ASCII-only --work-dir path.')
        if not (tools/'bin/hvigorw').is_file() or not (tools/'ohpm/bin/ohpm').is_file():
            raise RuntimeError('Existing HarmonyOS Command Line Tools are required; no SDK is installed by this script.')
        if not os.environ.get('JAVA_HOME'):
            raise RuntimeError('Set JAVA_HOME to an existing compatible JDK.')
        work.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix='source-', dir=work) as temporary:
            stage = Path(temporary)
            with zipfile.ZipFile(source) as archive: archive.extractall(stage)
            project = stage/'mobile/harmony'
            profile = json.loads((project/'build-profile.json5').read_text())
            if profile['app']['signingConfigs']:
                raise RuntimeError('The public HarmonyOS build must not contain signing configuration.')
            generated = project/'entry/src/main/resources/rawfile/generated'
            subprocess.run([sys.executable, '-B', stage/'scripts/prepare-harmony.py',
                            '--native-sdk', tools/'sdk/default/openharmony/native'], check=True)
            (project/'.ohpmrc').write_text('cache='+str(tools.parent/'ohpm-cache')+'\nstrict_ssl=true\n')
            env = {**os.environ, 'DEVECO_NODE_HOME': str(tools/'tool/node'), 'DEVECO_SDK_HOME': str(tools/'sdk'),
                   'PATH': str(tools/'tool/node/bin')+os.pathsep+os.environ['PATH'],
                   'HVIGOR_USER_HOME': str(work/'hvigor-user'),
                   'npm_config_cache': str(tools.parent/'npm-cache')}
            subprocess.run([tools/'ohpm/bin/ohpm', 'install'], cwd=project, env=env, check=True)
            subprocess.run([tools/'bin/hvigorw', 'assembleHap', '--mode', 'module', '-p', 'product=default',
                            '-p', 'module=entry@default', '-p', 'buildMode=release', '--no-daemon'],
                           cwd=project, env=env, check=True)
            hap = project/'entry/build/default/outputs/default/entry-default-unsigned.hap'
            verify_hap(hap, metadata, generated)
            shutil.copy2(hap, output/(prefix+'-unsigned.hap'))
    for file in sorted(output.glob(prefix+'-*')):
        print(file.name, 'SHA-256', hashlib.sha256(file.read_bytes()).hexdigest())


if __name__ == '__main__':
    main()
