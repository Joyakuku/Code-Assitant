"""Isolated releases only. No GitHub, live gateway, Tailscale or device required."""
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import socket
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch
import zipfile

from bridge.app.lifecycle import read_record, request_stop
from bridge.app.upgrade import Coordinator, validate_version, wait_until
from bridge.app.upgrade_gate import UpgradeGate
from bridge.features.releases import launcher, managed
from bridge.platforms.linux.gateway_service import UserService
from bridge.platforms.posix.gateway_serve import check_mapping
from bridge.platforms.windows.gateway_serve import require_paused

ROOT = Path(__file__).resolve().parents[1]
ORIGIN = 'https://work.example.ts.net'
SYNTHETIC = f'''import sys
from pathlib import Path
sys.path.insert(0, {str(ROOT)!r})
import run
from bridge.features.sessions.task_status import TaskMonitor
run.ROOT = Path(__file__).resolve().parent
run.local_origin = lambda: {ORIGIN!r}
TaskMonitor.snapshot = lambda self, server: dict(complete=True, running=0, waiting=0)
run.main()
'''


PAYLOAD = {
    'desktop.py': '# fixture',
    'bridge/api/httpd.py': '# fixture',
    'bridge/features/sessions/store.py': '# fixture',
    'scripts/gateway-resources.json': json.dumps(['desktop.py', 'bridge/features/sessions/store.py']),
}


def release(directory, tag, *, run=SYNTHETIC, extra=None, schema=1):
    path = directory / (tag + '.zip')
    with zipfile.ZipFile(path, 'w') as archive:
        for name in sorted(managed.REQUIRED | set(PAYLOAD)):
            data = PAYLOAD.get(name, '')
            if name == 'run.py':
                data = run
            if name == 'gateway-version.json':
                data = json.dumps({'tag': tag, 'dataSchema': schema})
            archive.writestr(name, data)
        if extra:
            archive.writestr(extra, 'file')
    return dict(path=path, tag=tag, sha256=hashlib.sha256(path.read_bytes()).hexdigest(), size=path.stat().st_size)


