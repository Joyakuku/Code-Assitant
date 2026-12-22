"""Build a host tree from two immutable Git commits, without switching checkouts."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import shutil
import zipfile

ROOT = Path(__file__).resolve().parents[1]
HOSTS = {'linux': 'x86_64', 'windows': 'x86_64', 'macos': 'arm64'}
# These modules are imported on more than one host (including the remote
# worker and WSL paths). Their ownership must remain with the core.
SHARED = {
    'linux': 'codex_daemon_env codex_cli_control',
    'macos': 'desktop force_exit release_identity signed_peer claude zcode_pipe codex_daemon_env',
    'windows': 'session wsl wsl_account_runtime desktop claude codex_daemon_env',
}
ROOT_FILES = {'desktop.py', 'run.py', 'manage.py', 'stop.py', 'LICENSE', 'NOTICE', 'requirements-optional.txt', 'requirements-tray.txt',
              'gateway-version.json', 'scripts/gateway-resources.json', 'scripts/build-native-gateway.py'}


def git(*args):
    return subprocess.check_output(['git', *args], cwd=ROOT)


def paths(commit):
    if not re.fullmatch('[a-f0-9]{40}', commit):
        raise ValueError('A full commit id is required')
    data = git('ls-tree', '-r', '-z', commit, '--', 'bridge', *sorted(ROOT_FILES))
    result = {}
    for line in data.decode().strip('\0').split('\0'):
        head, name = line.split('\t', 1)
        mode, kind, digest = head.split()
        if kind != 'blob' or mode not in ('100644', '100755') or '\\' in name or '..' in name.split('/'):
            raise ValueError('Unsafe source path')
        result[name] = (mode, digest)
    return result


def owner(name):
    parts = name.split('/')
    if len(parts) < 4 or parts[:2] != ['bridge', 'platforms'] or parts[2] not in HOSTS:
        return 'core'
    family = parts[2]
    if parts[-1] == '__init__.py' or Path(name).stem in SHARED[family].split():
        return 'core'
    return family


def core_lock(files, commit, host):
    core = [(name, *files[name]) for name in sorted(files) if owner(name) == 'core']
    version = json.loads(git('show', commit + ':gateway-version.json'))
    return dict(contract=1, host=host, arch=HOSTS[host], core=commit,
                version=version['tag'], dataSchema=version['dataSchema'], minProtocol=1, maxProtocol=1,
                toolchain={'python': '3.13', 'pyinstaller': '6.17.0'},
                resources=hashlib.sha256(git('show', commit + ':scripts/gateway-resources.json')).hexdigest(),
                tree=hashlib.sha256(json.dumps(core, separators=(',', ':')).encode()).hexdigest())


def blobs(entries):
    # One batch, independent of checkout filters, EOL settings and the working tree.
    data = subprocess.check_output(['git', 'cat-file', '--batch'], cwd=ROOT,
                                   input=''.join(v[1]+'\n' for v in entries.values()).encode())
    stream = io.BytesIO(data)
    for name, (mode, digest) in entries.items():
        oid, kind, size = stream.readline().decode().split()
        if oid != digest or kind != 'blob':
            raise ValueError('Unexpected Git object')
        raw = stream.read(int(size))
        if stream.read(1) != b'\n':
            raise ValueError('Truncated Git object')
        yield name, mode, raw


def assemble(host, source, dest, core=None):
    files = paths(source)
    if core is None:
        lock = json.loads(git('show', source + ':gateway-core.lock'))
        core = lock['core']
        common = paths(core)
        if core_lock(common, core, host) != lock:
            raise ValueError('Core lock mismatch')
    else:
        if core != source:
            raise ValueError('Only the initial baseline may use an unlocked source')
        common = files
    selected = {k: v for k, v in common.items() if owner(k) == 'core'}
    # The installed version belongs to the host, not the compatibility channel.
    selected['gateway-version.json'] = files['gateway-version.json']
    selected.update((k, v) for k, v in files.items() if owner(k) == host)
    if not ROOT_FILES.issubset(selected):
        raise ValueError('Missing core inputs: ' + str(ROOT_FILES - selected.keys()))
    dest.mkdir(parents=True, exist_ok=False)
    for name, mode, data in blobs(selected):
        path = dest / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        path.chmod(int(mode, 8) & 0o777)
    index = dest / 'scripts/gateway-resources.json'
    resources = json.loads(index.read_bytes())
    resources = [name for name in resources if owner(name) in (host, 'core')]
    if not set(resources) <= selected.keys():
        raise ValueError('Missing resource')
    index.write_bytes((json.dumps(resources, indent=2) + '\n').encode())
    descriptor = dict(contract=1, host=host, arch=HOSTS[host], core=core, source=source)
    (dest / 'gateway-host.json').write_bytes((json.dumps(descriptor, sort_keys=True) + '\n').encode())


def contract(folder):
    """Keep lifecycle sockets within the native byte limit, even in deep worktrees."""
    probe = folder.resolve()/'.tmp'/('中 ' + 'x'*8)/'serve.sock'
    if sys.platform != 'win32' and len(os.fsencode(probe)) >= (104 if sys.platform == 'darwin' else 108):
        # The private short-lived copy contains only assembled inputs, never user state.
        with tempfile.TemporaryDirectory(prefix='gw-',dir='/tmp') as tmp:
            return _contract(shutil.copytree(folder, Path(tmp)/'.tmp'/'s'))
    return _contract(folder)


def _contract(folder):
    core = json.loads((folder / 'gateway-host.json').read_bytes())['core']
    cases = ['test_gateway_contract', 'test_platform', 'test_bridge', 'test_private_gateway',
             'private_workspace_http', 'pipe_fixture', 'test_session_resume', 'test_codex_runtime_observation', 'test_gateway_console']
    tests = folder / 'tests'
    tests.mkdir()
    for case in cases:
        path = 'tests/' + case + '.py'
        (folder/path).write_bytes(git('show', core + ':' + path))
    for pattern, keyword in [('test_gateway_contract.py', ''), ('test_session_resume.py', ''),
                             ('test_codex_runtime_observation.py', ''), ('test_gateway_console.py', ''),
                             ('test_platform.py', 'test_gateway_process_start_auth_and_graceful_stop')]:
        # The pinned console tests patch Windows CLI discovery even on POSIX.
        # Only that suite gets the fixtures, in a disposable copy outside the package.
        with tempfile.TemporaryDirectory(dir=folder.parent) as scratch:
            run_at = folder
            if pattern == 'test_gateway_console.py' and not (folder/'bridge/platforms/windows/auto_serve.py').exists():
                run_at = shutil.copytree(folder, Path(scratch)/'console')
                for module in ('auto_serve', 'serve', 'gateway_serve'):
                    fixture = 'bridge/platforms/windows/' + module + '.py'
                    (run_at/fixture).write_bytes(git('show', core + ':' + fixture))
            subprocess.run([sys.executable, '-B', '-m', 'unittest', 'discover', '-s', 'tests', '-p', pattern,
                        *(['-k', keyword] if keyword else [])], cwd=run_at, check=True)


def archive(folder, out):
    with zipfile.ZipFile(out, 'x') as target:
        for p in sorted(folder.rglob('*')):
            if p.is_symlink():
                raise ValueError('Cannot package links')
            if not p.is_file():
                continue
            item = zipfile.ZipInfo(p.relative_to(folder).as_posix())
            item.create_system = 3
            item.external_attr = (0o100755 if p.stat().st_mode & 0o111 else 0o100644) << 16
            target.writestr(item, p.read_bytes(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('host', choices=HOSTS)
    parser.add_argument('output', type=Path, nargs='?')
    parser.add_argument('--lock-core')
    parser.add_argument('--source', default=git('rev-parse', 'HEAD').decode().strip())
    parser.add_argument('--baseline', action='store_true')
    parser.add_argument('--contract', action='store_true')
    parser.add_argument('--zip', type=Path)
    args = parser.parse_args()
    if args.lock_core:
        if args.output or args.baseline or args.zip or args.contract:
            parser.error('Lock updates must be reviewed separately')
        lock = core_lock(paths(args.lock_core), args.lock_core, args.host)
        if git('branch', '--show-current').decode().strip() != 'gateway/' + args.host:
            parser.error('Update the lock only on its target host branch')
        (ROOT/'gateway-core.lock').write_text(json.dumps(lock, indent=2) + '\n', encoding='utf-8')
        return
    if not args.output:
        parser.error('Output directory required')
    assemble(args.host, args.source, args.output, args.source if args.baseline else None)
    if args.zip:
        archive(args.output, args.zip)
    if args.contract:
        contract(args.output)


if __name__ == '__main__':
    main()
