"""Store path changes through a real private Windows registration, with synthetic processes."""
import json
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from bridge.clients.codex import desktop_portable as portable, desktop_recovery as recovery
from bridge.clients.codex import desktop_runtime as runtime, desktop_runtime_windows as windows
from bridge.platforms.windows import codex_daemon_env, codex_launch, discovery


def role(pid, parent, image):
    return dict(pid=pid, parent=parent, session=1, image=os.path.normcase(str(image)),
                created=130000000000000000 + pid)


@unittest.skipUnless(os.name == 'nt', 'Windows private registration and Store paths')
class StoreRebindTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir=Path(__file__).resolve().parents[1]/'.tmp')
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        self.home = self.base/'Home'
        self.home.mkdir()
        self.old = self.file('Store/Package_V1/Codex.exe')
        self.new = self.file('STORE-new/Package_v2/CodeX.EXE')
        image = self.file(Path('installation')/portable.NATIVE)
        self.file(image.parent/'_internal'/'module')
        self.file('installation/Code-Assitant.exe')
        self.enterContext(patch.dict(os.environ, {'CODEX_HOME': str(self.home), 'CODEX_SQLITE_HOME': str(self.home),
                                                 'LOCALAPPDATA': str(self.base), codex_launch.KEY: ''}))
        self.enterContext(patch.object(sys, 'frozen', True, create=True))
        self.enterContext(patch.object(sys, 'executable', str(image)))
        self.environment = None

        def install(value):
            self.environment = {'value': str(value), 'kind': 1}

        self.enterContext(patch.object(codex_launch, 'capture_environment', side_effect=lambda: self.environment))
        self.install = self.enterContext(patch.object(codex_launch, 'set_environment', side_effect=install))
        self.aumid = self.enterContext(patch.object(codex_launch, 'application_user_model_id',
                                                  return_value='StoreFixture!App'))
        for name, value in [('launcher_settings', {'sandboxFamily': 'StoreFixture'}),
                            ('ordinary_launch_helper', self.file('dispatcher.exe')),
                            ('validate_runtime', None), ('_check_executable', None)]:
            self.enterContext(patch.object(runtime, name, return_value=value))
        self.rows = {}
        for module in (runtime, windows):
            self.enterContext(patch.object(module, 'process_identity', side_effect=self.identity))
        self.absent = self.enterContext(patch.object(codex_daemon_env, 'recorded_process_absent', return_value=True))
        self.enterContext(patch.object(windows, 'os', SimpleNamespace(
            environ=os.environ, path=os.path, getppid=lambda: 210, getpid=lambda: 211)))
        self.reconcile = self.enterContext(patch.object(recovery, 'reconcile', wraps=recovery.reconcile))
        self.run = self.enterContext(patch.object(windows, 'run', return_value=42))
        self.passthrough = self.enterContext(patch.object(windows.subprocess, 'call', return_value=24))

    def file(self, relative):
        path = self.base/relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(path.name.encode())
        return path.resolve()

    def identity(self, pid):
        if pid not in self.rows:
            raise ProcessLookupError
        return self.rows[pid]

    def register(self, *, cached=False):
        old_cli = self.file(discovery.runtime_cache_root()/'v1'/'Codex.EXE' if cached else
                            self.old.parent/'resources'/'codex.exe')
        runtime.register_desktop_launch(self.home, self.old, old_cli)
        self.assertTrue(runtime.launch_registered(self.home))
        self.root = runtime.directory(self.home)
        self.path = self.root/'settings.json'
        self.previous = runtime.settings(self.home)
        self.command = runtime._read(self.root/'ordinary-launch.json')
        self.state = runtime.takeover_state(self.home)
        self.before = self.snapshot()
        self.install.reset_mock()
        self.enterContext(patch.object(sys, 'executable', self.previous['launcher']))
        self.rows.update({209: role(209, 1, self.new), 210: role(210, 209, self.command['dispatcher']),
                          211: role(211, 210, self.previous['launcher'])})
        old_cli.unlink()
        self.old.unlink()

    def active(self):
        record = dict(version=1, home=str(self.home), cli=self.previous['cli'], ready=True,
                      generation='12345678-1234-4abc-a123-123456789abc',
                      app=role(100, 1, self.old), dispatcher=role(101, 100, self.command['dispatcher']),
                      adapter=role(102, 101, self.previous['launcher']), runtime=role(103, 102, self.previous['cli']))
        runtime._write(self.root/'active.json', json.dumps(record))
        return record

    def snapshot(self):
        return {name: (self.root/name).read_bytes() for name in ('settings.json', 'ordinary-launch.json', 'takeover.json')}

    def invoke(self):
        return windows.ordinary_run(self.path, ['app-server'])

    def check_rebound(self, cli):
        self.assertTrue(runtime.launch_registered(self.home))
        updated = dict(self.previous, application=self.rows[209]['image'], cli=str(cli))
        self.assertEqual(runtime.settings(self.home), updated)
        relative = str(cli.relative_to(self.new.parent)) if cli.is_relative_to(self.new.parent) else None
        command = dict(self.command, application=self.rows[209]['image'], cli=str(cli), cliRelative=relative)
        self.assertEqual(runtime._read(self.root/'ordinary-launch.json'), command)
        self.assertEqual(runtime.takeover_state(self.home), dict(
            self.state, registration=runtime._registration_digest(updated),
            dispatcherDigest=runtime._registration_digest(command)))
        self.assertEqual(codex_launch.registered_cli(command), str(cli))
        self.install.assert_not_called()
        self.passthrough.assert_not_called()
        self.run.assert_called_once_with(self.path, ['app-server'], dispatcher=self.rows[210])

    def test_removed_store_package_retires_only_under_old_identity_before_rebinding_all_three_records(self):
        self.register()
        cli = self.file(self.new.parent/'Resources'/'codex-cli'/'Bin'/'CodeX.exe')
        self.active()
        self.assertEqual(self.invoke(), 42)
        self.reconcile.assert_called_once_with(self.home, self.previous)
        self.assertFalse((self.root/'active.json').exists())
        self.check_rebound(cli)
        rebound = self.snapshot()
        with patch.object(runtime, '_write', side_effect=AssertionError('unchanged launch should be read-only')):
            self.assertEqual(self.invoke(), 42)
        self.assertEqual(self.snapshot(), rebound)

    def test_cache_only_package_uses_current_download_and_preserves_null_relative_path(self):
        self.register(cached=True)
        cli = self.file(discovery.runtime_cache_root()/'V2'/'CODEX.exe')
        self.assertEqual(self.invoke(), 42)
        self.check_rebound(cli)

    def test_same_package_cache_change_only_updates_the_selected_cli(self):
        self.register(cached=True)
        self.new = self.file(self.old)
        self.rows[209] = role(209, 1, self.new)
        cli = self.file(discovery.runtime_cache_root()/'Next'/'Codex.exe')
        self.assertEqual(self.invoke(), 42)
        self.check_rebound(cli)

    def test_package_with_bundled_runtime_supersedes_prior_download(self):
        self.register(cached=True)
        self.file(discovery.runtime_cache_root()/'V2'/'codex.exe')
        cli = self.file(self.new.parent/'resources'/'codex.exe')
        self.assertEqual(self.invoke(), 42)
        self.check_rebound(cli)

    def test_live_old_writer_is_preserved_even_when_its_program_files_disappeared(self):
        self.register()
        self.file(self.new.parent/'resources'/'codex.exe')
        record = self.active()
        self.rows[103] = record['runtime']
        self.absent.return_value = False
        with self.assertRaises(ValueError):
            self.invoke()
        self.assertEqual(runtime._read(self.root/'active.json'), record)
        self.assertEqual(self.snapshot(), self.before)
        self.run.assert_not_called()
        self.passthrough.assert_not_called()

    def test_changed_aumid_cannot_rebind_the_selected_desktop(self):
        self.register()
        cli = self.file(self.new.parent/'resources'/'codex.exe')
        self.aumid.return_value = 'DifferentPackage!App'
        self.assertEqual(self.invoke(), 24)
        self.assertEqual(self.passthrough.call_args.args[0], [str(cli), 'app-server'])
        self.assertEqual(self.snapshot(), self.before)
        self.run.assert_not_called()
        self.reconcile.assert_not_called()

    def test_an_unregistered_download_cannot_replace_a_missing_bundled_runtime(self):
        self.register()
        self.file(discovery.runtime_cache_root()/'v2'/'codex.exe')
        with self.assertRaises(ValueError):
            self.invoke()
        self.assertEqual(self.snapshot(), self.before)
        self.run.assert_not_called()
        self.passthrough.assert_not_called()

    def test_ordinary_launch_lock_contention_keeps_original_receipts(self):
        self.register()
        self.file(self.new.parent/'resources'/'codex.exe')
        with runtime.exclusive_lock(self.home, 'ordinary-launch'):
            with self.assertRaises(runtime.DesktopRuntimeBusy):
                self.invoke()
        self.assertEqual(self.snapshot(), self.before)
        self.run.assert_not_called()

    def test_late_package_identity_change_rolls_back_all_published_records(self):
        self.register()
        self.file(self.new.parent/'resources'/'codex.exe')
        write = runtime._write

        def changed(path, *args):
            write(path, *args)
            if path.name == 'takeover.json':
                self.aumid.return_value = 'AnotherPackage!App'

        with patch.object(runtime, '_write', side_effect=changed):
            with self.assertRaises(ValueError):
                self.invoke()
        self.assertEqual(self.snapshot(), self.before)
        self.run.assert_not_called()
        self.install.assert_not_called()

    def test_external_dispatcher_record_change_is_preserved_while_settings_roll_back(self):
        self.register()
        self.file(self.new.parent/'resources'/'codex.exe')
        write = runtime._write
        external = dict(self.command, applicationUserModelId='ExternalEdit!App')

        def change(path, *args):
            write(path, *args)
            if path == self.path:
                write(self.root/'ordinary-launch.json', json.dumps(external))

        with patch.object(runtime, '_write', side_effect=change):
            with self.assertRaises(ValueError):
                self.invoke()
        self.assertEqual(runtime._read(self.root/'ordinary-launch.json'), external)
        self.assertEqual(self.path.read_bytes(), self.before['settings.json'])
        self.assertEqual((self.root/'takeover.json').read_bytes(), self.before['takeover.json'])
        self.run.assert_not_called()

    def test_unrelated_settings_edit_is_not_treated_as_a_legacy_store_move(self):
        self.register()
        self.file(self.new.parent/'resources'/'codex.exe')
        edited = dict(self.previous, sandboxFamily='ExternalEdit')
        runtime._write(self.path, json.dumps(edited))
        before = self.snapshot()
        with self.assertRaises(ValueError):
            self.invoke()
        self.assertEqual(self.snapshot(), before)
        self.run.assert_not_called()

    def test_old_settings_only_move_repairs_digests_against_both_generations(self):
        self.register()
        cli = self.file(self.new.parent/'Resources'/'Codex.exe')
        moved = dict(self.previous, application=self.rows[209]['image'], cli=str(cli))
        runtime._write(self.path, json.dumps(moved))
        self.assertFalse(runtime.launch_registered(self.home))
        self.assertEqual(self.invoke(), 42)
        self.check_rebound(cli)
        third = self.file('Store/V3/Codex.exe')
        latest = self.file(third.parent/'resources'/'codex.exe')
        self.rows[209] = role(209, 1, third)
        self.assertEqual(self.invoke(), 42)
        self.assertTrue(runtime.launch_registered(self.home))
        self.assertEqual(runtime.settings(self.home)['cli'], str(latest))

    def test_old_settings_only_cache_move_must_reprove_aumid_even_at_the_same_app_path(self):
        self.register(cached=True)
        self.new = self.file(self.old)
        self.rows[209] = role(209, 1, self.new)
        cli = self.file(discovery.runtime_cache_root()/'Updated'/'codex.exe')
        runtime._write(self.path, json.dumps(dict(self.previous, cli=str(cli))))
        before = self.snapshot()
        self.aumid.return_value = 'DifferentPackage!App'
        with self.assertRaises(ValueError):
            self.invoke()
        self.assertEqual(self.snapshot(), before)
        self.run.assert_not_called()
        self.aumid.return_value = 'StoreFixture!App'
        self.assertEqual(self.invoke(), 42)
        self.check_rebound(cli)

    def test_old_settings_only_move_cannot_bless_an_extra_change_or_unproven_cli(self):
        self.register()
        cli = self.file(self.new.parent/'resources'/'codex.exe')
        moved = dict(self.previous, application=self.rows[209]['image'], cli=str(cli))
        for change in ({'sandboxFamily': 'Edited'}, {'cli': str(self.file('Other/cli.exe'))},
                       {'application': str(self.file('Unverified/Codex.exe'))}):
            with self.subTest(field=next(iter(change))):
                runtime._write(self.path, json.dumps({**moved, **change}))
                before = self.snapshot()
                with self.assertRaises(ValueError):
                    self.invoke()
                self.assertEqual(self.snapshot(), before)
                self.run.assert_not_called()
                self.reconcile.assert_not_called()

    def test_old_settings_only_move_waits_for_live_writer_from_that_generation(self):
        self.register()
        cli = self.file(self.new.parent/'resources'/'codex.exe')
        moved = dict(self.previous, application=self.rows[209]['image'], cli=str(cli))
        runtime._write(self.path, json.dumps(moved))
        active = dict(self.active(), app=role(100, 1, self.new), cli=str(cli), runtime=role(103, 102, cli))
        runtime._write(self.root/'active.json', json.dumps(active))
        self.rows[103] = active['runtime']
        self.absent.return_value = False
        before = self.snapshot()
        with patch('bridge.clients.codex.desktop_runtime_selection.active_cli', return_value=cli):
            with self.assertRaises(ValueError):
                self.invoke()
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(runtime._read(self.root/'active.json'), active)
        self.run.assert_not_called()

    def test_lost_receipt_during_launch_cannot_downgrade_to_a_settings_only_write(self):
        self.register()
        self.file(self.new.parent/'resources'/'codex.exe')
        active = self.active()
        publish = windows._publish_store_change

        def drop_receipt(*args, **kwargs):
            (self.root/'takeover.json').unlink()
            return publish(*args, **kwargs)

        with patch.object(windows, '_publish_store_change', side_effect=drop_receipt):
            with self.assertRaises(ValueError):
                self.invoke()
        self.assertFalse((self.root/'takeover.json').exists())
        self.assertEqual(self.path.read_bytes(), self.before['settings.json'])
        self.assertEqual((self.root/'ordinary-launch.json').read_bytes(), self.before['ordinary-launch.json'])
        self.assertEqual(runtime._read(self.root/'active.json'), active)
        self.reconcile.assert_not_called()
        self.run.assert_not_called()

    def test_same_content_replacement_while_waiting_for_the_launch_lock_is_an_external_edit(self):
        self.register()
        self.file(self.new.parent/'resources'/'codex.exe')
        lock = runtime.initialization_lock

        def replace(home):
            runtime._write(self.root/'takeover.json', self.before['takeover.json'].decode())
            return lock(home)

        with patch.object(runtime, 'initialization_lock', side_effect=replace):
            with self.assertRaises(ValueError):
                self.invoke()
        self.assertEqual(self.snapshot(), self.before)
        self.run.assert_not_called()
