import json
import os
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest.mock import patch

from bridge.clients.deepseek.legacy_gateway import Harness, save, command
from bridge.app.desktop import Desktop
from bridge.app.lifecycle import GatewayControl, request_pairing

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT/'tests/fixtures/harness_runtime.py'


class RuntimeTests(unittest.TestCase):
    def setUp(self):
        original_command = command
        launcher = patch('bridge.clients.deepseek.legacy_gateway.command', side_effect=lambda path: [sys.executable, path] if path == str(FIXTURE) else original_command(path))
        launcher.start(); self.addCleanup(launcher.stop)
        self.temp = tempfile.TemporaryDirectory(dir=ROOT/'.tmp')
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.runtime = Harness(self.directory)
        self.addCleanup(self.runtime.close)
        self.config = {'executable': str(FIXTURE), 'workspace': str(self.directory), 'home': str(self.directory/'home')}
        save(self.directory, self.config)

    def test_start_handshake_private_logs_and_stop(self):
        value = self.runtime.control({'action': 'start'})
        self.assertTrue(value['running'])
        process = self.runtime.process
        self.assertTrue(self.runtime.cookie.startswith('dsh-auth-fixture='))
        self.assertNotIn('fixture_cookie', json.dumps(value))
        self.assertNotIn('launch_token', json.dumps(value))
        self.assertNotIn('API_KEY', json.dumps(value))
        self.assertEqual(set(self.runtime.status()), {'running', 'state'})
        invocation = json.loads((self.directory/'home/fixture.json').read_text())
        self.assertEqual(invocation['cwd'], str(self.directory))
        self.assertEqual(invocation['argv']['profile'], 'web')
        self.runtime.control({'action': 'start'})
        self.assertIs(self.runtime.process, process)
        with self.assertRaises(ValueError): self.runtime.control({'action': 'save', 'config': self.config})
        self.runtime.cookie_until = 0
        self.assertTrue(self.runtime.endpoint()[1])
        self.runtime.control({'action': 'stop'})
        self.assertIsNotNone(process.poll())
        self.assertFalse(self.runtime.cookie)
        with self.assertRaises(ValueError): self.runtime.endpoint()

    def test_local_control_and_offline_config(self):
        desktop = Desktop(self.directory)
        with patch.object(desktop, 'status', return_value={'running': False}):
            self.assertEqual(desktop.harness({'action': 'status'})['config'], self.config)
            with self.assertRaises(ValueError): desktop.harness({'action': 'start'})
        control = GatewayControl(self.directory)
        control.start(lambda: None, lambda value: None, harness=self.runtime.control)
        self.addCleanup(control.close)
        value = request_pairing(self.directory, {'action': 'harness', 'value': {'action': 'start'}}, timeout=8)
        self.assertTrue(value['running'])
        self.assertTrue(control.record['harnessManagement'])

    def test_failure_validation_and_shutdown(self):
        with self.assertRaises(ValueError): command('untrusted.cmd')
        with self.assertRaises(ValueError): save(self.directory, {**self.config, 'workspace': '/does/not/exist'})
        with patch('bridge.clients.deepseek.legacy_gateway.subprocess.Popen', side_effect=OSError('private value')):
            with self.assertRaises(ValueError) as error: self.runtime.control({'action': 'start'})
        self.assertNotIn('private value', str(error.exception))
        self.assertEqual(self.runtime.phase, 'failed')
        self.runtime.close()
        with self.assertRaises(ValueError): self.runtime.control({'action': 'start'})
