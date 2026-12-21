"""Build and probe one native host from a clean source checkout or unpacked host.

Requires PyInstaller and the platform compilers. No login, service, signing,
network access or application control occurs during the probes.
"""
import argparse
import hashlib
import io
import zipfile
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.dont_write_bytecode = True
from bridge.features.releases.launcher import tree_digest

NAME = 'codex-mobile-gateway'
EXE = '.exe' if sys.platform == 'win32' else ''
RESOURCES = 'scripts/gateway-resources.json'


CERTIFI = (
    'https://files.pythonhosted.org/packages/6d/39/5eec3296860b94ac20bb8ed807725b88f6adfab3f343df592afd975f5f86/'
    'certifi-2026.11.20-py3-none-any.whl',
    '7422df25243767b9877031a2248cb14d09ddac9beee846f4cef3d5c9191d488f')
CONPTY = (
    'https://api.nuget.org/v3-flatcontainer/microsoft.windows.console.conpty/1.25.261218001/'
    'microsoft.windows.console.conpty.1.25.261218001.nupkg',
    '86e2d70f26646b6d717471d31d3c66651de9c2d96fd3e893a798e1682c9054ed')


def dependency(spec, cache):
    url, digest = spec
    if cache is None:
        from urllib.request import urlopen
        with urlopen(url, timeout=45) as response:
            data = response.read(32 * 1024 * 1024 + 1)
    else:
        data = (cache/url.rsplit('/', 1)[1]).read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError('Native dependency checksum mismatch: '+url.rsplit('/', 1)[1])
    return zipfile.ZipFile(io.BytesIO(data))


def support_files(target, cache=None):
    # Extract explicit members only, including the licenses. No package scripts run.
    internal = target/'native/_internal'
    notices = target/'licenses'
    notices.mkdir()
    with dependency(CERTIFI, cache) as package:
        ca = internal/'bridge/features/auth/cacert.pem'
        ca.parent.mkdir(parents=True, exist_ok=True)
        ca.write_bytes(package.read('certifi/cacert.pem'))
        (notices/'certifi.txt').write_bytes(package.read('certifi-2026.11.20.dist-info/licenses/LICENSE'))
    if sys.platform != 'win32':
        return
    with dependency(CONPTY, cache) as package:
        folder = internal/'conpty'
        folder.mkdir()
        (folder/'conpty.dll').write_bytes(package.read('runtimes/win-x64/native/conpty.dll'))
        for arch in ('x64', 'arm64', 'x86'):
            (folder/arch).mkdir()
            (folder/arch/'OpenConsole.exe').write_bytes(package.read('build/native/runtimes/'+arch+'/OpenConsole.exe'))
        # The locked NuGet package declares MIT in the nuspec, without a LICENSE member.
        (notices/'ConPTY.nuspec').write_bytes(package.read('Microsoft.Windows.Console.ConPTY.nuspec'))
        mit = (target/'bridge/clients/LICENSE.coding-mobile').read_text(encoding='utf-8')
        (notices/'ConPTY.txt').write_text('MIT License\n\nCopyright © Microsoft Corporation\n\n'+
                                         mit[mit.index('Permission is hereby granted'):], encoding='utf-8')


def helpers(target):
    if sys.platform == 'linux':
        return []
    target.mkdir(parents=True)
    result = []
    if sys.platform == 'win32':
        sources = ROOT / 'bridge/platforms/windows'
        framework = Path(os.environ['SystemRoot']) / 'Microsoft.NET/Framework64/v4.0.30319'
        for source, name in [('codex-launcher', 'codex-launcher'), ('codex-quit-helper', 'codex-quit-helper'),
                             ('claude-helper', 'claude-bridge-helper')]:
            exe = target / (name + EXE)
            refs = (['System.Web.Extensions.dll'] if source == 'codex-launcher' else
                    ['WPF/WindowsBase.dll', 'WPF/UIAutomationClient.dll', 'WPF/UIAutomationTypes.dll'])
            subprocess.run([str(framework/'csc.exe'), '/nologo', '/optimize+', '/codepage:65001', '/target:exe',
                            '/out:'+str(exe), *['/reference:'+str(framework/ref) for ref in refs],
                            str(sources/(source+'.cs'))], check=True)
            result.append(exe)
    elif sys.platform == 'darwin':
        sources = ROOT / 'bridge/platforms/macos'
        for source, name in [('codex-launcher', 'codex-launcher'), ('zcode-helper', 'zcode-bridge-helper'),
                             ('claude-helper', 'claude-bridge-helper')]:
            exe = target / name
            subprocess.run(['xcrun', 'swiftc', '-O', str(sources/(source+'.swift')), '-o', str(exe)], check=True)
            result.append(exe)
    else:
        raise ValueError('Unsupported native host')
    return result


