"""Windows-only integration checks. Targets are private, self-created Python fixtures."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import ctypes
import os
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import Mock, patch

if sys.platform == 'win32':
    import _winapi
    import msvcrt
    from bridge.platforms.windows import runtime_child


_ADAPTER = '''
import sys, os
sys.path.insert(0, sys.argv[1])
import bridge.platforms.windows as windows
windows.__path__.insert(0, sys.argv[2])
from bridge.platforms.windows import runtime_child
child = runtime_child.spawn(sys.executable, ['-I', '-B', '-c', sys.argv[3]], os.environ)
if sys.argv[4] == 'running':
    child.resume()
    print(child.pid, int(child.stdout.readline()), flush=True)
else:
    print(child.pid, flush=True)
sys.stdin.buffer.read()
'''

_RUNTIME = '''
import subprocess, sys, time
grandchild = subprocess.Popen([sys.executable, '-I', '-B', '-c', 'import time; time.sleep(3)'],
    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    creationflags=subprocess.CREATE_NO_WINDOW)
print('runtime-error-stream', file=sys.stderr, flush=True)
print(grandchild.pid, flush=True)
time.sleep(15)
'''


@unittest.skipUnless(sys.platform == 'win32', 'Windows process containment')
class RuntimeChildTests(unittest.TestCase):
    executable = getattr(sys, '_base_executable', sys.executable)

    def child(self, body='import time; time.sleep(15)', *args, env=None):
        process = runtime_child.spawn(self.executable, ['-I', '-B', '-c', body, *args],
                                      os.environ if env is None else env)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.stdin.close)
        self.addCleanup(process.wait, 5)
        self.addCleanup(process.close_job)
        return process

    def test_suspended_publish_then_binary_stdio_and_exact_environment(self):
        from bridge.platforms.windows import zcode_pipe
        body = ('import sys,os; sys.stdout.buffer.write(sys.stdin.buffer.read()+'
                'os.environ["NATIVE_CHILD_TEST"].encode()+sys.argv[1].encode()); sys.exit(17)')
        value, argument = '中文=进程', 'a b"c\\'
        p = self.child(body, argument, env={**os.environ, 'NATIVE_CHILD_TEST': value})
        self.assertEqual(zcode_pipe._identity(p.pid, parent=True)['parent'], os.getpid())
        self.assertIn(p.pid, runtime_child.child_processes(os.getpid()))
        self.assertIsNone(p.poll())
        self.assertIsNone(p.returncode)
        self.assertFalse(os.get_handle_inheritable(p._job))
        self.assertFalse(os.get_inheritable(p.stdin.fileno()))
        self.assertFalse(os.get_inheritable(p.stdout.fileno()))
        payload = b'\xff\r\n\0end'
        p.stdin.write(payload)
        p.stdin.close()
        with self.assertRaises(subprocess.TimeoutExpired):
            p.wait(timeout=.03)
        p.resume()
        self.assertEqual(p.wait(timeout=5), 17)
        self.assertEqual(p.stdout.read(), payload + value.encode() + argument.encode())
        self.assertEqual((p.returncode, p.poll(), p.wait(0)), (17, 17, 17))
        p.close_job()
        p.close_job()

    def test_close_job_can_interrupt_a_wait_without_inheriting_foreign_handles(self):
        read, write = os.pipe()
        self.addCleanup(os.close, read)
        try:
            os.set_inheritable(write, True)
            p = self.child()
        finally:
            os.close(write)
        # An unrelated inheritable writer must not keep this pipe alive.
        with self.assertRaises(BrokenPipeError):
            _winapi.PeekNamedPipe(msvcrt.get_osfhandle(read), 0)
        p.resume()
        with ThreadPoolExecutor(max_workers=1) as executor:
            waited = executor.submit(p.wait, 5)
            p.close_job()
            self.assertIsNotNone(waited.result(timeout=6))
        p.close_job()

    def test_process_creation_fails_closed_before_any_uncontained_launch(self):
        kernel = runtime_child._kernel()
        with patch.object(kernel, 'UpdateProcThreadAttribute', return_value=0), \
                patch.object(kernel, 'CreateProcessW') as create, patch.object(subprocess, 'Popen') as fallback:
            with self.assertRaises(OSError):
                self.child()
            create.assert_not_called()
            fallback.assert_not_called()
        with self.assertRaises(ValueError):
            self.child('print(1)\0')
        with self.assertRaises(ValueError):
            self.child(env={'invalid=key': 'value'})

    def test_launch_failure_after_publication_closes_suspended_job(self):
        p = self.child()
        with patch.object(runtime_child._kernel(), 'ResumeThread', return_value=0xffffffff):
            with self.assertRaises(OSError):
                p.resume()
        self.assertIsNotNone(p.wait(timeout=5))

    def test_incomplete_process_snapshot_cannot_prove_absence(self):
        def denied(*_):
            ctypes.set_last_error(5)
            return False
        with patch.object(runtime_child._kernel(), 'Process32NextW', side_effect=denied):
            with self.assertRaises(OSError) as caught:
                runtime_child.child_processes(os.getpid())
            self.assertEqual(caught.exception.winerror, 5)
        for invalid in (0, -1, True, 2**32, '12'):
            with self.assertRaises(ValueError):
                runtime_child.child_processes(invalid)

    def check_hard_exit(self, mode):
        import bridge.platforms.windows as windows
        core = Path(windows.__path__[-1]).resolve().parents[2]
        platform = Path(runtime_child.__file__).resolve().parent
        with ExitStack() as cleanup:
            pool = cleanup.enter_context(ThreadPoolExecutor(max_workers=1))
            adapter = cleanup.enter_context(subprocess.Popen(
                [self.executable, '-I', '-B', '-c', _ADAPTER, str(core), str(platform), _RUNTIME, mode],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                creationflags=subprocess.CREATE_NO_WINDOW))
            cleanup.callback(adapter.kill)  # The exact self-created process only.
            ids = pool.submit(adapter.stdout.readline).result(timeout=8).split()
            self.assertEqual(len(ids), 2 if mode == 'running' else 1)
            handles = []
            for value in ids:
                handle = _winapi.OpenProcess(_winapi.SYNCHRONIZE, False, int(value))
                cleanup.callback(_winapi.CloseHandle, handle)
                self.assertEqual(_winapi.WaitForSingleObject(handle, 0), _winapi.WAIT_TIMEOUT)
                handles.append(handle)
            self.assertIn(int(ids[0]), runtime_child.child_processes(adapter.pid))
            if mode == 'running':
                self.assertIn(int(ids[1]), runtime_child.child_processes(int(ids[0])))
                self.assertNotIn(int(ids[1]), runtime_child.child_processes(adapter.pid))
            adapter.kill()
            adapter.wait(timeout=5)
            self.assertEqual(_winapi.WaitForSingleObject(handles[0], 2000), _winapi.WAIT_OBJECT_0)
            if mode == 'running':
                self.assertEqual(_winapi.WaitForSingleObject(handles[1], 0), _winapi.WAIT_TIMEOUT)
                self.assertEqual(_winapi.WaitForSingleObject(handles[1], 5000), _winapi.WAIT_OBJECT_0)
                self.assertEqual(adapter.stderr.read().strip(), b'runtime-error-stream')

    def test_adapter_hard_exit_before_resume_cannot_strand_a_process(self):
        self.check_hard_exit('suspended')

    def test_adapter_hard_exit_kills_runtime_but_spares_grandchild(self):
        self.check_hard_exit('running')

    def test_verified_process_rejects_replacements_then_exits_once(self):
        from bridge.platforms.windows import zcode_pipe
        p = self.child()
        p.resume()
        identity = zcode_pipe._identity(p.pid, parent=True)
        for key in ('parent', 'session', 'created', 'image'):
            with self.subTest(field=key), self.assertRaises(ValueError):
                changed = identity[key] + ('x' if key == 'image' else 1)
                with runtime_child.verified_process({**identity, key: changed}):
                    self.fail('Replaced generation accepted')
        self.assertIsNone(p.poll())
        callback = Mock(return_value=None)
        with runtime_child.verified_process(identity) as finish:
            finish(callback)
            with self.assertRaises(ValueError):
                finish(callback)
        callback.assert_called_once_with()
        self.assertEqual(p.wait(timeout=2), 1)

    def test_verified_process_rechecks_before_checkpoint_and_expires_after_scope(self):
        from bridge.platforms.windows import zcode_pipe
        p = self.child()
        p.resume()
        identity = zcode_pipe._identity(p.pid, parent=True)
        callback = Mock(return_value=None)
        with runtime_child.verified_process(identity) as finish:
            replaced = {**identity, 'created': identity['created'] + 1}
            with patch.object(zcode_pipe, '_identity', return_value=replaced), self.assertRaises(ValueError):
                finish(callback)
        callback.assert_not_called()
        with runtime_child.verified_process(identity) as stale:
            pass
        with self.assertRaises(ValueError):
            stale(callback)
        with runtime_child.verified_process(identity) as finish:
            with self.assertRaises(ValueError):
                finish(lambda: False)
        self.assertIsNone(p.poll())

    def test_unknown_exit_is_not_replayed(self):
        from bridge.platforms.windows import zcode_pipe, force_exit
        p = self.child()
        p.resume()
        identity = zcode_pipe._identity(p.pid, parent=True)
        with patch.object(force_exit._Native, 'terminate') as terminate, \
                runtime_child.verified_process(identity) as finish:
            with self.assertRaises(OSError):
                finish(lambda: None, timeout=.001)
            with self.assertRaises(ValueError):
                finish(lambda: None)
            terminate.assert_called_once()
        self.assertIsNone(p.poll())

    def test_ancestor_rejected_before_a_termination_handle_is_opened(self):
        # Bind the real native provider before temporarily replacing its factory.
        from bridge.platforms.windows import zcode_pipe, force_exit
        self.assertIs(zcode_pipe._Native, force_exit._Native)
        native = Mock(protected_pids={11, 12})
        for pid in native.protected_pids:
            identity = dict(pid=pid, parent=10, image=self.executable, session=1, created=100)
            with patch.object(force_exit, '_Native', return_value=native), self.assertRaises(ValueError):
                with runtime_child.verified_process(identity):
                    self.fail('Protected PID accepted')
        native.open.assert_not_called()

    def test_natural_exit_during_checkpoint_is_never_followed_by_termination(self):
        from bridge.platforms.windows import zcode_pipe, force_exit
        p = self.child('import sys; sys.stdin.buffer.read()')
        p.resume()
        identity = zcode_pipe._identity(p.pid, parent=True)

        def already_exited():
            p.stdin.close()
            self.assertEqual(p.wait(5), 0)

        with patch.object(force_exit._Native, 'terminate') as terminate, \
                runtime_child.verified_process(identity) as finish:
            with self.assertRaises(ValueError):
                finish(already_exited)
            terminate.assert_not_called()
