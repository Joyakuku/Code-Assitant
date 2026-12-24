"""A same-image plugin is evidence for attachment only, never permission to quit."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from bridge.clients import lifecycle
from bridge.clients.deepseek import recovery
from bridge.clients.deepseek.adapter import BRIDGE_REVISION
from bridge.clients.manager import DesktopSessions


class PluginAttachmentTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        exe = root/'Harness App.exe'
        exe.touch()
        home = root/'profile with spaces'
        home.mkdir()
        self.desc = dict(id='deepseek', installed=True, executable=str(exe), dataDirectory=str(home))
        self.script = home/'profiles/desktop/node_modules/billion-context/dist/index.js'
        self.args = {
            11: f'"{exe}"',
            12: f'"{exe}" --expose-internals @deepseek-ai/dsh-desktop-host "{home / "profiles/desktop"}"',
            13: f'"{exe}" "{self.script}" start --host 127.0.0.1 --port 8765',
            14: f'"{exe}" --type=renderer',
        }
        self.ids = {n: dict(parent=p, start=f'/Date({n})/') for n, p in [(11, 2), (12, 11), (13, 12), (14, 11)]}
        self.endpoint = root/'endpoint.json'
        self.endpoint.write_text(json.dumps(dict(pid=12, generation='original', port=12345)))
        self.detail = dict(bridgeRevision=BRIDGE_REVISION, complete=True, sessions=[])
        self.status = dict(bridgeRevision=BRIDGE_REVISION, connected=True, configured=True)
        self.adapter = Mock(directory=root, home=home, manual=False)
        self.adapter.call.side_effect = lambda action: {'status': self.status, 'lifecycle': self.detail}[action]
        self.owner = DesktopSessions.__new__(DesktopSessions)
        self.owner.adapters = {'deepseek': self.adapter}
        self.owner.config = {}
        self.owner.instance = self.owner.deepseek_restore_error = None
        self.owner._descriptor = Mock(return_value=self.desc)
        self.owner._save_client_settings = Mock()
        self.owner._stop_client = Mock()
        self.enterContext(patch.object(lifecycle.sys, 'platform', 'win32'))
        self.enterContext(patch.object(lifecycle.DesktopApp, 'processes', side_effect=lambda: list(self.args)))
        for module in (lifecycle, recovery):
            self.enterContext(patch.object(module, '_commands', side_effect=lambda app, pids: self.args.copy()))
        self.enterContext(patch.object(recovery, '_identities', side_effect=lambda pids: {k:v.copy() for k,v in self.ids.items()}))
        self.ports = self.enterContext(patch.object(recovery, '_ports', return_value=[12345]))
        self.launch = self.enterContext(patch.object(lifecycle, 'launch_deepseek'))

    def test_reuses_verified_connector_without_changing_generic_shutdown_state(self):
        self.owner._prepare_deepseek()
        self.assertEqual(self.owner.config['setup']['deepseek']['connectionState'], 'connected')
        self.launch.assert_not_called()
        self.owner._stop_client.assert_not_called()
        self.adapter.ensure_installed.assert_not_called()
        state = lifecycle.inspect_client(self.desc)
        self.assertTrue(state['unknown'])
        with self.assertRaises(ValueError):
            self.owner._assert_idle('deepseek', state)

    def test_ambiguous_command_or_parent_stays_blocked(self):
        original = self.args[13]
        for command in (self.args[11], original+' --eval', original.replace('8765','80000'),
                        original.replace('127.0.0.1', '0.0.0.0'), original.replace('desktop','desktop2')):
            with self.subTest(command=command), self.assertRaises(ValueError):
                self.args[13] = command
                self.owner._prepare_deepseek()
        self.args[13] = original
        for parent, birth in [(11, 13), (12, 9)]:
            self.ids[13].update(parent=parent, start=f'/Date({birth})/')
            with self.assertRaises(ValueError):
                self.owner._prepare_deepseek()
        self.launch.assert_not_called()
        self.adapter.call.assert_not_called()

    def test_rejects_live_work_incomplete_evidence_and_outdated_connector(self):
        for field, value in [('sessions', [{'status':'running'}]), ('complete', False)]:
            with patch.dict(self.detail, {field:value}), self.assertRaises(ValueError):
                self.owner._prepare_deepseek()
        with patch.dict(self.status, updateRequired=True), self.assertRaises(ValueError):
            self.owner._prepare_deepseek()
        self.owner._save_client_settings.assert_not_called()
        self.launch.assert_not_called()

    def test_rechecks_endpoint_and_process_generation_after_idle(self):
        for kind in ['port', 'endpoint', 'start']:
            def change(action):
                if action == 'status':
                    return self.status
                if kind == 'endpoint':
                    self.endpoint.write_text(json.dumps(dict(pid=12, generation='changed', port=12345)))
                elif kind == 'start':
                    self.ids[13]['start'] = '/Date(99)/'
                else:
                    self.ports.return_value = []
                return self.detail
            self.ports.return_value = [12345]
            self.adapter.call.side_effect = change
            with self.subTest(kind=kind), self.assertRaises(ValueError):
                self.owner._prepare_deepseek()
        self.launch.assert_not_called()
        self.owner._save_client_settings.assert_not_called()
