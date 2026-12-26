"""Selected-host stdio contracts. No SSH process or daemon is started."""

import shlex
import unittest
from unittest.mock import patch

from bridge.clients.claude import remote as claude
from bridge.clients.codex import remote as codex
from bridge.features.network.retry import ConnectionUnavailable
from bridge.features.network.ssh import ssh_command


class SshCommandTests(unittest.TestCase):
    def test_both_adapters_use_the_same_validated_argument_vector(self):
        self.assertIs(codex.ssh_command, ssh_command)
        self.assertIs(claude.ssh_command, ssh_command)
        self.assertIs(codex.RemoteUnavailable, ConnectionUnavailable)
        self.assertEqual(ssh_command('saved-host'), [
            'ssh', '-T', '-o', 'BatchMode=yes', '-o', 'ClearAllForwardings=yes',
            '-o', 'ConnectTimeout=8', '-o', 'StrictHostKeyChecking=yes',
            '-o', 'UpdateHostKeys=no', 'saved-host', 'exec "$SHELL" -lc "exec python3 -"'])
        for alias in (None, 7, '', '-option', 'bad host', 'a\tb', 'a\nb', 'a\u3000b'):
            with self.subTest(alias=alias), self.assertRaises(ConnectionUnavailable):
                ssh_command(alias)

    def test_probe_and_worker_cannot_change_a_later_stdin_read(self):
        original = ssh_command('saved-host')
        generation = {'home': '/fixture home', 'executable': '/fixture bin/codex', 'socket': '/fixture socket'}
        with patch('bridge.clients.codex.app_server.CodexAppServer') as server:
            with codex.ssh_cli_probe('saved-host', {'generation': generation}):
                probe = server.call_args.kwargs['command']
                self.assertEqual(probe[:-1], original[:-1])
                self.assertIn('app-server proxy --sock', probe[-1])
            server.return_value.close.assert_called_once_with()
        source = "print('synthetic worker')"
        with patch.object(claude, 'worker_source', return_value=source):
            worker = claude._command('saved-host')
        self.assertEqual(worker[:-1], original[:-1])
        self.assertEqual(shlex.split(worker[-1]), ['exec', '$SHELL', '-lc', 'exec python3 -u -c ' + shlex.quote(source)])
        self.assertEqual(ssh_command('saved-host'), original)
        self.assertIsNot(ssh_command('saved-host'), original)
        self.assertEqual(original[-1], 'exec "$SHELL" -lc "exec python3 -"')
