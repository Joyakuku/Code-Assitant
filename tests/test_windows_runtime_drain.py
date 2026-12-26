"""Only synthetic Windows adapters and native stdio servers are started here."""
from concurrent.futures import ThreadPoolExecutor
import json
import subprocess
import sys
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from bridge.clients.codex import desktop_recovery as recovery
from bridge.clients.codex.app_server import AppServerRequestNotSent, AppServerUnknownResult
from bridge.clients.codex.desktop_stdio import DesktopStdio
import test_windows_desktop_recovery as fixture


class RouterDrainTests(unittest.TestCase):
    def test_blocked_write_expires_as_unknown_without_replay_or_fresh_admission(self):
        entered = threading.Event()
        released = threading.Event()
        writes = []

        def write(data):
            writes.append(data)
            entered.set()
            if not released.wait(3):
                self.fail('Router lock prevented the owner releasing its own job')
            raise BrokenPipeError()

        def wait(timeout):
            if not released.is_set():
                raise subprocess.TimeoutExpired('fixture', timeout)
            return 1

        router = DesktopStdio(write, Mock(), Mock())
        router.ready = True
        child = SimpleNamespace(stdin=Mock(), desktop_started=True, returncode=1,
                                close_job=Mock(side_effect=released.set), wait=wait)
        with ThreadPoolExecutor(max_workers=1) as pool, patch.object(recovery, '_BUSY_GRACE', .1), \
                patch.object(recovery, '_private', return_value={'generation': 'new'}):
            pending = pool.submit(router.request_packet, 'thread/fork', {'threadId': 'local'})
            self.assertTrue(entered.wait(1))
            active = Mock()
            recovery.close_child(child, active, {'generation': 'old'}, router=router)
            with self.assertRaises(AppServerUnknownResult):
                pending.result(1)
            with self.assertRaises(AppServerRequestNotSent):
                router.request_packet('thread/fork', {})
            self.assertEqual(len(writes), 1)
            self.assertFalse(router.ready)
            self.assertFalse(router.pending)
            active.unlink.assert_not_called()
            child.close_job.assert_called_once_with()
            child.stdin.close.assert_called_once_with()

    def test_eof_precedes_grace_and_only_confirmed_original_records_leave(self):
        for busy, seconds in ((False, 4), (True, 25)):
            with self.subTest(busy=busy):
                router = DesktopStdio(Mock(), Mock(), Mock())
                if busy:
                    router.from_native({'method': 'turn/started', 'params': {'threadId': 'local'}})
                child = SimpleNamespace(stdin=Mock(), desktop_started=True, returncode=0, close_job=Mock())
                calls = []

                def wait(timeout):
                    child.stdin.close.assert_called_once_with()
                    calls.append(timeout)
                    return 0

                child.wait = wait
                active, record = Mock(), {'generation': 'old'}
                with patch.object(recovery, '_private', return_value=record):
                    recovery.close_child(child, active, record, router=router)
                self.assertGreater(calls[0], seconds - 1)
                self.assertLessEqual(calls[0], seconds)
                child.close_job.assert_called_once_with()
                active.unlink.assert_called_once_with()


# Consume one byte to prove the adapter is inside a native write. The remaining
# message greatly exceeds the pipe capacity. Neither server reads another byte.
_BLOCKED = r"""
import json, os, sys, time
init = json.loads(sys.stdin.readline())
print(json.dumps({'id': init['id'], 'result': {'codexHome': os.environ['CODEX_HOME']}}), flush=True)
assert sys.stdin.buffer.read(1) == b'{'
print('write-started', file=sys.stderr, flush=True)
if 'hang' not in sys.argv:
    os.close(sys.stdout.fileno())
time.sleep(15)
"""


@unittest.skipUnless(sys.platform == 'win32', 'Windows native pipes and jobs')
class NativeDrainTests(unittest.TestCase):
    setUp = fixture.NativeDesktopTests.setUp
    eventually = fixture.NativeDesktopTests.eventually
    launch = fixture.NativeDesktopTests.launch

    def exercise(self, nested):
        import _winapi
        import msvcrt
        adapter = fixture.ADAPTER.replace('ensure_user_owner()', 'ensure_user_owner()\nwindows.recovery._BUSY_GRACE = 1')
        with patch.object(fixture, 'ADAPTER', adapter), patch.object(fixture, 'NATIVE', _BLOCKED):
            process, record = self.launch(nested=nested, hang=nested)
        frame = json.dumps({'id': 2, 'method': 'turn/start', 'params': {'body': 'x' * 524288}})
        process.stdin.write(frame.encode() + b'\n')
        process.stdin.flush()
        err = msvcrt.get_osfhandle(process.stderr.fileno())
        self.eventually(lambda: _winapi.PeekNamedPipe(err, 0)[0] > 0, 4)
        self.assertEqual(process.stderr.readline().strip(), b'write-started')
        if nested:
            # Leave our own copy of the input pipe open to force the owner
            # watchdog to detect the hard exit of the synthetic app host.
            process.kill()
        process.wait(timeout=6)
        self.eventually(lambda: recovery._absent(record['adapter']), 6)
        self.assertTrue(recovery._absent(record['runtime']))
        self.assertFalse(self.active.exists())

    def test_host_exits_during_a_blocked_runtime_write(self):
        self.exercise(nested=True)

    def test_runtime_output_closes_during_a_blocked_runtime_write(self):
        self.exercise(nested=False)
