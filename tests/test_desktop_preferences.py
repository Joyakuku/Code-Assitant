"""Discovery consumes only the desktop preferences of its own data directory."""
import json
import os
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from bridge.app.desktop import Desktop
from bridge.clients.manager import DesktopSessions
from bridge.features.clients.preferences import desktop_preferences


class DesktopPreferenceTests(unittest.TestCase):
    def setUp(self):
        scratch = Path(__file__).resolve().parents[1]/'.tmp'
        scratch.mkdir(exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.path = self.root/'desktop.json'
        self.manager = SimpleNamespace(directory=self.root/'desktop-sessions', config={}, bridge=None)

    def test_defaults_are_read_each_time_without_creating_a_profile(self):
        absent = self.root/'absent'
        with patch.dict(os.environ), patch.object(Path, 'home', return_value=self.root):
            os.environ.pop('CODEX_HOME', None)
            self.assertEqual(desktop_preferences(absent), {
                'autoStart': False, 'port': 8787, 'codexHome': str(self.root/'.codex'),
                'ipcPath': '', 'codexBin': ''})
            os.environ['CODEX_HOME'] = 'fixture-home'
            self.assertEqual(desktop_preferences(absent)['codexHome'], 'fixture-home')
        self.assertFalse(absent.exists())

    def test_discovery_reads_the_desktop_file_then_applies_current_installation_overrides(self):
        desktop = Desktop(self.root)
        self.manager.directory.mkdir()
        (self.manager.directory/'desktop.json').write_text('{"port": 9999}', encoding='utf-8')
        saved = {'autoStart': False, 'port': 8765, 'codexHome': '', 'ipcPath': 'ipc', 'codexBin': 'bin'}
        stale = {'lan': True, 'tunnel': True, 'connections': ['old'], 'desktopExecutable': 'stale'}
        self.path.write_text(json.dumps({**saved, **stale}), encoding='utf-8')
        self.assertEqual(desktop.preferences(), saved)
        self.assertEqual(DesktopSessions._discovery_preferences(self.manager), saved)
        overrides = {'codexHome': 'configured-home', 'claudeHome': 'other-home',
                     'zcodeApplication': 'app', 'antigravityApplication': 'chosen',
                     'antigravityApplications': ['first', 'second']}
        self.manager.config.update(overrides, port=9998, unrelatedApplication='ignored')
        index = {'desktopExecutableSource': 'manual', 'desktopExecutable': 'selected'}
        self.manager.bridge = SimpleNamespace(accounts=SimpleNamespace(index=index))
        current = DesktopSessions._discovery_preferences(self.manager)
        self.assertEqual(current, {**saved, **overrides, 'desktopExecutable': 'selected'})
        self.assertEqual(desktop.preferences(), saved)

    def test_discovery_and_controls_both_reject_corrupt_configuration(self):
        desktop = Desktop(self.root)
        self.path.write_bytes(b'{')
        with self.assertRaises(json.JSONDecodeError):
            desktop.preferences()
        with self.assertRaises(json.JSONDecodeError):
            DesktopSessions._discovery_preferences(self.manager)
