"""Windows-only process tests never launch an installed Desktop or use its profile."""
import copy
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from bridge.app.desktop_maintenance import DesktopMaintenance
from bridge.clients.codex import desktop_recovery as recovery, desktop_runtime as runtime
from bridge.clients.codex.desktop_stdio import DesktopStdio

ROOT = Path(__file__).resolve().parents[1]
NATIVE = r"""
import json,os,sys,time
req=json.loads(sys.stdin.readline())
print(json.dumps({'id':req['id'],'result':{'codexHome':os.environ['CODEX_HOME']}}),flush=True)
sys.stdin.buffer.read()
if 'hang' in sys.argv:
    time.sleep(30)
"""
ADAPTER = r"""
import os,sys
from pathlib import Path
sys.path.insert(0,sys.argv[1])
from bridge.clients.codex import desktop_runtime_windows as windows
from bridge.platforms.windows.creation_owner import ensure_user_owner
ensure_user_owner()
sys.exit(windows.run(sys.argv[2],['-I','-B','-u','-c',sys.argv[3],'app-server',sys.argv[4]]))
"""
HOST = r"""
import subprocess,sys
p=subprocess.Popen([sys.executable,'-I','-B','-u','-c',*sys.argv[1:]])
sys.exit(p.wait())
"""


class DrainTests(unittest.TestCase):
    def test_pending_native_and_approval_are_checked_before_close(self):
        for msg in ({'method': 'turn/started', 'params': {'threadId': 'sample'}},
                    {'method': 'approval', 'params': {}, 'id': 5},
                    {'method': 'thread/status/changed', 'params': {'threadId':'sample', 'status':{'type':'active'}}}):
            router = DesktopStdio(Mock(), Mock(), Mock())
            router.from_native(msg)
            self.assertTrue(router.close())
        router = DesktopStdio(Mock(), Mock(), Mock())
        router.from_native({'method': 'turn/started', 'params': {'threadId': 'sample'}})
        router.from_native({'method': 'turn/completed', 'params': {'threadId': 'sample'}})
        self.assertFalse(router.close())

    def test_transient_process_query_errors_do_not_stop_healthy_generation(self):
        stopped, child = Mock(), Mock()
        stopped.wait.side_effect = [False, True]
        child.poll.side_effect = PermissionError()
        with patch.object(recovery, '_absent', side_effect=[OSError(), False]) as absent:
            recovery.wait_for_stop(stopped, child, {'app': {}, 'host': {}})
        self.assertEqual(absent.call_count, 2)
        stopped.set.assert_not_called()

    def test_one_inconclusive_query_does_not_hide_a_confirmed_exit(self):
        stopped, child = Mock(), Mock()
        child.poll.return_value = None
        stopped.wait.side_effect = [False, True]
        with patch.object(recovery, '_absent', side_effect=[OSError(), True]):
            recovery.wait_for_stop(stopped, child, {'app': {}, 'host': {}})
        stopped.set.assert_called_once()

    def test_failed_wait_never_deletes_or_retries(self):
        child = SimpleNamespace(close_job=Mock(), stdin=Mock(), returncode=None, desktop_started=True,
                                wait=Mock(side_effect=subprocess.TimeoutExpired('fixture', 1)))
        path = Mock()
        recovery.close_child(child, path, {}, busy=True)
        self.assertEqual(child.wait.call_args_list[0].kwargs, {'timeout': 25})
        child.close_job.assert_called_once()
        path.unlink.assert_not_called()

    def test_successful_shutdown_preserves_later_generation(self):
        child = SimpleNamespace(close_job=Mock(), stdin=Mock(), returncode=0, desktop_started=True, wait=Mock())
        path = Mock()
        with patch.object(recovery, '_private', return_value={'generation': 'later'}):
            recovery.close_child(child, path, {'generation': 'original'}, busy=False)
        path.unlink.assert_not_called()


def controller(home):
    gate = SimpleNamespace(trial=False, draining=False, acquire=Mock(return_value=True), release=Mock())
    accounts = SimpleNamespace(gate=threading.RLock(), lock=threading.RLock(), idle=Mock(), assert_editable=Mock())
    bridge = SimpleNamespace(host='local', codex_home=home, accounts=accounts, closed=threading.Event(),
                             restart_impact=Mock(return_value={}))
    manager = SimpleNamespace(gateway_running=True, settings_unavailable=False, native_enabled=lambda k:True,
                              closed=threading.Event())
    return DesktopMaintenance(bridge, manager, gate)


