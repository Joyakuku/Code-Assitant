"""Isolated Windows startup races. No launcher, user registry or installed App."""
import json
import os
import subprocess
import sys
import unittest
from unittest.mock import Mock, patch

from bridge.clients.codex import desktop_recovery as recovery, desktop_runtime as runtime
import test_windows_desktop_recovery as fixture


_BARRIER = r"""
import time
original = getattr(windows.recovery, os.environ['TEST_COMMIT'])
home = Path(os.environ['CODEX_HOME'])
def pause(*args, **kwargs):
    (home / 'paused').touch()
    until = time.monotonic() + 10
    while not (home / 'continue').is_file():
        if time.monotonic() > until:
            raise TimeoutError('test barrier')
        time.sleep(.02)
    return original(*args, **kwargs)
setattr(windows.recovery, os.environ['TEST_COMMIT'], pause)
"""

_NATIVE = r"""
import os
from pathlib import Path
(Path(os.environ['CODEX_HOME']) / 'started').touch()
""" + fixture.NATIVE

_PIPELINED = r"""
import json, os, sys
first = json.loads(sys.stdin.buffer.readline())
second = json.loads(sys.stdin.buffer.readline())
print(json.dumps({'id': first['id'], 'result': {'codexHome': os.environ['CODEX_HOME']}}), flush=True)
print(json.dumps({'id': second['id'], 'result': second['params']}), flush=True)
sys.stdin.buffer.read()
"""


