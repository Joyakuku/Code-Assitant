"""Source-only layout contracts; never build helpers or contact a desktop/SSH host."""
import ast
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path, PurePosixPath

from bridge.clients.codex.remote import RemoteCatalog, RemoteCliModels
from bridge.clients.claude.remote import worker_source as claude_worker_source
from bridge.features.auth import tls
from bridge.features.accounts.wsl_account_payload import worker_source
from bridge.resources import project_root, source_text


ROOT = Path(__file__).resolve().parents[1]
SSH_SOURCES = {
    'bridge/clients/claude/history.py': ['image_event'],
    'bridge/clients/claude/remote_worker.py': ['profile', 'command', 'resume'],
    'bridge/clients/claude/file_archive.py': ['archive_paths', 'state', 'change', 'supported'],
    'bridge/features/sessions/store.py': ['SessionStore'],
    'bridge/features/sessions/message_management.py': ['snapshot', 'mutate'],
    'bridge/clients/codex/catalog.py': ['Catalog'],
    'bridge/clients/codex/remote_models.py': ['remote_model_worker'],
    'bridge/clients/codex/configuration.py': ['magpie_managed'],
    'bridge/features/sessions/create.py': ['create_empty', 'fork_copy', 'rename_thread'],
    'bridge/features/sessions/organization.py': ['organization'],
    'bridge/features/accounts/models.py': ['model_ids'],
    'bridge/clients/claude/creation.py': ['creation_launch_options'],
    'bridge/features/accounts/draft_identity.py': ['draft_identity', 'codex_account_identity'],
    'bridge/features/auth/tls.py': ['client_context'],
    'bridge/features/workspace/workspace.py': ['Workspace', 'operate'],
    'bridge/features/terminals/manager.py': ['CommandJob', 'serve_remote'],
    'bridge/features/terminals/completion.py': ['complete_path'],
    'bridge/platforms/posix/terminal.py': ['TerminalSession', 'remote_main'],
}
PLATFORM_SOURCES = {
    'bridge/platforms/codex_daemon_env.py',
    'bridge/platforms/linux/codex_daemon_env.py',
    'bridge/platforms/linux/codex_cli_control.py',
    'bridge/platforms/macos/codex_daemon_env.py',
    'bridge/platforms/macos/force_exit.py',
    'bridge/platforms/windows/codex_daemon_env.py',
}
WSL_ACCOUNT_SOURCES = {'bridge/features/accounts/wsl_account_worker.py',
                       'bridge/platforms/codex_process_identity.py',
                       *('bridge/vendor/wsl_tomli/'+name for name in
                         ('__init__.py', '_parser.py', '_re.py', '_types.py'))}
CONNECTORS = {'bridge/clients/claude/connector.js', 'bridge/clients/deepseek/host.mjs'}
NATIVE_SOURCES = {'bridge/platforms/macos/claude-helper.swift',
                  'bridge/platforms/macos/zcode-helper.swift',
                  'bridge/platforms/macos/codex-launcher.swift',
                  'bridge/platforms/macos/update-launcher.swift',
                  'bridge/platforms/windows/claude-helper.cs',
                  'bridge/platforms/windows/codex-quit-helper.cs',
                  'bridge/platforms/windows/codex-launcher.cs'}

ISOLATED_DEFINITIONS = r'''
import importlib.util, json, pathlib, shutil, sys
from unittest.mock import patch
assert importlib.util.find_spec('bridge') is None, 'Local bridge package leaked into isolated interpreter'
def guard(event, args):
    if event in ('subprocess.Popen', 'os.system', 'os.exec', 'os.posix_spawn', 'socket.connect', 'socket.bind'):
        raise AssertionError('Payload attempted an operation: ' + event)
    if event == 'import' and (args[0] == 'bridge' or args[0].startswith('bridge.')):
        raise AssertionError('Payload imported the local package: ' + args[0])
sys.addaudithook(guard)
results = []
with patch.object(pathlib.Path, 'home', return_value=pathlib.Path.cwd()), patch.object(shutil, 'which', return_value='/fixture/codex'):
    for case in json.load(sys.stdin):
        namespace = {'__name__': 'isolated_payload', '__file__': str(pathlib.Path.cwd()/'payload.py')}
        exec(case['source'], namespace)
        assert all(name in namespace for name in case['symbols']), case['name']
        assert not any(name == 'bridge' or name.startswith('bridge.') for name in sys.modules)
        results.append(case['name'])
print(json.dumps(results))
'''


