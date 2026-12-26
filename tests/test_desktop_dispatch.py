"""Run private child roles in isolation, never against real desktop profiles."""
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from bridge.clients.codex import desktop_runtime as runtime

ROOT = Path(__file__).resolve().parents[1]


class DesktopDispatchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        spec = importlib.util.spec_from_file_location('native_dispatch', ROOT/'desktop.py')
        cls.role = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.role)

    def test_mixed_and_unknown_roles_never_reach_their_handlers(self):
        for args in ([], ['--web'], ['serve', '--port', '8787'],
                     ['serve', '--data-dir', str(ROOT), '--terminal-child', 'cmd'],
                     ['zcode-pipe-host', '--application', str(ROOT)],
                     ['codex-desktop-runtime', '--configuration', str(ROOT), 'app-server'],
                     ['--terminal-child', 'relative'], ['--terminal-child', str(ROOT), 'arg']):
            with self.subTest(args=args), self.assertRaises(ValueError):
                self.role.main(args)

    def test_runtime_does_not_interpret_native_arguments_after_separator(self):
        with patch.object(self.role, '_runtime') as handler:
            argv = ['--version', 'a b', '--configuration', 'serve', '--']
            self.role.main(['codex-desktop-runtime', '--configuration', str(ROOT), '--', *argv])
            handler.return_value.assert_called_once_with(str(ROOT), argv)

    def test_serve_uses_existing_private_server_and_rejects_other_origins(self):
        with tempfile.TemporaryDirectory(dir=ROOT/'.tmp') as root, \
                patch('run.local_origin', side_effect=ValueError('no Serve')) as private, \
                patch('run.Bridge') as bridge, patch.dict(os.environ, {'CODEX_HOME': root}), \
                patch('sys.stderr'):
            with self.assertRaises(SystemExit):
                # The Windows entry creates its own user-only DACL. A prebuilt
                # generic temporary folder may be owned by Administrators.
                self.role.main(['serve', '--data-dir', str(Path(root).resolve() / 'private')])
            private.assert_called_once()
            bridge.assert_not_called()

    def test_frozen_hook_and_wrong_platform_cannot_discard_or_expand_args(self):
        with patch.object(sys, 'frozen', True, create=True), \
                patch('bridge.clients.antigravity.hook_client.main', return_value=0) as hook:
            args = ['pre_tool_use', '--state-dir', str(ROOT)]
            self.assertEqual(self.role.main(['antigravity-hook', *args]), 0)
            hook.assert_called_once_with(args)
            with self.assertRaises(ValueError):
                self.role.main(['antigravity-hook', *args, '--extra'])
            hook.assert_called_once()

    def test_frozen_dependency_digest_rejects_corruption_before_loading_archive(self):
        spec = importlib.util.spec_from_file_location('build_native', ROOT/'scripts/build-native-gateway.py')
        build = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(build)
        with tempfile.TemporaryDirectory(dir=ROOT/'.tmp') as root:
            for dependency in (build.CERTIFI, build.CONPTY):
                (Path(root)/dependency[0].rsplit('/', 1)[1]).write_bytes(b'bad archive')
                with self.assertRaisesRegex(ValueError, 'checksum'):
                    build.dependency(dependency, Path(root))

    def test_windows_source_starts_only_its_own_packaged_host(self):
        from bridge.resources import native_gateway_command
        with tempfile.TemporaryDirectory(dir=ROOT/'.tmp') as tmp, patch.object(sys, 'platform', 'win32'):
            root = Path(tmp).resolve()
            self.assertIsNone(native_gateway_command(root))
            exe = root / 'native' / 'codex-mobile-gateway.exe'
            exe.parent.mkdir()
            exe.write_bytes(b'fixture')
            self.assertEqual(native_gateway_command(root), [str(exe), '--gateway-run', sys.executable, '--'])
            with patch.object(sys, 'frozen', True, create=True):
                self.assertIsNone(native_gateway_command(root))
            if os.name != 'nt':
                external = root / 'replacement'
                exe.rename(external)
                exe.symlink_to(external)
                with self.assertRaises(ValueError):
                    native_gateway_command(root)

    def test_windows_runtime_validates_stdio_capability_without_requiring_unix_proxy(self):
        with patch.object(sys, 'platform', 'win32'), patch.object(subprocess, 'run') as run:
            run.return_value.stdout = '--listen stdio://'
            runtime.validate_runtime('fixture-cli')
            self.assertEqual(run.call_args.args[0], ['fixture-cli', 'app-server', '--help'])
            run.assert_called_once()
            run.return_value.stdout = 'unknown'
            with self.assertRaises(ValueError):
                runtime.validate_runtime('fixture-cli')

    def test_private_terminal_and_zcode_dispatch(self):
        platform = 'windows' if os.name == 'nt' else 'posix'
        with patch('bridge.platforms.'+platform+'.terminal.child_main') as terminal, \
                patch('bridge.clients.zcode.'+('pipe_host' if sys.platform == 'darwin' else 'local_pipe_host')+'.serve') as holder:
            self.role.main(['--terminal-child', sys.executable])
            terminal.assert_called_once_with(sys.executable)
            self.role.main(['zcode-pipe-host', '--data-dir', str(ROOT), '--application', sys.executable])
            holder.assert_called_once_with(str(ROOT), sys.executable)