@unittest.skipUnless(sys.platform == 'win32', 'Windows startup and private records')
class StartupCommitTests(unittest.TestCase):
    setUp = fixture.NativeDesktopTests.setUp
    eventually = fixture.NativeDesktopTests.eventually
    launch = fixture.NativeDesktopTests.launch

    def revoke(self):
        from bridge.platforms.windows import codex_launch
        with patch.object(codex_launch, 'get_environment', return_value=None), \
                patch.object(codex_launch, 'restore_environment', side_effect=AssertionError('registry write')):
            runtime.release_takeover(self.home)
        self.assertTrue(runtime.takeover_disabled(self.home))

    def start_adapter(self, native, *, nested, phase=''):
        adapter = fixture.ADAPTER
        if phase:
            adapter = adapter.replace('ensure_user_owner()', 'ensure_user_owner()\n' + _BARRIER)
        command = [self.config['cli'], '-I', '-B', '-u', '-c', *([fixture.HOST] if nested else []),
                   adapter, str(fixture.ROOT), str(self.settings), native, 'exit']
        env = dict(os.environ, CODEX_HOME=str(self.home), CODEX_SQLITE_HOME=str(self.home), TEST_COMMIT=phase)
        return subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                creationflags=subprocess.CREATE_NO_WINDOW, env=env)

    def revoke_before(self, phase, *, nested):
        with self.start_adapter(_NATIVE, nested=nested, phase=phase) as process:
            try:
                init = {'id': 1, 'method': 'initialize', 'params': {'clientInfo': {'name': 'Codex Desktop'}}}
                process.stdin.write(json.dumps(init).encode() + b'\n')
                process.stdin.flush()
                self.eventually(lambda: (self.home / 'paused').exists() or process.poll() is not None)
                self.assertIsNone(process.poll())
                before = runtime._read(self.active)
                self.assertFalse(before['ready'])
                self.assertEqual('host' in before, nested)
                self.revoke()
                self.assertEqual(runtime._read(self.active), before)
                (self.home / 'continue').touch()
                process.wait(timeout=8)
                self.assertFalse(process.stdout.read(), 'Unexpected initialization acknowledgement')
                self.assertNotIn(b'Fatal Python error', process.stderr.read())
                self.assertEqual((self.home / 'started').exists(), phase == 'publish_ready')
                self.assertTrue(recovery._absent(before['runtime']))
                self.assertFalse(self.active.exists())
                self.assertTrue(runtime.takeover_disabled(self.home))
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait(timeout=3)

    def test_direct_release_before_resume(self):
        self.revoke_before('resume', nested=False)

    def test_hosted_release_before_resume(self):
        self.revoke_before('resume', nested=True)

    def test_direct_release_before_ready(self):
        self.revoke_before('publish_ready', nested=False)

    def test_hosted_release_before_ready(self):
        self.revoke_before('publish_ready', nested=True)

    def test_same_write_as_initialize_keeps_every_following_request(self):
        import _winapi
        import msvcrt
        init = {'id': 1, 'method': 'initialize', 'params': {'clientInfo': {'name': 'Codex Desktop'}}}
        next_request = {'id': 2, 'method': 'thread/list', 'params': {'limit': 7}}
        for nested in (False, True):
            with self.subTest(nested=nested), self.start_adapter(_PIPELINED, nested=nested) as process:
                try:
                    data = ''.join(json.dumps(row) + '\n' for row in (init, next_request)).encode()
                    process.stdin.write(data)
                    process.stdin.flush()
                    out = msvcrt.get_osfhandle(process.stdout.fileno())
                    self.eventually(lambda: _winapi.PeekNamedPipe(out, 4096)[0].count(b'\n') == 2, 5)
                    self.assertEqual(json.loads(process.stdout.readline())['id'], 1)
                    self.assertEqual(json.loads(process.stdout.readline()), {'id': 2, 'result': {'limit': 7}})
                    process.stdin.close()
                    self.assertEqual(process.wait(6), 0)
                finally:
                    if process.poll() is None:
                        process.stdin.close()
                        process.wait(timeout=8)

    def test_auxiliary_stdio_passes_all_bytes_without_publishing_a_writer(self):
        data = b'{"method":"native-only"}\r\n' + b'\x00\r\n\xff\t' * 30000
        native = 'import sys; sys.stdout.buffer.write(sys.stdin.buffer.read())'
        with self.start_adapter(native, nested=False) as process:
            output, _ = process.communicate(data, timeout=8)
            self.assertEqual(process.returncode, 0)
            self.assertEqual(output, data)
            self.assertFalse(self.active.exists())

    def test_already_ready_writer_survives_release_and_never_needs_initialize_lock(self):
        with runtime.initialization_lock(self.home):
            process, record = self.launch()
        self.revoke()
        self.assertIsNone(process.poll())
        self.assertFalse(recovery._absent(record['runtime']))
        self.assertEqual(runtime._read(self.active), record)
        process.stdin.close()
        self.assertEqual(process.wait(8), 0)
        self.assertFalse(self.active.exists())

    def test_commits_hold_release_lock_and_reject_changed_settings_or_active_record(self):
        # Only the file locks and protected records are real in this test.
        def role(pid, parent):
            return dict(pid=pid, parent=parent, created=134000000000000000, session=1,
                        image=self.config['application'])
        record = dict(home=str(self.home), version=1, ready=False, cli=self.config['cli'],
                      generation='20261226-a1bc-4056-8910-aabbccddeeff',
                      app=role(1, 0), adapter=role(os.getpid(), 1), runtime=role(os.getpid() + 1, os.getpid()))
        runtime._write(self.active, json.dumps(record))
        child = Mock(pid=record['runtime']['pid'])

        def under_lock(*_):
            with self.assertRaises(runtime.DesktopRuntimeBusy), runtime.exclusive_lock(self.home, 'ordinary-launch'):
                self.fail('Release could overlap startup commit')

        with runtime.exclusive_lock(self.home, 'runtime'), patch.object(runtime, 'verify_record'):
            runtime._write(self.settings, json.dumps(dict(self.config, launcher='changed')))
            with self.assertRaises(recovery.RecoveryBlocked):
                recovery.resume(child, self.config, record)
            child.resume.assert_not_called()
            runtime._write(self.settings, json.dumps(self.config))
            child.resume.side_effect = under_lock
            recovery.resume(child, self.config, record)
            child.resume.assert_called_once()
            later = dict(record, generation='20261226-a1bc-4056-8910-bbaaccddeeff')
            runtime._write(self.active, json.dumps(later))
            with self.assertRaises(recovery.RecoveryBlocked):
                recovery.publish_ready(self.config, record)
            self.assertEqual(runtime._read(self.active), later)
            runtime._write(self.active, json.dumps(record))
            with patch.object(runtime, '_write', side_effect=PermissionError):
                with self.assertRaises(PermissionError):
                    recovery.publish_ready(self.config, record)
            self.assertFalse(record['ready'])
            with patch.object(runtime, '_write', side_effect=under_lock) as write:
                recovery.publish_ready(self.config, record)
                write.assert_called_once()