def path_expression(node, names):
    """Evaluate only constant path concatenations, never calls or build code."""
    if isinstance(node, ast.Name):
        return names[node.id]
    if isinstance(node, ast.Constant):
        return node.value
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Div):
        return path_expression(node.left, names) / path_expression(node.right, names)
    raise AssertionError('Build resource path is not a static path expression')


class ResourceLayoutTests(unittest.TestCase):
    def test_readiness_requires_complete_confined_resources(self):
        from bridge.resources import gateway_resources_ready
        self.assertTrue(gateway_resources_ready(ROOT))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            manifest = root / 'scripts/gateway-resources.json'
            manifest.parent.mkdir()
            names = ['desktop.py', 'bridge/features/sessions/store.py']
            for name in [*names, 'run.py', 'bridge/api/httpd.py']:
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text('# fixture')
            for entries in ([], {}, names[:1], names * 2, names + ['web/index.html'],
                            names + ['bridge/../run.py'], names + ['bridge/missing.py']):
                manifest.write_text(json.dumps(entries))
                self.assertFalse(gateway_resources_ready(root))
            manifest.write_text(json.dumps(names))
            self.assertTrue(gateway_resources_ready(root))
            (root / 'desktop.py').write_text('')
            self.assertFalse(gateway_resources_ready(root))

    def test_v1_archive_retains_only_inert_installer_marker(self):
        import subprocess
        from unittest.mock import patch
        import zipfile
        from scripts import gateway_assembly, release

        files = ['desktop.py', 'run.py', 'manage.py', 'gateway-version.json', 'bridge/app/lifecycle.py',
                 'bridge/api/httpd.py', 'bridge/features/releases/launcher.py', 'scripts/gateway-resources.json']
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def git(*args):
                subprocess.run(['git', '-c', 'core.autocrlf=false', *args], cwd=root,
                               stdout=subprocess.PIPE, check=True)

            git('init', '--quiet')
            for name in [*files, 'scripts/build-native-gateway.py', 'web/private.html']:
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_bytes(b'committed\n')
            git('add', '.')
            git('update-index', '--chmod=+x', 'run.py')
            git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.org',
                'commit', '--quiet', '--no-gpg-sign', '-m', 'fixture')
            (root / 'run.py').write_bytes(b'uncommitted\r\n')
            git('add', 'run.py')
            with patch.object(gateway_assembly, 'ROOT', root):
                release.archive(root)
            with zipfile.ZipFile(Path(directory) / 'Code-Assitant-Gateway.zip') as bundle:
                self.assertEqual(set(bundle.namelist()), set(files) | {'web/assets.json'})
                for name in files:
                    self.assertEqual(bundle.read(name), b'committed\n')
                    self.assertEqual(bundle.getinfo(name).external_attr >> 16,
                                     0o100755 if name == 'run.py' else 0o100644)
                self.assertEqual(json.loads(bundle.read('web/assets.json')), {})
                self.assertEqual(bundle.getinfo('web/assets.json').external_attr >> 16 & 0o111, 0)

    def test_gateway_is_api_only_and_has_no_mobile_assets(self):
        manifest = json.loads((ROOT / 'scripts/gateway-resources.json').read_text())
        self.assertFalse(any(name.startswith(('web/', 'mobile/')) for name in manifest))
        self.assertFalse((ROOT / 'web').exists())

    def test_gateway_manifest_contains_all_remote_sources_and_client_assets(self):
        manifest = json.loads((ROOT/'scripts/gateway-resources.json').read_text())
        self.assertEqual(len(manifest), len(set(manifest)))
        self.assertEqual({name for name in manifest if name.endswith('.py')},
                         set(SSH_SOURCES) | PLATFORM_SOURCES | WSL_ACCOUNT_SOURCES |
                         {'desktop.py', 'bridge/clients/websocket.py', 'bridge/features/workspace/visualize.py',
                          'bridge/features/sessions/index_archive.py'})
        self.assertTrue(CONNECTORS <= set(manifest))
        self.assertIn('bridge/clients/LICENSE.coding-mobile', manifest)
        self.assertIn('bridge/vendor/wsl_tomli/LICENSE', manifest)
        for relative in manifest:
            with self.subTest(resource=relative):
                path = PurePosixPath(relative)
                self.assertFalse(path.is_absolute())
                self.assertNotIn('..', path.parts)
                self.assertTrue((ROOT/relative).is_file())
        self.assertEqual(project_root(), ROOT)

    def test_all_eight_ssh_sources_define_without_an_installed_bridge_package(self):
        # The real catalog builder combines TLS/model/catalog definitions and
        # removes package imports. Test its output, not a duplicate assembler.
        combined = {'bridge/features/auth/tls.py', 'bridge/features/accounts/models.py',
                    'bridge/clients/codex/configuration.py',
                    'bridge/clients/codex/catalog.py'}
        source = RemoteCatalog('fixture-host')._source()
        for node in ast.walk(ast.parse(source)):
            if isinstance(node, ast.ImportFrom):
                self.assertEqual(node.level, 0)
                self.assertFalse((node.module or '').startswith('bridge'))
            elif isinstance(node, ast.Import):
                self.assertFalse(any(name.name.startswith('bridge') for name in node.names))
        cases = [{'name': 'catalog-with-models-and-tls', 'source': source,
                  'symbols': [symbol for name in sorted(combined) for symbol in SSH_SOURCES[name]]}]
        cases.append({'name': 'native-cli-models-with-platform-readers',
                      'source': RemoteCliModels._source(),
                      'symbols': ['remote_model_worker', 'read_daemon_environment']})
        cases.append({'name': 'wsl-accounts-with-models-and-tls',
                      'source': worker_source()+'\nassert codex_updater(Path("/unused"),"/fixture/codex",[b"codex",b"app-server",b"--managed-daemon"],{},Path.cwd()) is None\n',
                      'symbols': ['AccountStore', 'execute', 'fetch_models', 'model_catalog', 'codex_updater']})
        for relative, symbols in SSH_SOURCES.items():
            if relative not in combined:
                cases.append({'name': relative, 'source': claude_worker_source() if relative == 'bridge/clients/claude/remote_worker.py' else source_text(relative.removeprefix('bridge/')),
                              'symbols': symbols})
        (ROOT/'.tmp').mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT/'.tmp') as folder:
            result = subprocess.run([sys.executable, '-I', '-S', '-B', '-c', ISOLATED_DEFINITIONS],
                                    input=json.dumps(cases), cwd=folder, text=True,
                                    capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout+result.stderr)
        self.assertEqual(json.loads(result.stdout), [case['name'] for case in cases])

    def test_client_templates_and_native_sources_are_at_platform_paths(self):
        from bridge.clients.claude import adapter as claude
        from bridge.clients.deepseek import adapter as deepseek
        from bridge.clients.deepseek import setup as deepseek_setup
        self.assertEqual(Path(claude.__file__).with_name('connector.js'), ROOT/'bridge/clients/claude/connector.js')
        self.assertEqual(Path(deepseek.__file__).with_name('host.mjs'), ROOT/'bridge/clients/deepseek/host.mjs')
        self.assertEqual(Path(deepseek_setup.__file__).with_name('host.mjs'), ROOT/'bridge/clients/deepseek/host.mjs')
        for relative in CONNECTORS | NATIVE_SOURCES:
            with self.subTest(resource=relative):
                self.assertTrue((ROOT/relative).is_file())
                self.assertGreater((ROOT/relative).stat().st_size, 0)


if __name__ == '__main__':
    unittest.main()
