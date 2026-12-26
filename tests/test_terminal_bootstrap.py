"""Windows launcher identity, independent of machine installations."""
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
import sys
import unittest


@unittest.skipUnless(sys.platform == 'win32', 'Windows ConPTY')
class TerminalBootstrapTests(unittest.TestCase):
    def launch(self, **overrides):
        from bridge.platforms.windows import terminal
        base = Path(sys._base_executable).resolve(strict=True)
        values = dict(prefix='venv', base_prefix=str(base.parent),
                      executable='venv-redirector.exe', _base_executable=str(base))
        runtime = SimpleNamespace(**{**values, **overrides})
        with patch.object(terminal, 'sys', runtime):
            args = terminal._bootstrap_command('fixture-shell.exe')
        self.assertEqual(args[-2:], ['--terminal-child', 'fixture-shell.exe'])
        return args

    def test_virtual_environment_runs_base_interpreter_as_direct_bootstrap(self):
        command = self.launch()
        self.assertEqual(Path(command[0]), Path(sys._base_executable).resolve())
        self.assertEqual(command[1:3], ['-E', '-S'])
        self.assertEqual(Path(command[3]).name, 'desktop.py')

    def test_frozen_gateway_always_spawns_its_own_installed_executable(self):
        self.assertEqual(self.launch(frozen=True, executable='gateway.exe'),
                         ['gateway.exe', '--terminal-child', 'fixture-shell.exe'])

    def test_unrecognized_base_or_no_virtual_environment_preserves_original_executable(self):
        for override in ({'_base_executable': ''}, {'_base_executable': 'relative.exe'},
                         {'prefix': 'same', 'base_prefix': 'same'},
                         {'base_prefix': str(Path(sys._base_executable).parent / 'different')}):
            self.assertEqual(self.launch(**override)[0], 'venv-redirector.exe')