class Managed(unittest.TestCase):
    def setUp(self):
        # Keep Unix socket paths below the macOS sockaddr_un limit.
        tmp = tempfile.TemporaryDirectory(dir=ROOT / '.tmp', prefix='g')
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()

    def test_archive_rehash_and_revalidation_of_installed_files(self):
        item = release(self.root, 'v1.0.0')
        version = managed.stage(self.root, item)
        self.assertEqual(managed.stage(self.root, item), version)
        root = launcher.checked_root(self.root, version)
        (root / 'injected.py').write_text('raise SystemExit()', encoding='utf-8')
        with self.assertRaises(ValueError):
            launcher.checked_root(self.root, version)
        item['path'].write_bytes(b'damaged')
        with self.assertRaisesRegex(ValueError, '签名清单'):
            managed.stage(self.root, item)

    def test_archive_paths_and_reversible_schema(self):
        link = zipfile.ZipInfo('link')
        link.external_attr = stat.S_IFLNK << 16
        for name in ['../escape', '/run.py', 'C:/outside', 'test\\..\\xx', '.local/config',
                     'misc/CON.py', 'RUN.py', 'run.py.', link]:
            with self.subTest(name=name), self.assertRaises(ValueError):
                managed.stage(self.root, release(self.root, 'v1.0.0', extra=name))
        with self.assertRaisesRegex(ValueError, '格式'):
            managed.stage(self.root, release(self.root, 'v2.0.0', schema=2))
        self.assertFalse((self.root / 'escape').exists())

    def test_reboot_after_interruption_never_retries_unverified_candidate(self):
        old = managed.stage(self.root, release(self.root, 'v1.0.0'))
        new = managed.stage(self.root, release(self.root, 'v2.0.0'))
        state = dict(current=old, pending=dict(id='pending', expires=time.time() + 10, target=new))
        self.assertEqual(launcher.select(self.root, state)[1], 'pending')
        self.assertEqual(launcher.select(self.root, state), (launcher.checked_root(self.root, old), ''))
        with self.assertRaises(ValueError):
            validate_version(dict(current=new), old, rollback=False)
        with self.assertRaises(ValueError):
            validate_version(dict(current=new), old, rollback=True)
        validate_version(dict(current=new, previous=old), old, rollback=True)

    def test_stopped_bootstrap_refuses_occupied_port(self):
        (self.root / 'run.py').touch()
        manager = Coordinator(self.root / 'config.json')
        with socket.socket() as busy:
            busy.bind(('127.0.0.1', 0))
            busy.listen(1)
            with self.assertRaises(OSError):
                manager.stopped(self.root, '', [], ORIGIN, busy.getsockname()[1], None)
        self.assertFalse(manager.file.exists())

    def test_systemd_preserves_other_dropins_and_rejects_changed_pid(self):
        with patch.dict(os.environ, XDG_CONFIG_HOME=str(self.root)):
            service = UserService('bridge-private.service')
        with patch.object(service, 'command') as run:
            run.return_value = '123'
            with self.assertRaises(ValueError):
                service.check(124)
            data = service.override(Path(sys.executable), self.root / 'space 4% $here.py', 'migration')
            service.configure(data)
            self.assertNotIn('WorkingDirectory="', data)
            self.assertTrue('%%' in data and '$$' in data)
            self.assertNotIn('enable', str(run.call_args_list))
            with self.assertRaises(FileExistsError):
                service.configure('unrelated')
            service.restore(data)
            self.assertFalse(service.dropin.exists())
            with self.assertRaises(ValueError):
                UserService('../evil.service')

    @patch('subprocess.run')
    def test_serve_ownership_and_windows_pause(self, command):
        host = ORIGIN[8:] + ':443'
        mapping = {'Web': {host: {'Handlers': {'/': {'Proxy': 'unix:/fixture.sock'}}}}}
        command.return_value.stdout = json.dumps(mapping)
        check_mapping(ORIGIN, '/fixture.sock')
        with self.assertRaises(ValueError):
            check_mapping(ORIGIN, '/other.sock')
        with self.assertRaises(ValueError):
            require_paused()
        command.return_value.stdout = json.dumps({**mapping, 'AllowFunnel': {host: True}})
        with self.assertRaises(ValueError):
            check_mapping(ORIGIN, '/fixture.sock')
        command.return_value.stdout = '{}'
        require_paused()

    def test_migrate_legacy_without_control_or_management_files(self):
        self._exercise(stopped=True)

    def test_switch_rollback_and_actual_child_failure(self):
        self._exercise(stopped=False)

    def _exercise(self, stopped):
        config = self.root / 'd' / 'config.json'
        if os.name == 'nt':
            from bridge.platforms.windows.local_service import directory
            directory(config.parent, create=True)
        else:
            config.parent.mkdir(mode=0o700)
        manager = Coordinator(config)
        manager.base.mkdir()
        source = self.root / 'source'
        for name in PAYLOAD:
            (source / name).parent.mkdir(parents=True, exist_ok=True)
            (source / name).write_text(PAYLOAD[name])
        (source / 'run.py').write_text(SYNTHETIC, encoding='utf-8')
        (source / 'dirty').write_text('original changes')
        (config.parent / 'preserved').write_text('same user')
        home = self.root / 'home'
        home.mkdir()
        extra = []
        with socket.socket() as probe, socket.socket() as serve_probe:
            probe.bind(('127.0.0.1', 0))
            port = probe.getsockname()[1]
            if os.name == 'nt':
                serve_probe.bind(('127.0.0.1', 0))
                extra = ['--serve-port', str(serve_probe.getsockname()[1])]
        args = ['--config', str(config), '--port', str(port), '--codex-home', str(home),
                '--ipc-path', str(home / 'missing.sock'), '--codex-bin', str(home / 'missing'), *extra]
        procs = []
        start = manager._start

        def record_start(state):
            start(state)
            procs.append(manager.process)

        manager._start = record_start
        with patch('bridge.app.upgrade.check_mapping'), patch.object(manager, '_resume_windows'), \
                patch.dict(os.environ, HOME=str(home), INVOCATION_ID='', USERPROFILE=str(home)), \
                (self.root / 'start.log').open('wb') as log:
            initial = subprocess.Popen([sys.executable, '-B', str(source / 'run.py'), *args],
                                       stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT)
            procs.append(initial)
            try:
                wait_until(lambda: manager.record.exists() or initial.poll() is not None, 20, '启动超时')
                self.assertIsNone(initial.poll(), (self.root / 'start.log').read_text(errors='replace'))
                first = managed.stage(manager.base, release(self.root, 'v1.0.0'))
                second = managed.stage(manager.base, release(self.root, 'v1.1.0'))
                broken = managed.stage(manager.base, release(self.root, 'v1.2.0', run='raise SystemExit(12)'))
                info = manager.preflight({}, None)
                if stopped:
                    def stopped_source():
                        return manager.stopped(source, '', info['argv'], ORIGIN, port, info['servePort'])
                    with self.assertRaisesRegex(ValueError, '控制记录'):
                        stopped_source()
                    request_stop(manager.directory, timeout=15)
                    initial.wait(timeout=10)
                    with self.assertRaisesRegex(RuntimeError, '启动失败'):
                        manager.change({}, stopped_source(), broken)
                    self.assertFalse(manager.record.exists())
                    self.assertFalse(manager.file.exists())
                    info = stopped_source()
                instance = manager.change({}, info, first)
                self.assertEqual(manager.inspect()['instance'], instance)
                self.assertFalse(manager.inspect()['trial'])
                state = manager.state()
                if stopped:
                    self.assertEqual(state['current'], first)
                    self.assertFalse((source / 'manage.py').exists())
                    return
                with self.assertRaisesRegex(RuntimeError, '启动失败'):
                    manager.change(state, manager.preflight(state, None), broken)
                self.assertEqual(manager.state(), state)
                self.assertEqual(manager.inspect()['root'], str(launcher.checked_root(manager.base, first)))
                manager.change(state, manager.preflight(state, None), second)
                state = manager.state()
                manager.change(state, manager.preflight(state, None), first, rollback=True)
                self.assertEqual(manager.state()['current'], first)
                self.assertEqual((source / 'dirty').read_text(), 'original changes')
                self.assertEqual((config.parent / 'preserved').read_text(), 'same user')
            finally:
                if read_record(manager.record):
                    request_stop(manager.directory, timeout=15)
                for process in procs:
                    try:
                        process.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()