def source_tree(target):
    data = set(json.loads((ROOT / RESOURCES).read_text(encoding='utf-8')))
    data.update((RESOURCES, 'gateway-version.json', 'NOTICE', 'LICENSE'))
    if (ROOT / 'gateway-host.json').exists():
        data.add('gateway-host.json')
    names = data | {'run.py', 'desktop.py', 'manage.py', 'stop.py', 'requirements-optional.txt', 'requirements-tray.txt'}
    names.update(path.relative_to(ROOT).as_posix() for path in (ROOT/'bridge').rglob('*.py'))
    for name in sorted(names):
        source = ROOT/name
        if (not source.is_relative_to(ROOT) or source.resolve() != source or not source.is_file()
                or any(part.startswith('.') for part in source.relative_to(ROOT).parts)):
            raise ValueError('Invalid native source member '+name)
        destination = target/name
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, destination)
    return data


def freeze(work, target, data, binaries):
    command = [sys.executable, '-B', '-m', 'PyInstaller', '--onedir', '--noupx',
               '--name', NAME, '--paths', str(target), '--specpath', str(work), '--workpath', str(work/'build'),
               '--distpath', str(work/'dist'), '--collect-submodules', 'bridge',
               '--collect-submodules', 'keyring.backends', '--hidden-import', 'paramiko']
    for name in sorted(data):
        command += ['--add-data', str(target/name)+':'+str(Path(name).parent)]
    for path in binaries:
        command += ['--add-binary', str(path)+':client-helpers']
    subprocess.run([*command, str(target/'desktop.py')], cwd=target, check=True,
                   env={**os.environ, 'PYTHONDONTWRITEBYTECODE':'1', 'PYINSTALLER_CONFIG_DIR':str(work/'cache')})
    bundle = work/'dist'/NAME
    # The updater does not admit links. Materialize only links confined to this onedir.
    for path in bundle.rglob('*'):
        if path.is_symlink() and not path.resolve(strict=True).is_relative_to(bundle):
            raise ValueError('External dependency link')
    shutil.copytree(bundle, target/'native', symlinks=False)


def probe(work, target, binaries):
    exe = target/'native'/(NAME+EXE)
    before = tree_digest(target)
    env = {**os.environ, 'HOME':str(work), 'USERPROFILE':str(work), 'CODEX_HOME':str(work/'fixture'),
           'PYTHONDONTWRITEBYTECODE':'1'}
    for key in ('PYTHONPATH', 'PYTHONHOME', 'CODEX_CLI_PATH', 'CMB_CODEX_DESKTOP_CONFIGURATION'):
        env.pop(key, None)

    def run(*argv):
        return subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              cwd=work, env=env, check=True, timeout=45).stdout.strip()

    for path in binaries:
        run(str(path), '--self-check')
        run(str(target/'native/_internal/client-helpers'/path.name), '--self-check')
    if run(str(exe), '--check-codex-runtime') != b'codex-desktop-runtime v1':
        raise ValueError('Codex runtime probe failed')
    if run(str(exe), '--check-native-gateway') != before.encode():
        raise ValueError('Frozen process selected a different installation')
    run(str(exe), '--gateway-run', sys.executable, '--', '--help')
    run(sys.executable, '-B', str(target/'run.py'), '--help')
    if before != tree_digest(target):
        raise ValueError('Probe changed installed files')
    return before


def main():
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument('--output-dir', required=True, type=Path)
    parser.add_argument('--dependency-dir', type=Path, help='Offline directory of pinned wheel and NuGet files')
    args = parser.parse_args()
    output = args.output_dir.absolute()
    if output.is_symlink() or (output.exists() and any(output.iterdir())):
        parser.error('Use an empty output directory')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix='.native-build-') as tmp:
        work = Path(tmp).resolve()
        target = work/'package'
        data = source_tree(target)
        binaries = helpers(target/'dist/client-helpers')
        freeze(work, target, data, binaries)
        support_files(target, args.dependency_dir)
        digest = probe(work, target, binaries)
        if output.exists():
            output.rmdir()
        target.rename(output)
        print('Verified native gateway', sys.platform, digest)


if __name__ == '__main__':
    main()