class LocalConfirmationTests(unittest.TestCase):
    def setUp(self):
        self.c = controller(Path.cwd())
        read = patch.object(recovery, 'inspect', return_value=('orphan', 'private-generation'))
        self.read = read.start()
        self.addCleanup(read.stop)
        f = patch.object(recovery, 'reclaim')
        self.reclaim = f.start()
        self.addCleanup(f.stop)
        self.payload = {'action':'reclaimDesktopRuntime', 'confirmed':True, 'tasksConfirmed':True,
                        'confirmation':self.c._status()['confirmation']}

    def test_exact_confirmation_and_no_double_dispatch(self):
        self.assertEqual(self.c._status()['confirmation'], self.payload['confirmation'])
        for change in ({'confirmed':1}, {'tasksConfirmed':False}, {'extra':True}, {'confirmation':'wrong'}):
            self.assertEqual(self.c.control(dict(self.payload, **change)), {'state':'changed'})
        self.reclaim.assert_not_called()
        self.assertEqual(self.c.control(self.payload), {'state':'closed'})
        self.assertEqual(self.c.control(self.payload), {'state':'changed'})
        self.reclaim.assert_called_once()
        self.assertEqual(self.reclaim.call_args.args[:2], (self.c.home, 'private-generation'))
        final_check = self.reclaim.call_args.args[-1]
        with patch('bridge.app.desktop_maintenance.time.monotonic',return_value=time.monotonic()+1000):
            with self.assertRaisesRegex(ValueError, '已过期'):
                final_check()

    def test_busy_or_missing_evidence_blocks_action_and_never_leaks(self):
        self.c.bridge.accounts.idle.side_effect = ValueError('private account or title')
        self.assertEqual(self.c.control(self.payload), {'state':'tasks'})
        self.reclaim.assert_not_called()
        self.c.upgrade.trial = True
        with self.assertRaises(ValueError):
            self.c.control(self.payload)

    def test_replaced_or_expired_target_does_not_reuse_approval(self):
        self.read.return_value = ('orphan', 'later')
        self.c._status()
        self.assertEqual(self.c.control(self.payload)['state'], 'changed')
        self.payload['confirmation'] = self.c._status()['confirmation']
        with patch('bridge.app.desktop_maintenance.time.monotonic', return_value=time.monotonic() + 1000):
            self.assertEqual(self.c.control(self.payload)['state'], 'changed')
        self.reclaim.assert_not_called()

    def test_no_shared_state_between_gateways(self):
        other = controller(self.c.home)
        other._status()
        self.assertEqual(other.control(self.payload)['state'], 'changed')
        self.reclaim.assert_not_called()


