"""Ordinary Windows launch contracts; native Explorer acceptance is separate."""
import hashlib
import json
import os
from pathlib import Path
import tempfile
import threading
from contextlib import nullcontext
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from bridge.clients.codex import desktop_runtime as runtime
from bridge.clients.codex import desktop_runtime_windows as windows
from bridge.platforms.windows import codex_launch

ROOT = Path(__file__).resolve().parents[1]


class WindowsOrdinaryLaunchTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(dir=ROOT/'.tmp')
        self.addCleanup(temporary.cleanup)
        self.home = Path(temporary.name).resolve()
        self.root = self.home/'bridge-desktop-runtime/records'
        self.root.mkdir(parents=True)
        self.application = self.home/'App/ChatGPT.exe'
        self.application.parent.mkdir()
        self.application.write_bytes(b'app')
        self.cli = self.application.parent/'resources/codex.exe'
        self.cli.parent.mkdir();self.cli.write_bytes(b'native')
        raw = b'immutable helper'
        self.helper = self.root/'gui'/hashlib.sha256(raw).hexdigest()/'codex-launcher.exe'
        self.helper.parent.mkdir(parents=True);self.helper.write_bytes(raw)
        self.config = {'version':1, 'home':str(self.home), 'application':os.path.normcase(str(self.application)),
                       'cli':str(self.cli), 'launcher':str(Path(windows.sys.executable).resolve()),
                       'sandboxFamily':'OpenAI.Codex_fixture'}
        self.record = {**self.config, 'dispatcher':str(self.helper), 'cliRelative':'resources/codex.exe',
                       'applicationUserModelId':'OpenAI.Codex_fixture!App'}
        self.dispatcher = {'pid':4, 'parent':2, 'image':str(self.helper), 'created':4}
        self.parent = {'pid':2, 'parent':1, 'image':os.path.normcase(str(self.application)), 'created':2}

    def test_install_keeps_third_party_override_and_never_writes_configuration(self):
        with patch.object(codex_launch.local_service, 'directory', side_effect=lambda path,**kw:Path(path)), \
             patch.object(codex_launch, 'get_environment', return_value='/other/tool.exe'), \
             patch.object(codex_launch.local_service, 'write_record') as write, \
             patch.object(codex_launch, 'set_environment') as environment:
            with self.assertRaisesRegex(ValueError, '保留原配置'):
                codex_launch.install(self.root, self.config, self.helper, ['gateway.exe'])
            write.assert_not_called();environment.assert_not_called()

    def store_update(self):
        """Old ordinary_run refreshed settings after the Store removed the previous app."""
        config = dict(self.config, command=[self.config['launcher']], gatewayExecutable='old-gateway',
                      portableLauncher='old-installation')
        old = dict(config, application=os.path.normcase(str(self.home/'Old/ChatGPT.exe')),
                   cli=str(self.home/'Old/resources/codex.exe'))
        record = {**self.record, **old, 'command': old['command'] + [
            'codex-desktop-launch', '--configuration', str(self.root/'settings.json'), '--']}
        state = dict(enabled=True, registration=runtime._registration_digest(old),
                     dispatcherDigest=runtime._registration_digest(record), installedEnvironment=str(self.helper))
        def fake(target, name, **kwargs):
            mock = patch.object(target, name, **kwargs)
            self.addCleanup(mock.stop)
            return mock.start()
        self.enterContext(patch.object(runtime.sys, 'platform', 'win32'))
        self.enterContext(patch.object(runtime.sys, 'frozen', True, create=True))
        fake(runtime, 'takeover_state', return_value=state)
        fake(runtime, 'settings', return_value=config)
        fake(runtime, '_read', return_value=record)
        fake(windows, '_read', return_value=record)
        fake(runtime, 'owned_cli_override', return_value=True)
        fake(runtime, '_peer_adapter', return_value=Path(config['launcher']))
        fake(runtime, '_accepts_gateway', return_value=False)
        fake(codex_launch, 'capture_environment', return_value={'value': str(self.helper), 'kind': 1})
        fake(codex_launch, 'application_user_model_id', return_value=self.record['applicationUserModelId'])
        return config, record, state

    def test_store_update_keeps_approved_paths_read_only_and_allows_explicit_repair(self):
        config, _, state = self.store_update()
        self.assertNotEqual(runtime._registration_digest(config), state['registration'])
        with patch.object(runtime, '_write') as write:
            self.assertTrue(runtime.launch_registered(self.home))
            self.assertEqual(runtime.registration_issue(self.home), 'repairRequired')
            active = self.root/'active.json'
            active.touch()
            with patch.object(runtime, 'require_inactive', side_effect=ValueError('busy')):
                self.assertEqual(runtime.registration_issue(self.home), 'exitRequired')
            active.unlink()
            write.assert_not_called()
        with patch.object(runtime, 'exclusive_lock', return_value=nullcontext()), \
                patch.object(runtime, 'launcher_settings', return_value={}), \
                patch.object(runtime, 'launch_inputs', return_value='stable'), \
                patch.object(runtime, 'validate_runtime'), patch.object(runtime, 'prepare_command'), \
                patch('bridge.clients.desktop_app.DesktopApp.processes', return_value=[]), \
                patch.object(runtime, '_configure') as configure:
            runtime.register_desktop_launch(self.home, self.application, self.cli)
            configure.assert_called_once()
            config['gatewayExecutable'] = 'edited'
            with self.assertRaisesRegex(ValueError, '外部修改'):
                runtime.register_desktop_launch(self.home, self.application, self.cli)
            configure.assert_called_once()

    def test_store_update_before_first_launch_requires_a_unique_registered_app(self):
        config, record, _ = self.store_update()
        config.update(application=record['application'], cli=record['cli'])
        with patch('bridge.platforms.windows.discovery_ext.installed_codex_application',
                   return_value=self.application) as installed, patch.object(runtime, '_write') as write:
            self.assertTrue(runtime.launch_registered(self.home))
            installed.assert_called_once_with(record['applicationUserModelId'])
            installed.return_value = None
            self.assertFalse(runtime.launch_registered(self.home))
            write.assert_not_called()

    def test_store_refresh_advances_both_digests_without_replacing_gateway_or_environment(self):
        updated, record, state = self.store_update()
        old = dict(updated, application=record['application'], cli=record['cli'])
        windows._read.side_effect = lambda path: old if path.name == 'settings.json' else record
        with patch.object(windows, 'exclusive_lock', return_value=nullcontext()), \
                patch.object(runtime, '_publish_launch') as publish, patch.object(codex_launch, 'set_environment') as env:
            self.assertTrue(windows._save_store_update(self.home, old, record, updated))
            files = publish.call_args.args[2]
            newer = dict(record, application=updated['application'], cli=updated['cli'])
            self.assertEqual(json.loads(files['settings.json'][0]), updated)
            self.assertEqual(json.loads(files['ordinary-launch.json'][0]), newer)
            self.assertEqual(json.loads(files['takeover.json'][0]), dict(
                state, registration=runtime._registration_digest(updated), dispatcherDigest=runtime._registration_digest(newer)))
            with patch.object(codex_launch, 'capture_environment', return_value=None), self.assertRaises(ValueError):
                windows._save_store_update(self.home, old, record, updated)
            publish.assert_called_once()
            env.assert_not_called()

    def test_store_update_rejects_changes_to_either_generation_or_package(self):
        config, record, state = self.store_update()
        self.assertTrue(runtime.launch_registered(self.home))
        for target, key, changed in (
                (config, 'portableLauncher', 'other-installation'), (config, 'sandboxFamily', 'Other'),
                (config, 'cli', str(self.helper)), (config, 'command', ['other.exe']),
                (record, 'cliRelative', 'other.exe'), (record, 'dispatcher', 'other.exe'),
                (state, 'installedEnvironment', 'other.exe'), (state, 'enabled', False),
                (state, 'registration', 'invalid'), (state, 'dispatcherDigest', 'invalid')):
            with self.subTest(key=key), patch.dict(target, {key: changed}):
                self.assertFalse(runtime.launch_registered(self.home))
        for identity in ('', 'Other!App', 'OpenAI.Codex_fixture!AnotherApp'):
            with patch.object(codex_launch, 'application_user_model_id', return_value=identity):
                self.assertFalse(runtime.launch_registered(self.home))
        with patch.object(codex_launch, 'capture_environment', return_value=None):
            self.assertFalse(runtime.launch_registered(self.home))
        with patch.object(runtime, '_peer_adapter', side_effect=ValueError('changed retained adapter')):
            self.assertFalse(runtime.launch_registered(self.home))

    def test_registration_requires_current_user_dispatcher_and_matching_record(self):
        from sys import executable
        config = {**self.config, 'command': [executable]}
        state = {'enabled': True, 'registration': runtime._registration_digest(config),
                 'installedEnvironment': str(self.helper), 'dispatcherDigest': runtime._registration_digest(self.record)}
        with patch.object(runtime.sys, 'platform', 'win32'), \
                patch.object(runtime, 'takeover_state', return_value=state), \
                patch.object(runtime, 'settings', return_value=config), \
                patch.object(runtime, '_read', return_value=self.record) as read, \
                patch.object(runtime, 'owned_cli_override', return_value=True), \
                patch.object(runtime, '_peer_adapter'), \
                patch.object(codex_launch, 'capture_environment',
                             return_value={'value': str(self.helper), 'kind': 1}) as env:
            self.assertTrue(runtime.launch_registered(self.home))
            env.return_value = {'value': 'another-tool.exe', 'kind': 1}
            self.assertFalse(runtime.launch_registered(self.home))
            env.return_value = {'value': str(self.helper), 'kind': 1}
            read.return_value = {**self.record, 'command': ['other.exe']}
            self.assertFalse(runtime.launch_registered(self.home))

    def test_explicit_app_launch_exports_dispatcher_without_private_gateway_environment(self):
        with patch.object(runtime.sys,'platform','win32'), \
             patch.object(runtime,'takeover_disabled',return_value=False), \
             patch.object(runtime,'settings',return_value=self.config), \
             patch.object(runtime,'exclusive_lock',return_value=nullcontext()), \
             patch.object(codex_launch,'install',return_value=str(self.helper)) as install:
            value=runtime.launch_environment(self.home,self.application)
        self.assertEqual(value['CODEX_CLI_PATH'],str(self.helper))
        self.assertNotIn('CMB_CODEX_DESKTOP_CONFIGURATION',value)
        self.assertFalse(install.call_args.kwargs['register_environment'])

    def test_legacy_persisted_gateway_path_without_private_environment_is_native_only(self):
        with patch.dict(os.environ,{'USERPROFILE':str(self.home),'CODEX_HOME':str(self.home),
                'CODEX_CLI_PATH':windows.sys.executable},clear=True), \
             patch.object(windows,'_read',return_value=self.config), \
             patch.object(windows.subprocess,'CREATE_NO_WINDOW',0,create=True), \
             patch.object(windows.subprocess,'call',return_value=0) as call, \
             patch.object(windows,'run') as share:
            self.assertEqual(windows.inherited_cli(['app-server']),0)
        self.assertEqual(call.call_args.args[0],[str(self.cli),'app-server'])
        self.assertEqual(call.call_args.kwargs['env']['CODEX_CLI_PATH'],str(self.cli))
        share.assert_not_called()

    def test_legacy_owned_gateway_forwards_auxiliary_cli_arguments_verbatim(self):
        arguments = ['--profile', 'my profile', '--version']
        with patch.dict(os.environ, {'USERPROFILE':str(self.home),'CODEX_HOME':str(self.home),
                'CODEX_CLI_PATH':windows.sys.executable}, clear=True), \
             patch.object(windows, '_read', return_value=self.config), \
             patch.object(windows.subprocess, 'CREATE_NO_WINDOW', 0, create=True), \
             patch.object(windows.subprocess, 'call', return_value=23) as call:
            self.assertEqual(windows.inherited_cli(arguments), 23)
        self.assertEqual(call.call_args.args[0], [str(self.cli), *arguments])

    def test_unknown_cli_override_does_not_turn_gateway_into_a_cli(self):
        with patch.dict(os.environ, {'CODEX_CLI_PATH':'C:/another/custom-codex.exe'}, clear=True), \
             patch.object(windows, '_read') as read, patch.object(windows.subprocess, 'call') as call:
            self.assertIsNone(windows.inherited_cli(['--version']))
        read.assert_not_called();call.assert_not_called()

    def test_selected_installation_follows_registered_identity_without_a_version_path(self):
        with patch.object(codex_launch, 'application_user_model_id', return_value=self.record['applicationUserModelId']):
            self.assertTrue(codex_launch.selected_application(self.home/'Future/ChatGPT.exe', self.record))
        with patch.object(codex_launch, 'application_user_model_id', return_value='Other!App'):
            self.assertFalse(codex_launch.selected_application(self.home/'Other/ChatGPT.exe', self.record))
        with patch.object(codex_launch, 'application_user_model_id', return_value=''):
            self.assertTrue(codex_launch.selected_application(self.application, self.record))

    def invoke(self, *, environment=None, config=None, record=None):
        selected = config or self.config
        configuration = self.root/'settings.json'
        def read(path):
            return record or self.record if Path(path).name == 'ordinary-launch.json' else selected
        patches = [patch.object(windows, 'directory', return_value=self.root),
                   patch.object(windows, '_read', side_effect=read),
                   patch.object(windows, 'process_identity', side_effect=lambda pid:
                       self.dispatcher if pid in (os.getppid(),4) else self.parent),
                   patch.dict(os.environ, {'USERPROFILE':str(self.home),'CODEX_HOME':str(self.home),
                       **(environment or {})}, clear=True)]
        for item in patches:item.start();self.addCleanup(item.stop)
        return str(configuration)

    def test_other_profile_passes_through_without_consuming_stdin_or_starting_a_bridge(self):
        path = self.invoke(environment={'CODEX_HOME':str(self.home/'other')})
        with patch.object(windows.subprocess, 'CREATE_NO_WINDOW', 0, create=True), \
             patch.object(windows.subprocess, 'call', return_value=17) as call, \
             patch.object(windows, 'run') as share:
            self.assertEqual(windows.ordinary_run(path, ['app-server','--new-feature']),17)
            self.assertEqual(call.call_args.args[0],[str(self.cli),'app-server','--new-feature'])
            share.assert_not_called()

    def test_selected_app_uses_the_verified_dispatcher_chain(self):
        path = self.invoke()
        with patch.object(runtime, 'desktop_owner', return_value=(self.parent,None)), \
             patch.object(windows, 'run', return_value=0) as share:
            self.assertEqual(windows.ordinary_run(path,['app-server']),0)
            share.assert_called_once_with(path,['app-server'],dispatcher=self.dispatcher)

    def test_stale_adapter_cannot_replace_a_newly_registered_launcher(self):
        path = self.invoke(config={**self.config, 'launcher': str(self.home/'new.exe')})
        with patch.object(runtime, 'desktop_owner', return_value=(self.parent, None)), \
                patch.object(windows, '_write') as write, patch.object(windows, 'run') as start:
            with self.assertRaisesRegex(ValueError, '入口已更新'):
                windows.ordinary_run(path, ['app-server'])
            write.assert_not_called()
            start.assert_not_called()

    @unittest.skipUnless(os.name == 'nt', 'Windows runtime file lock')
    def test_windows_startup_waits_for_publication_then_rechecks_before_admission(self):
        home = self.home/'private'
        home.mkdir()
        root = runtime.private_directory(runtime.directory(home))
        config = {**self.config, 'home': str(home)}
        path = root/'settings.json'
        runtime._write(path, json.dumps(config))
        tried, entered = threading.Event(), threading.Event()
        errors = []
        def attempt():
            try:
                with windows._startup_lock(path, config, self.parent, None, None):
                    entered.set()
            except Exception as exc:
                errors.append(exc)
        def lock(*args, **kwargs):
            tried.set()
            return runtime.exclusive_lock(*args, **kwargs)
        with patch.object(windows, 'exclusive_lock', side_effect=lock), \
                patch.object(windows, 'process_identity', return_value=self.parent), \
                patch.object(runtime, 'desktop_owner', return_value=(self.parent,None)):
            with runtime.exclusive_lock(home, 'runtime'):
                worker = threading.Thread(target=attempt)
                worker.start()
                self.assertTrue(tried.wait(2))
                self.assertFalse(entered.wait(.15))
            worker.join(4)
            self.assertFalse(worker.is_alive())
            self.assertEqual(errors, [])
            self.assertTrue(entered.is_set())

    def test_startup_rejects_config_revocation_and_process_changes_after_wait(self):
        path = Path(self.invoke())
        with patch.object(windows, 'exclusive_lock', return_value=nullcontext()) as lock, \
                patch.object(runtime, 'desktop_owner', return_value=(self.parent, None)) as owner, \
                patch.object(runtime, 'takeover_disabled', return_value=False) as disabled, \
                patch.object(windows.os, 'getppid', return_value=4), \
                patch.object(windows, '_read', return_value=dict(self.config, cli='changed')) as read:
            def rejected():
                with self.assertRaises(ValueError), windows._startup_lock(
                        path, self.config, self.parent, None, self.dispatcher):
                    self.fail('stale launch admitted')
            rejected()
            lock.assert_called_with(self.home, 'runtime', timeout=windows.STARTUP_LOCK_TIMEOUT)
            read.return_value = self.config
            disabled.return_value = True
            rejected()
            disabled.return_value = False
            with patch.object(windows, 'process_identity', return_value=dict(self.dispatcher, created=5)):
                rejected()
            owner.return_value = (dict(self.parent, created=3), None)
            rejected()

    def test_computer_use_caller_passes_through_registered_cli_without_a_writer(self):
        self.parent = {**self.parent, 'image':str(self.home/'sky/codex-computer-use.exe')}
        path = self.invoke(environment={'CODEX_CLI_PATH':str(self.helper)})
        with patch.object(codex_launch, 'application_user_model_id', return_value=''), \
             patch.object(windows.subprocess, 'CREATE_NO_WINDOW', 0, create=True), \
             patch.object(windows.subprocess, 'call', return_value=0) as call, \
             patch.object(windows, 'run') as share, patch.object(windows, '_write') as write:
            self.assertEqual(windows.ordinary_run(path,['app-server']),0)
            self.assertEqual(call.call_args.args[0], [str(self.cli),'app-server'])
            self.assertEqual(call.call_args.kwargs['env']['CODEX_CLI_PATH'],str(self.cli))
            self.assertNotIn('CMB_CODEX_DESKTOP_CONFIGURATION',call.call_args.kwargs['env'])
            share.assert_not_called(); write.assert_not_called()

    def test_computer_use_caller_uses_downloaded_native_cache_when_no_bundle_exists(self):
        self.parent = {**self.parent, 'image':str(self.home/'sky/codex-computer-use.exe')}
        local=self.home/'Local'
        old=local/'OpenAI/Codex/bin/previous/codex.exe';old.parent.mkdir(parents=True);old.write_bytes(b'old')
        new=local/'OpenAI/Codex/bin/update/codex.exe';new.parent.mkdir(parents=True);new.write_bytes(b'new')
        os.utime(old,(100,100));os.utime(new,(200,200))
        self.cli.unlink()
        path=self.invoke(config={**self.config,'cli':str(old)},
            record={**self.record,'cli':str(old),'cliRelative':None},environment={'LOCALAPPDATA':str(local)})
        with patch.object(codex_launch,'application_user_model_id',return_value=''), \
             patch.object(windows.subprocess,'CREATE_NO_WINDOW',0,create=True), \
             patch.object(windows.subprocess,'call',return_value=0) as call, \
             patch.object(windows,'run') as share:
            self.assertEqual(windows.ordinary_run(path,['app-server']),0)
            self.assertEqual(call.call_args.args[0],[str(new),'app-server'])
            share.assert_not_called()

    def test_changed_dispatcher_binary_cannot_create_native_writer(self):
        self.helper.write_bytes(b'replaced')
        path = self.invoke()
        with patch.object(windows, 'run') as share:
            with self.assertRaisesRegex(ValueError,'身份已变化'):
                windows.ordinary_run(path,['app-server'])
            share.assert_not_called()

    def test_installed_runtime_precedes_unverified_download_cache_without_a_hash_pin(self):
        local=self.home/'Local'
        old=local/'OpenAI/Codex/bin/previous/codex.exe';old.parent.mkdir(parents=True);old.write_bytes(b'old')
        new=local/'OpenAI/Codex/bin/additive-update/codex.exe';new.parent.mkdir(parents=True);new.write_bytes(b'new')
        os.utime(old,(100,100));os.utime(new,(200,200))
        config={**self.config,'cli':str(old)}
        record={**self.record,'cli':str(old),'cliRelative':None}
        path=self.invoke(config=config,record=record,environment={'LOCALAPPDATA':str(local)})
        from contextlib import nullcontext
        with patch.object(runtime,'desktop_owner',return_value=(self.parent,None)), \
             patch.object(runtime,'initialization_lock',return_value=nullcontext()), \
             patch.object(windows,'_write') as write,patch.object(windows,'run',return_value=0):
            windows.ordinary_run(path,['app-server'])
            self.assertEqual(json.loads(write.call_args.args[1])['cli'],str(self.cli))
        from bridge.platforms.windows.discovery import cached_runtime_candidates
        self.assertEqual(cached_runtime_candidates(self.cli,env={'LOCALAPPDATA':str(local)}),[])

    def test_active_app_keeps_its_verified_download_runtime(self):
        old = self.home/'Local/OpenAI/Codex/bin/active/codex.exe'
        old.parent.mkdir(parents=True); old.touch()
        config = {**self.config, 'cli': str(old)}
        path = self.invoke(config=config, record={**self.record, 'cli': str(old), 'cliRelative': None})
        with patch('bridge.clients.codex.desktop_runtime_selection.active_cli', return_value=old) as active, \
             patch.object(runtime, 'desktop_owner', return_value=(self.parent,None)), \
             patch.object(windows, '_write') as write, patch.object(windows, 'run', return_value=0):
            self.assertEqual(windows.ordinary_run(path, ['app-server']), 0)
        active.assert_called_once_with(self.home, application=self.parent['image'])
        write.assert_not_called()

    def test_computer_use_auxiliary_caller_keeps_the_live_app_runtime(self):
        old = self.home/'Local/OpenAI/Codex/bin/active/codex.exe'
        old.parent.mkdir(parents=True); old.touch()
        self.parent = {**self.parent, 'image': str(self.home/'sky/codex-computer-use.exe')}
        path = self.invoke(config={**self.config, 'cli': str(old)},
                           record={**self.record, 'cli': str(old), 'cliRelative': None})
        with patch('bridge.clients.codex.desktop_runtime_selection.active_cli', return_value=old), \
             patch.object(codex_launch, 'application_user_model_id', return_value=''), \
             patch.object(windows.subprocess, 'CREATE_NO_WINDOW', 0, create=True), \
             patch.object(windows.subprocess, 'call', return_value=0) as call, \
             patch.object(windows, 'run') as share, patch.object(windows, '_write') as write:
            self.assertEqual(windows.ordinary_run(path, ['app-server']), 0)
        self.assertEqual(call.call_args.args[0], [str(old), 'app-server'])
        share.assert_not_called(); write.assert_not_called()

    def test_registered_explicit_external_cli_is_not_replaced_by_app_bundle(self):
        outside = self.home/'explicit-cli.exe'; outside.touch()
        record = {**self.record, 'cli': str(outside), 'cliRelative': None}
        self.assertEqual(codex_launch.registered_cli(record), str(outside))

    def test_new_package_path_rebinds_same_identity_but_not_an_existing_writer(self):
        old = {**self.config,'application':str(self.home/'Old/ChatGPT.exe'),
               'cli':str(self.home/'Old/resources/codex.exe')}
        path = self.invoke(config=old)
        from contextlib import nullcontext
        with patch.object(codex_launch,'selected_application',return_value=True), \
             patch.object(runtime,'desktop_owner',return_value=(self.parent,None)), \
             patch.object(runtime,'initialization_lock',return_value=nullcontext()), \
             patch.object(windows,'_write') as write,patch.object(windows,'run',return_value=0):
            self.assertEqual(windows.ordinary_run(path,['app-server']),0)
            value=json.loads(write.call_args.args[1])
            self.assertEqual(value['application'],os.path.normcase(str(self.application)))
            self.assertEqual(value['cli'],str(self.cli))
            self.assertEqual(value['home'],self.config['home'])
            self.assertEqual(value['sandboxFamily'],self.config['sandboxFamily'])
            (self.root/'active.json').write_text('{}')
            with patch.object(windows,'require_inactive',side_effect=ValueError('writer alive')):
                write.reset_mock()
                with self.assertRaisesRegex(ValueError,'writer alive'):
                    windows.ordinary_run(path,['app-server'])
                write.assert_not_called()

    def test_record_verifies_all_dispatcher_generations_and_parent_edges(self):
        app={'pid':1,'parent':99,'image':'app'}
        dispatcher={'pid':2,'parent':1,'image':'launcher'}
        adapter={'pid':3,'parent':2,'image':'gateway'}
        native={'pid':4,'parent':3,'image':'native'}
        rows={r['pid']:r for r in (app,dispatcher,adapter,native)}
        record={'app':app,'dispatcher':dispatcher,'adapter':adapter,'runtime':native}
        with patch.object(runtime.sys,'platform','win32'), \
             patch.object(runtime,'process_identity',side_effect=lambda pid:dict(rows[pid])):
            runtime.verify_record(record)
            with self.assertRaisesRegex(ValueError,'ancestry'):
                runtime.verify_record({**record,'dispatcher':{**dispatcher,'parent':99}})
            rows[2]={**dispatcher,'created':'reused'}
            with self.assertRaisesRegex(ValueError,'generation'):
                runtime.verify_record(record)


if __name__ == '__main__':
    unittest.main()