class UpgradeBarrier(unittest.TestCase):
    def setUp(self):
        self.server = Mock(instance_id='this', streams=None)
        self.server.desktop_sessions.assert_upgrade_idle = Mock()
        self.server.bridge.restart_impact.return_value = {}
        self.server.mobile_tasks.snapshot.return_value = dict(complete=True, running=0, waiting=0)

        @contextmanager
        def no_transfer():
            database = Mock()
            database.execute.return_value.fetchone.return_value = None
            yield database
        self.server.history_transfer.connect = no_transfer
        self.gate = UpgradeGate(self.server, {})
        self.payload = dict(action='upgrade-stop', instanceId='this', expires=time.time() + 8)

    def test_request_during_confirmation_and_task_appearing_late(self):
        self.assertEqual(self.gate.impact(), [])
        with self.gate.request('/api/release/download') as accepted:
            self.assertTrue(accepted)
            with self.assertRaises(ValueError):
                self.gate.control(self.payload)
        for value in [dict(complete=False), dict(complete=True, running=1), dict(complete=True, waiting=1)]:
            self.server.mobile_tasks.snapshot.return_value = value
            with self.assertRaises(ValueError):
                self.gate.control(self.payload)
            self.assertFalse(self.gate.draining)

    def test_mismatched_instance_and_expired_confirmation(self):
        for value in [dict(instanceId='other'), dict(expires=0)]:
            with self.assertRaises(ValueError):
                self.gate.control({**self.payload, **value})
        self.assertFalse(self.gate.draining)

    def test_subscription_does_not_block_but_new_operations_cannot_enter_drain(self):
        def snapshot(server):
            self.assertFalse(self.gate.acquire())
            return dict(complete=True)
        self.server.mobile_tasks.snapshot.side_effect = snapshot
        with self.gate.request('/api/updates') as accepted:
            self.assertTrue(accepted)
            self.gate.control(self.payload)
        self.assertFalse(self.gate.acquire())

    def test_trial_does_not_accept_mutations_until_activation(self):
        gate = UpgradeGate(self.server, {}, trial='a')
        self.assertFalse(gate.acquire())
        with self.assertRaises(ValueError):
            gate.control(dict(action='upgrade-activate', instanceId='this', trial='b'))
        gate.control(dict(action='upgrade-activate', instanceId='this', trial='a'))
        self.assertTrue(gate.acquire())
        gate.release()