@unittest.skipUnless(sys.platform == 'win32', 'Windows native isolation')
class NativeDesktopTests(unittest.TestCase):
    def setUp(self):
        from bridge.platforms.windows.creation_owner import ensure_user_owner
        ensure_user_owner()
        temp = tempfile.TemporaryDirectory(dir=ROOT/'.tmp')
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.root = runtime.private_directory(runtime.directory(self.home))
        self.active = self.root/'active.json'
        # A Windows venv executable is a redirection stub, not the interpreter
        # that owns the test. Use the real binary for exact parent identities.
        exe = str(Path(sys._base_executable).resolve())
        self.config = dict(version=1, cli=exe, application=os.path.normcase(exe), home=str(self.home),
                           launcher=exe, command=[exe, str(ROOT/'desktop.py')])
        self.settings = self.root/'settings.json'
        runtime._write(self.settings, json.dumps(self.config))

    def eventually(self, predicate, seconds=10):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if predicate():
                return
            time.sleep(.05)
        self.fail('isolated process transition timed out')

    def launch(self, *, nested=True, hang=False):
        previous = recovery._private(self.active)
        env = dict(os.environ, CODEX_HOME=str(self.home), CODEX_SQLITE_HOME=str(self.home))
        command = [self.config['cli'],'-I','-B','-u','-c', *([HOST] if nested else []),
                   ADAPTER, str(ROOT), str(self.settings), NATIVE, 'hang' if hang else 'exit']
        process = subprocess.Popen(command, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, creationflags=subprocess.CREATE_NO_WINDOW)
        def cleanup():
            if process.poll() is None:
                process.stdin.close()
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=3)
            for stream in (process.stdin, process.stdout, process.stderr):
                stream.close()
        self.addCleanup(cleanup)
        init = {'id':1,'method':'initialize','params':{'clientInfo':{'name':'Codex Desktop'}}}
        process.stdin.write(json.dumps(init).encode()+b'\n')
        process.stdin.flush()
        def ready():
            if process.poll() is not None:
                self.fail(process.stderr.read().decode(errors='replace')[-1200:])
            row = recovery._private(self.active)
            return row and row.get('ready') is True and row['generation'] != (previous or {}).get('generation')
        self.eventually(ready)
        self.assertEqual(recovery.inspect(self.home)[0], 'active')
        record = runtime._read(self.active)
        self.assertEqual('host' in record, nested)
        self.assertEqual(Path(json.loads(process.stdout.readline())['result']['codexHome']), self.home)
        return process, record

    def test_hard_adapter_exit_job_stops_writer_and_next_launch_reconciles(self):
        child, record = self.launch(nested=False)
        self.assertEqual(child.pid,record['adapter']['pid'])
        child.kill()
        child.wait(4)
        self.eventually(lambda: recovery._absent(record['runtime']))
        self.assertTrue(self.active.exists())
        self.assertEqual(recovery.inspect(self.home)[0], 'exited')
        second, after = self.launch(nested=False)
        self.assertNotEqual(record['generation'], after['generation'])
        self.assertFalse(controller(self.home)._sweep(record))
        self.assertEqual(runtime._read(self.active), after)
        second.stdin.close()
        self.assertEqual(second.wait(8), 0)
        self.assertFalse(self.active.exists())

    def test_host_disappears_while_input_still_open_and_runtime_ignores_eof(self):
        child, record = self.launch(hang=True)
        self.assertEqual(child.pid,record['host']['pid'])
        child.kill()
        child.wait(4)
        self.eventually(lambda: recovery._absent(record['adapter']), 13)
        self.assertTrue(recovery._absent(record['runtime']))
        self.assertFalse(self.active.exists())

    def test_sweep_only_after_both_exits(self):
        child, record = self.launch(nested=False)
        service = controller(self.home)
        self.assertFalse(service._sweep(record))
        child.kill()
        child.wait(4)
        self.eventually(lambda: recovery._absent(record['runtime']))
        self.assertTrue(service._sweep(record))
        self.assertFalse(self.active.exists())
        service.upgrade.release.assert_called_once()

    def test_writer_lock_rejects_parallel_startup(self):
        child, record = self.launch()
        with self.assertRaises(runtime.DesktopRuntimeBusy):
            with runtime.exclusive_lock(self.home,'runtime'):
                self.fail('second writer entered')
        self.assertEqual(runtime._read(self.active),record)
        child.stdin.close()
        self.assertEqual(child.wait(8),0)
        self.assertFalse(self.active.exists())

    def test_empty_and_damaged_records_never_admit(self):
        for item in (None, 0, False, [], 'unexpected', {}, {'runtime':None}, {'runtime':{'pid':1}}, {'generation':'broken'}):
            runtime._write(self.active, json.dumps(item))
            with self.assertRaises(recovery.RecoveryBlocked):
                recovery.reconcile(self.home, self.config)
            self.assertEqual(runtime._read(self.active),item)

    def orphan(self, *, children=False):
        # This fixture alone emulates the old unsupervised launch. Each owner
        # exits on purpose, leaving a disposable, time-limited python.exe.
        import uuid
        from bridge.platforms.windows.force_exit import _Native
        worker = """
import json,os,sys,subprocess
sys.path.insert(0,sys.argv[1])
from bridge.clients.codex.desktop_runtime import process_identity
step = int(sys.argv[2])
row = process_identity(os.getpid())
print(json.dumps(row),flush=True)
if step:
    subprocess.run([sys.executable,'-I','-B','-c',sys.argv[3],sys.argv[1],str(step-1),sys.argv[3],sys.argv[4]],check=True)
else:
    p = subprocess.Popen([sys.executable,'-I','-B','-c',sys.argv[4],'app-server'],
        creationflags=subprocess.CREATE_NO_WINDOW,
        stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    print(json.dumps(process_identity(p.pid)),flush=True)
"""
        body = 'import time;time.sleep(20)'
        if children:
            body = ('import subprocess,sys,time;subprocess.Popen([sys.executable,"-I","-c","import time;time.sleep(4)"]);'
                    'time.sleep(14)')
        result = subprocess.run([self.config['cli'],'-I','-B','-c',worker,str(ROOT),'3',worker,body],
                                capture_output=True, check=True, timeout=9, creationflags=subprocess.CREATE_NO_WINDOW,
                                env=dict(os.environ, CODEX_CLI_PATH=self.config['cli'], CODEX_HOME=str(self.home),
                                         CODEX_SQLITE_HOME=str(self.home)))
        rows = [json.loads(line) for line in result.stdout.splitlines()]
        self.assertEqual(len(rows),5)
        native = _Native()
        handle = native.open(rows[-1]['pid'],terminate=True)
        self.addCleanup(native.close,handle)
        self.assertEqual(native.identity(handle), {k:v for k,v in rows[-1].items() if k!='parent'})
        def cleanup():
            if native.alive(handle):
                native.terminate(handle)
                native.kernel.WaitForSingleObject(handle,3000)
        self.addCleanup(cleanup)
        generation=str(uuid.uuid4())
        record=dict(zip(('app','host','dispatcher','adapter','runtime'),rows))
        record.update(home=str(self.home), version=1, ready=True, cli=self.config['cli'],
                      transport='desktop-stdio', generation=generation, controlToken='a'*64,
                      socket=r'\\.\pipe\cmb-codex-desktop-'+generation)
        runtime._write(self.active,json.dumps(record))
        # No modifications to the actual per-user launch override.
        for name,value in (('launch_registered',True),
                           ('takeover_state',{'installedEnvironment':self.config['cli'],'enabled':True})):
            guard = patch.object(runtime,name,return_value=value)
            guard.start()
            self.addCleanup(guard.stop)
        return record

    def test_legacy_orphan_requires_confirmation_and_exactly_one_retirement(self):
        record=self.orphan()
        state,expected=recovery.inspect(self.home)
        self.assertEqual(state,'orphan')
        with runtime.exclusive_lock(self.home,'runtime'), self.assertRaisesRegex(recovery.RecoveryBlocked,'CDX-ORPHAN'):
            recovery.reconcile(self.home,self.config)
        self.assertEqual(runtime._read(self.active),record)
        self.assertFalse(recovery._absent(record['runtime']))
        service=controller(self.home)
        token=service._status()['confirmation']
        action=dict(action='reclaimDesktopRuntime',confirmation=token,confirmed=True,tasksConfirmed=True)
        self.assertEqual(service.control(action),{'state':'closed'})
        self.assertTrue(recovery._absent(record['runtime']))
        self.assertFalse(self.active.exists())
        self.assertEqual(service.control(action),{'state':'changed'})
        self.assertEqual(runtime._read(self.root/'retirement.json')['state'],'closed')

    def test_block_when_task_child_exists(self):
        from bridge.platforms.windows import runtime_child
        record=self.orphan(children=True)
        self.eventually(lambda: bool(runtime_child.child_processes(record['runtime']['pid'])),3)
        self.eventually(lambda: recovery.inspect(self.home)[0]=='children',3)
        self.assertNotIn('confirmation',controller(self.home)._status())
        self.assertFalse(recovery._absent(record['runtime']))

    def test_inconsistent_or_replaced_generation_does_not_terminate(self):
        record=self.orphan()
        state,expected=recovery.inspect(self.home)
        self.assertEqual(state,'orphan')
        for key in ('parent','image','session','created'):
            now=copy.deepcopy(record)
            now['runtime'][key]=('other.exe' if key=='image' else record['runtime'][key]+1)
            runtime._write(self.active,json.dumps(now))
            with self.assertRaises(recovery.RecoveryBlocked):
                recovery.reclaim(self.home,expected,lambda:None)
            self.assertFalse(recovery._absent(record['runtime']))
        runtime._write(self.active,json.dumps(record))
        def change():
            runtime._write(self.active,json.dumps(dict(record, ready=False)))
        with self.assertRaises(recovery.RecoveryBlocked):
            recovery.reclaim(self.home,expected,change)
        self.assertFalse(recovery._absent(record['runtime']))
        self.assertFalse(runtime._read(self.active)['ready'])

    def test_new_child_during_final_checkpoint_blocks_retirement(self):
        record = self.orphan()
        _, expected = recovery.inspect(self.home)
        checks = Mock()
        with patch.object(recovery, '_task_children', side_effect=lambda _: checks.call_count >= 2):
            with self.assertRaisesRegex(recovery.RecoveryBlocked, 'CDX-CHILDREN'):
                recovery.reclaim(self.home, expected, checks)
        self.assertFalse((self.root / 'retirement.json').exists())
        self.assertFalse(recovery._absent(record['runtime']))

    def test_existing_invalid_receipt_does_not_allow_a_second_attempt(self):
        record = self.orphan()
        receipt = {'version': 1, 'generation': record['generation'], 'state': 'requested'}
        for value in (None, [], {}, dict(receipt, version=True), dict(receipt, generation='broken'),
                      dict(receipt, state='missing'), dict(receipt, extra=1)):
            runtime._write(self.root / 'retirement.json', json.dumps(value))
            self.assertEqual(recovery.inspect(self.home), ('unverified', None))
            self.assertNotIn('confirmation', controller(self.home)._status())
        self.assertFalse(recovery._absent(record['runtime']))

    def test_unconfirmed_operation_is_persisted_and_never_replayed(self):
        from bridge.platforms.windows.force_exit import _Native
        record=self.orphan()
        state,expected=recovery.inspect(self.home)
        self.assertEqual(state,'orphan')
        with patch.object(_Native,'terminate',side_effect=OSError('receipt lost')) as end:
            with self.assertRaises(OSError):
                recovery.reclaim(self.home,expected,lambda:None)
            self.assertEqual(recovery.inspect(self.home),('unknown',None))
            with self.assertRaises(recovery.RecoveryBlocked):
                recovery.reclaim(self.home,expected,lambda:None)
            end.assert_called_once()
        self.assertEqual(runtime._read(self.active),record)
        self.assertFalse(recovery._absent(record['runtime']))