@unittest.skipUnless(sys.platform == 'linux', 'POSIX shell and ownership checks')
class LinuxSourceTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(dir=ROOT/'.tmp', prefix='桌面 入口 ')
        self.addCleanup(temporary.cleanup)
        self.home = Path(temporary.name).resolve()
        self.cli = self.home/'original cli'
        self.cli.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\ncat\nexit 17\n')
        self.cli.chmod(0o700)
        self.launcher = runtime.directory(self.home)/'codex-cli'

    def invoke(self):
        env = {**os.environ, 'HOME':str(self.home), 'CODEX_HOME':str(self.home), 'CODEX_CLI_PATH':str(self.launcher)}
        result = subprocess.run([self.launcher, '--version', 'a "字"', '--', '$HOME'], input=b'abc\0def\n',
                                capture_output=True, timeout=8, cwd=self.home, env=env)
        self.assertEqual(result.returncode, 17, result.stderr)
        self.assertEqual(result.stdout, '--version\na "字"\n--\n$HOME\nabc\0def\n'.encode())

    def test_retained_dispatch_is_stable_after_checkout_removal_and_failure(self):
        command = runtime.prepare_command(self.home, self.cli)
        retained = Path(command[1])
        self.assertTrue(retained.is_relative_to(runtime.directory(self.home)))
        self.assertNotIn(str(ROOT/'desktop.py'), command)
        runtime.configure(self.home, self.home/'App', self.cli, prepared=command)
        with patch.object(runtime, 'project_root', return_value=self.home/'missing'):
            self.invoke()
        self.assertFalse(list(retained.parent.rglob('__pycache__')))
        runtime._peer_adapter(runtime.settings(self.home))
        (retained.parent/'bridge/clients/codex/desktop_runtime_host.py').unlink()
        self.invoke()
        retained.unlink()
        self.invoke()

    def test_missing_entry_fails_before_configuration_or_desktop_registration(self):
        for content in (None, 'import no_such_desktop_module'):
            with self.subTest(content=content), patch.object(runtime, 'project_root', return_value=self.home):
                if content:
                    (self.home/'desktop.py').write_text(content)
                with self.assertRaisesRegex(ValueError, '启动组件'):
                    runtime.prepare_command(self.home, self.cli)
                self.assertFalse(self.launcher.parent.exists())

    def test_no_retry_after_dispatcher_has_consumed_stdin(self):
        root = runtime.private_directory(runtime.directory(self.home))
        fake = self.home/'gateway'
        fake.write_text('#!/bin/sh\nif [ "$1" = "--check-codex-runtime" ]; then exit 0; fi\ncat\nexit 41\n')
        fake.chmod(0o700)
        (root/'settings.json').write_text('{}')
        runtime._write(self.launcher, runtime._shell_launcher_script(self.home, self.cli, command=[str(fake)]), 0o700)
        result = subprocess.run([self.launcher, 'app-server'], input=b'only once', capture_output=True, timeout=8)
        self.assertEqual((result.returncode, result.stdout), (41, b'only once'))
