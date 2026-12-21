"""Linux source/fixture contracts; native Desktop acceptance is separate."""
import configparser
import json
import os
import shlex
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from bridge.clients.codex import desktop_runtime as runtime
from bridge.platforms.linux import codex_launch

ROOT = Path(__file__).resolve().parents[1]


@unittest.skipIf(os.name == 'nt', 'Linux desktop fixtures require POSIX paths and locking')
class LinuxDesktopTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(dir=ROOT/'.tmp')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.home = self.root/'home';self.home.mkdir()
        self.app = self.root/'App/Codex';self.app.parent.mkdir()
        self.app.write_bytes(b'fixture');self.app.chmod(0o700)
        resources = self.app.parent/'resources';resources.mkdir()
        (resources/'app.asar').write_bytes(b'fixture')
        self.cli = resources/'codex';self.cli.write_bytes(b'fixture');self.cli.chmod(0o700)
        self.system = self.root/'system/applications';self.system.mkdir(parents=True)
        self.user = self.home/'data'
        self.entry = self.system/'codex.desktop'
        self.original = '[Desktop Entry]\nType=Application\nName=Codex\nIcon=codex\nExec="'+str(self.app)+'" %U\n'
        self.entry.write_text(self.original)
        environment = patch.dict(os.environ, {'XDG_DATA_HOME': str(self.user), 'XDG_DATA_DIRS': str(self.system.parent)})
        environment.start();self.addCleanup(environment.stop)

    def legacy_registration(self):
        root = runtime.private_directory(runtime.directory(self.home))
        value = {'version': 1, 'home': str(self.home), 'application': str(self.app), 'cli': str(self.cli),
                 'command': [sys.executable, str(self.root/'removed-checkout/desktop.py')]}
        runtime._write(root/'settings.json', json.dumps(value))
        runtime._write(root/'codex-cli', runtime._legacy_launcher(self.home, value), 0o700)
        runtime.record_preparation(self.home, 'old-initialization')
        return root, value

    @unittest.skipUnless(sys.platform == 'linux', 'Linux source snapshot and ordinary GUI entry')
    def test_registration_repairs_removed_legacy_checkout_without_consuming_pending_start(self):
        root, value = self.legacy_registration()
        self.assertFalse(Path(value['command'][-1]).exists())
        pending = (root/'preparation.json').read_bytes()
        with patch.object(runtime, 'validate_runtime') as validate, \
                patch.object(runtime, 'spawn_native') as start, patch.object(runtime, 'connect') as connect:
            runtime.register_desktop_launch(self.home, self.app, self.cli)
            self.assertTrue(runtime.launch_registered(self.home))
            command = runtime.settings(self.home)['command']
            self.assertTrue(Path(command[-1]).is_relative_to(root/'bundles'))
            self.assertTrue(Path(command[-1]).is_file())
            paths = [root/'codex-cli', root/'settings.json', root/'takeover.json', self.user/'applications/codex.desktop']
            stamp = [(file.stat().st_ino, file.stat().st_mtime_ns) for file in paths]
            runtime.register_desktop_launch(self.home, self.app, self.cli)
            self.assertEqual(stamp, [(file.stat().st_ino, file.stat().st_mtime_ns) for file in paths])
            self.assertEqual((root/'preparation.json').read_bytes(), pending)
            self.assertEqual(self.entry.read_text(), self.original)
            validate.assert_called_once_with(self.cli)
            start.assert_not_called()
            connect.assert_not_called()
            runtime.release_takeover(self.home)
            self.assertFalse(runtime.launch_registered(self.home))
            self.assertTrue(runtime.takeover_disabled(self.home))
            runtime.register_desktop_launch(self.home, self.app, self.cli)
            self.assertTrue(runtime.launch_registered(self.home))
            self.assertFalse(runtime.takeover_disabled(self.home))
            self.assertEqual((root/'preparation.json').read_bytes(), pending)

    @unittest.skipUnless(sys.platform == 'linux', 'Linux ordinary entry')
    def test_registration_is_not_ready_after_entry_edit_or_lost_runtime(self):
        root, _ = self.legacy_registration()
        with patch.object(runtime, 'validate_runtime'):
            runtime.register_desktop_launch(self.home, self.app, self.cli)
            target = self.user/'applications/codex.desktop'
            target.unlink()
            self.assertFalse(runtime.launch_registered(self.home))
            runtime.register_desktop_launch(self.home, self.app, self.cli)
            self.assertTrue(runtime.launch_registered(self.home))
            command = runtime.settings(self.home)['command']
            program = Path(command[-1])
            backup = program.parent.with_name('missing-bundle')
            program.parent.rename(backup)
            self.assertFalse(runtime.launch_registered(self.home))
            runtime.register_desktop_launch(self.home, self.app, self.cli)
            self.assertTrue(runtime.launch_registered(self.home))
            modified = target.read_bytes() + b'# external user setting\n'
            target.write_bytes(modified)
            self.assertFalse(runtime.launch_registered(self.home))
            with self.assertRaisesRegex(ValueError, '外部修改'):
                runtime.register_desktop_launch(self.home, self.app, self.cli)
            self.assertEqual(target.read_bytes(), modified)
            self.assertFalse(runtime.launch_registered(self.home))

    @unittest.skipUnless(sys.platform == 'linux', 'Linux ordinary entry')
    def test_registration_refuses_an_unconfirmed_runtime_and_an_external_wrapper(self):
        root, value = self.legacy_registration()
        runtime._write(root/'active.json', json.dumps({'ready':False}))
        with patch.object(runtime, 'prepare_command') as stage, patch.object(runtime, 'validate_runtime'):
            with self.assertRaises(ValueError):
                runtime.register_desktop_launch(self.home, self.app, self.cli)
            self.assertEqual(runtime.settings(self.home), value)
            self.assertTrue((root/'active.json').exists())
            (root/'active.json').unlink()
            runtime._write(root/'codex-cli', '# custom', 0o700)
            with self.assertRaisesRegex(ValueError, '已被修改'):
                runtime.register_desktop_launch(self.home, self.app, self.cli)
            self.assertEqual((root/'codex-cli').read_text(), '# custom')
            self.assertFalse(runtime.launch_registered(self.home))
            stage.assert_not_called()

    @unittest.skipUnless(sys.platform == 'linux', 'Linux source snapshot')
    def test_failed_registration_receipt_does_not_leave_a_broken_desktop_entry(self):
        root, value = self.legacy_registration()
        write = runtime._write

        def write_without_registration(path, *args):
            if path == root/'takeover.json':
                raise PermissionError('registration not writable')
            return write(path, *args)

        with patch.object(runtime, 'validate_runtime'), patch.object(runtime, '_write', side_effect=write_without_registration):
            with self.assertRaises(PermissionError):
                runtime.register_desktop_launch(self.home, self.app, self.cli)
        self.assertFalse((self.user/'applications/codex.desktop').exists())
        self.assertEqual(runtime.settings(self.home), value)
        self.assertEqual(self.entry.read_text(), self.original)

    @unittest.skipUnless(sys.platform == 'linux', 'Linux source snapshot')
    def test_registration_entry_conflict_rolls_back_private_settings_and_preserves_opt_out(self):
        root, value = self.legacy_registration()
        before = (root/'codex-cli').read_bytes()
        runtime._write(root/'takeover.json', json.dumps({'version':1, 'enabled':False, 'home':str(self.home)}))
        with patch.object(runtime, 'validate_runtime'), \
                patch.object(codex_launch, 'install', side_effect=ValueError('external change')):
            with self.assertRaisesRegex(ValueError, 'external change'):
                runtime.register_desktop_launch(self.home, self.app, self.cli)
        self.assertEqual(runtime.settings(self.home), value)
        self.assertEqual((root/'codex-cli').read_bytes(), before)
        self.assertTrue(runtime.takeover_disabled(self.home))
        self.assertFalse(runtime.launch_registered(self.home))
        self.assertFalse((self.user/'applications/codex.desktop').exists())

    @unittest.skipUnless(sys.platform == 'linux', 'Linux registration with a live hosted adapter')
    def test_registration_reuses_live_verified_writer_while_runtime_lock_is_held(self):
        root, value = self.legacy_registration()
        command = value['command']
        Path(command[1]).parent.mkdir()
        Path(command[1]).touch()
        adapter = {'image':str(Path(sys.executable).resolve())}
        record = {'ready':True, 'version':1, 'home':str(self.home), 'app':{'image':str(self.app)},
                  'adapter':adapter, 'cli':str(self.cli), 'runtime':{'pid':12}}
        runtime._write(root/'active.json', json.dumps(record))
        active = (root/'active.json').read_bytes()
        with runtime.exclusive_lock(self.home, 'runtime'), \
                patch.object(runtime, 'runtime_alive', return_value=True), \
                patch.object(runtime, 'verify_record') as verify, \
                patch.object(runtime, 'validate_runtime') as validate, \
                patch.object(runtime, '_configure') as configure:
            runtime.register_desktop_launch(self.home, self.app, self.cli)
        verify.assert_called_once_with(record)
        configure.assert_not_called()
        validate.assert_not_called()
        self.assertTrue(runtime.launch_registered(self.home))
        self.assertEqual((root/'active.json').read_bytes(), active)
        self.assertEqual(runtime.settings(self.home), value)

    def test_user_desktop_entry_preserves_original_arguments_and_never_changes_system_file(self):
        launcher = self.home/'private dir/codex-cli'
        codex_launch.install(self.app, self.home, launcher)
        target = self.user/'applications/codex.desktop'
        config = configparser.ConfigParser(interpolation=None);config.read(target)
        exec_line = config['Desktop Entry']['Exec']
        self.assertTrue(exec_line.startswith('/usr/bin/env '))
        self.assertIn('CODEX_CLI_PATH='+str(launcher), exec_line)
        self.assertTrue(exec_line.endswith('"'+str(self.app)+'" %U'))
        self.assertEqual(self.entry.read_text(), self.original)
        before = target.read_bytes();stamp = target.stat().st_mtime_ns
        codex_launch.install(self.app, self.home, launcher)
        self.assertEqual(target.read_bytes(), before)
        self.assertEqual(target.stat().st_mtime_ns, stamp)

    def test_prepared_entry_uses_exec_instead_of_bypassing_it_with_dbus(self):
        self.entry.write_text(self.original+'DBusActivatable=true\n')
        codex_launch.install(self.app, self.home, self.home/'launcher')
        config = configparser.ConfigParser(interpolation=None)
        config.read(self.user/'applications/codex.desktop')
        self.assertEqual(config['Desktop Entry']['DBusActivatable'], 'false')
        self.assertIn('DBusActivatable=true', self.entry.read_text())

    def test_path_menu_launcher_resolves_to_the_selected_real_gui(self):
        binary = self.root/'bin';binary.mkdir()
        (binary/'chatgpt').symlink_to(self.app)
        self.entry.write_text(self.original.replace('"'+str(self.app)+'"', 'chatgpt'))
        with patch.dict(os.environ, {'PATH':str(binary)}):
            codex_launch.install(self.app,self.home,self.home/'launcher')
        config=configparser.ConfigParser(interpolation=None)
        config.read(self.user/'applications/codex.desktop')
        self.assertTrue(config['Desktop Entry']['Exec'].endswith('chatgpt %U'))
        self.assertEqual(config['Desktop Entry']['X-CMB-Original-Exec'],'chatgpt %U')

    def test_missing_ambiguous_and_symlinked_entries_are_not_overwritten(self):
        self.entry.unlink()
        with self.assertRaisesRegex(ValueError, '唯一'):
            codex_launch.install(self.app, self.home, self.home/'launcher')
        self.entry.write_text(self.original)
        other = self.system/'other.desktop';other.write_text(self.original)
        with self.assertRaisesRegex(ValueError, '唯一'):
            codex_launch.install(self.app, self.home, self.home/'launcher')
        other.unlink()
        target = self.user/'applications/codex.desktop';target.parent.mkdir(parents=True)
        target.symlink_to(self.entry)
        with self.assertRaisesRegex(ValueError, '身份'):
            codex_launch.install(self.app, self.home, self.home/'launcher')
        self.assertEqual(self.entry.read_text(), self.original)

    def test_runtime_configuration_and_settings_are_available_without_a_macos_identity_reader(self):
        gateway = self.root / 'gateway'
        (gateway / '_internal').mkdir(parents=True)
        executable = gateway / 'codex-mobile-gateway'
        executable.write_bytes(b'fixture'); executable.chmod(0o700)
        with patch.object(runtime, 'sys', SimpleNamespace(platform='linux', executable=str(executable), frozen=True)):
            runtime.configure(self.home, self.app, self.cli)
            self.assertEqual(runtime.settings(self.home)['application'], str(self.app))
            environment = runtime.launch_environment(self.home, self.app)
            self.assertEqual(environment['CODEX_CLI_PATH'], str(runtime.directory(self.home)/'codex-cli'))
            with patch('bridge.platforms.linux.codex_runtime.identity', return_value={'pid': 1}) as identify:
                self.assertEqual(runtime.process_identity(1), {'pid': 1})
                identify.assert_called_once_with(1)
            runtime.enable_ordinary_launch(self.home, self.app)
        self.assertTrue((self.user/'applications/codex.desktop').is_file())
        script = (runtime.directory(self.home)/'codex-cli').read_text()
        retained = runtime.settings(self.home)['command'][0]
        self.assertIn('if [ ! -x ' + shlex.quote(retained) + ' ]', script)

    def test_release_restores_existing_user_file_byte_for_byte_and_keeps_its_mode(self):
        target = self.user/'applications/codex.desktop'
        target.parent.mkdir(parents=True)
        original = ('# local customizations\r\n'+self.original.replace(' %U', ' --custom %U')+
                    'DBusActivatable=true\nX-Owner=fixture\n').encode()
        target.write_bytes(original)
        target.chmod(0o750)
        launcher = self.home/'launcher'
        codex_launch.install(self.app, self.home, launcher)
        self.assertIn('DBusActivatable=false', target.read_text())
        codex_launch.install(self.app, self.home, launcher)
        self.assertTrue(codex_launch.release(self.app, self.home, launcher))
        self.assertEqual(target.read_bytes(), original)
        self.assertEqual(target.stat().st_mode & 0o777, 0o750)
        self.assertFalse(codex_launch.release(self.app, self.home, launcher))

    def test_linux_release_persists_opt_out_before_any_cleanup_and_never_touches_writer(self):
        root = runtime.private_directory(runtime.directory(self.home))
        settings = {'version':1, 'application':str(self.app), 'home':str(self.home), 'cli':str(self.cli)}
        runtime._write(root/'settings.json', json.dumps(settings))
        active = root/'active.json'
        active.write_bytes(b'live')
        target = self.user/'applications/codex.desktop'
        with patch.object(runtime.sys, 'platform', 'linux'):
            self.assertTrue(runtime.enable_ordinary_launch(self.home, self.app))
            self.assertTrue(target.exists())
            def check(paths):
                self.assertTrue(runtime.takeover_disabled(self.home))
                self.assertFalse(target.exists())
            result = runtime.release_takeover(self.home, clean_overrides=check)
            self.assertTrue(result['environmentRestored'])
            self.assertFalse(runtime.enable_ordinary_launch(self.home, self.app))
            self.assertFalse(runtime.release_takeover(self.home)['environmentRestored'])
        self.assertFalse(target.exists())
        self.assertEqual(active.read_bytes(), b'live')
        self.assertEqual(self.entry.read_text(), self.original)

    @unittest.skipUnless(sys.platform == 'linux', 'real Linux source inputs')
    def test_cli_override_drift_fails_preflight_and_legacy_toml_cleanup_is_exact(self):
        root = runtime.private_directory(runtime.directory(self.home))
        command = [sys.executable, str(self.home/'missing'/'desktop.py')]
        config = {'version':1, 'home':str(self.home), 'application':str(self.app),
                  'cli':str(self.cli), 'command':command}
        runtime._write(root/'settings.json', json.dumps(config))
        wrapper = root/'codex-cli'
        runtime._write(wrapper, runtime._legacy_launcher(self.home, config), 0o700)
        original = runtime.launch_inputs(self.home, self.app, self.cli)
        self.assertEqual(original, runtime.launch_inputs(self.home, self.app, self.cli))
        texts = ['[mcp_servers.'+name+'.env]\nCODEX_CLI_PATH='+json.dumps(str(wrapper))+'\nKEY="extra"\n'
                 for name in ('node_repl', 'cua_repl', 'custom')]
        cleaned = runtime.remove_owned_cli_overrides(''.join(texts),
            lambda path: runtime.owned_cli_override(self.home, path, set()))
        self.assertEqual(cleaned.count('CODEX_CLI_PATH'), 1)
        self.assertTrue(cleaned.endswith(texts[-1]))
        self.assertEqual(cleaned.count('KEY="extra"'), 3)
        wrapper.write_text('# external')
        with self.assertRaisesRegex(ValueError, '已被修改'):
            runtime.launch_inputs(self.home, self.app, self.cli)
        self.assertEqual(wrapper.read_text(), '# external')

    def test_external_edit_or_symlink_after_registration_is_never_replaced(self):
        launcher = self.home/'launcher'
        target = self.user/'applications/codex.desktop'
        codex_launch.install(self.app, self.home, launcher)
        target.write_text('# external edit\n')
        with self.assertRaisesRegex(ValueError, '外部修改'):
            codex_launch.release(self.app, self.home, launcher)
        self.assertEqual(target.read_text(), '# external edit\n')
        target.unlink()
        target.symlink_to(self.entry)
        with self.assertRaisesRegex(ValueError, '身份'):
            codex_launch.release(self.app, self.home, launcher)
        self.assertTrue(target.is_symlink())
        self.assertEqual(self.entry.read_text(), self.original)

    def test_legacy_release_requires_exact_home_app_and_command(self):
        launcher = self.home/'launcher'
        target = self.user/'applications/codex.desktop'
        codex_launch.install(self.app, self.home, launcher)
        (runtime.directory(self.home)/'desktop-entry.json').unlink()
        before = target.read_bytes()
        with self.assertRaisesRegex(ValueError, '保留'):
            codex_launch.release(self.app, self.home, self.home/'other')
        self.assertEqual(target.read_bytes(), before)
        self.assertTrue(codex_launch.release(self.app, self.home, launcher))
        self.assertEqual(target.read_text(), self.original+'\n')  # old serializer's trailing blank line

    def test_registration_receipt_precedes_entry_and_is_retryable_after_publish_failure(self):
        launcher = self.home/'launcher'
        target = self.user/'applications/codex.desktop'
        replace = os.replace
        def fail(source, destination):
            if destination == target:
                self.assertTrue((runtime.directory(self.home)/'desktop-entry.json').is_file())
                raise PermissionError()
            replace(source, destination)
        with patch.object(os, 'replace', side_effect=fail), self.assertRaises(PermissionError):
            codex_launch.install(self.app, self.home, launcher)
        self.assertFalse(target.exists())
        codex_launch.install(self.app, self.home, launcher)
        self.assertTrue(codex_launch.release(self.app, self.home, launcher))

    def test_runtime_write_failure_restores_only_files_still_owned(self):
        root = runtime.private_directory(runtime.directory(self.home))
        launcher = root/'codex-cli'
        runtime._write(launcher, 'prior', 0o700)
        write = runtime._write
        for external in (False, True):
            def fail(path, *args):
                if path == root/'settings.json':
                    if external:
                        launcher.write_text('external')
                    raise OSError('injected')
                write(path, *args)
            with self.subTest(external=external), patch.object(runtime, '_write', side_effect=fail), \
                    self.assertRaises(ValueError if external else OSError):
                runtime._publish_launch(root, {'home': str(self.home), 'application': str(self.app)},
                                        {'codex-cli': ('new', 0o700), 'settings.json': ('{}', 0o600)})
            self.assertEqual(launcher.read_text(), 'external' if external else 'prior')
            self.assertEqual(launcher.stat().st_mode & 0o777, 0o700)
            self.assertFalse((root/'settings.json').exists())

    def test_linux_utility_host_uses_same_verified_application_ancestry(self):
        app = {'pid': 1, 'parent': 99, 'image': str(self.app)}
        host = {'pid': 2, 'parent': 1, 'image': str(self.app)}
        with patch.object(runtime.sys, 'platform', 'linux'), patch.object(runtime, 'process_identity', side_effect=lambda pid: {1:app, 2:host}[pid]):
            self.assertEqual(runtime.desktop_owner(host, str(self.app)), (app, host))

    def test_user_entry_with_same_id_remains_authoritative(self):
        user = self.user/'applications/codex.desktop';user.parent.mkdir(parents=True)
        other = self.root/'Other';other.write_text('fixture')
        content = '[Desktop Entry]\nName=Custom Codex\nExec='+str(other)+'\n'
        user.write_text(content)
        with self.assertRaisesRegex(ValueError, '唯一'):
            codex_launch.install(self.app, self.home, self.home/'launcher')
        self.assertEqual(user.read_text(), content)

    def test_unsupported_packaging_does_not_claim_initialization_support(self):
        (self.app.parent/'resources/app.asar').unlink()
        with patch.object(runtime.sys, 'platform', 'linux'):
            with self.assertRaisesRegex(ValueError, '布局'):
                runtime.launcher_settings(self.app)

    def test_exec_paths_escape_percent_and_reserved_characters(self):
        self.assertEqual(codex_launch.quoted('/tmp/a%"`$\\'), '"/tmp/a%%\\"\\`\\$\\\\"')

    @unittest.skipUnless(sys.platform == 'linux', 'real Linux /proc required')
    def test_exited_unreaped_process_is_absent_instead_of_an_unknown_live_owner(self):
        from bridge.platforms.linux.codex_runtime import identity
        child=subprocess.Popen([sys.executable,'-c','pass'])
        self.addCleanup(child.wait)
        os.waitid(os.P_PID,child.pid,os.WEXITED|os.WNOWAIT)
        with self.assertRaises(ProcessLookupError):
            identity(child.pid)


if __name__ == '__main__':
    unittest.main()
