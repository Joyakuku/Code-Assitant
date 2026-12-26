"""Windows shared Desktop recovery. Inspection never releases a writer.

Serialisation is the same runtime lock held by the Desktop adapter.  A dead
adapter by itself is not evidence of an exited writer.  Only the local control
worker can confirm retirement of a legacy process, once, for one observation.
"""
from __future__ import annotations

import contextlib
import hmac
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

from . import desktop_runtime as runtime


_GENERATION = re.compile('[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}')


class RecoveryBlocked(ValueError):
    """The original record must remain authoritative until the next check."""


def _block(code):
    messages = {
        'busy': '桌面接入仍在使用，请等原应用退出后重试',
        'draining': '原桌面进程正在退出，请稍后检查',
        'unverified': '无法核对原共享运行时的身份，已保留原记录。请打开网关查看 Codex 详情',
        'incomplete': '原共享运行时启动结果待核对，已保留原记录。请打开网关查看 Codex 详情',
        'children': '原共享运行时仍有工作进程，请等任务结束后检查',
        'orphan': '原桌面应用已退出，但共享运行时仍在运行。请在网关的 Codex 详情中检查并回收',
        'unknown': '回收结果待核实，已保留原记录。请在网关检查 Codex 状态，不会重复结束进程',
        'changed': '桌面接入已变化，请重新检查',
    }
    raise RecoveryBlocked(messages[code] + ' [CDX-' + code.upper() + ']')


def _identity(row):
    return (isinstance(row, dict) and type(row.get('pid')) is int and 0 < row['pid'] <= 0xffffffff
            and type(row.get('created')) is int and 116444736000000000 < row['created'] < 2 ** 64
            and type(row.get('session')) is int and row['session'] > 0
            and type(row.get('parent')) is int and 0 <= row['parent'] <= 0xffffffff
            and isinstance(row.get('image'), str) and Path(row['image']).is_absolute())


def _absent(row):
    from bridge.platforms.windows.codex_daemon_env import recorded_process_absent
    if not _identity(row):
        _block('unverified')
    return recorded_process_absent(row['pid'], {'processStartTime': str(row['created'])})


def _record(home, config, record):
    if not isinstance(record, dict) or not record.get('runtime'):
        _block('incomplete')
    if (not isinstance(config, dict) or record.get('version') != runtime.VERSION or
            config.get('version') != runtime.VERSION or type(record.get('ready')) is not bool or
            config.get('home') != str(Path(home).resolve()) or record.get('home') != config['home'] or
            record.get('cli') != config['cli'] or not isinstance(config['cli'], str) or
            not Path(config['cli']).is_absolute() or 'supervisor' in record):
        _block('unverified')
    generation = record.get('generation')
    if not isinstance(generation, str) or not _GENERATION.fullmatch(generation):
        _block('unverified')
    if record.get('transport') == 'desktop-stdio':
        if (record.get('socket') != r'\\.\pipe\cmb-codex-desktop-' + generation or
                not isinstance(record.get('controlToken'), str) or
                not re.fullmatch('[a-f0-9]{64}', record['controlToken'])):
            _block('unverified')
    elif ('transport' in record or 'host' in record or 'socket' in record or 'controlToken' in record):
        _block('unverified')
    roles = [record.get('app')]
    roles.extend(record[k] for k in ('host', 'dispatcher') if k in record)
    roles.extend([record.get('adapter'), record.get('runtime')])
    if (not all(map(_identity, roles)) or len({row['pid'] for row in roles}) != len(roles) or
            any(r['session'] != roles[0]['session'] for r in roles) or
            any(p['pid'] != c['parent'] or p['created'] > c['created'] for p, c in zip(roles, roles[1:])) or
            roles[0]['image'] != config['application'] or
            record.get('host', roles[0])['image'] != config['application'] or
            roles[-1]['image'] != os.path.normcase(str(Path(config['cli']).resolve()))):
        _block('unverified')
    return roles


def _private(path):
    try:
        value = runtime._read(path)
        if not isinstance(value, dict):
            _block('unverified')
        return value
    except FileNotFoundError:
        if path.is_symlink():
            _block('unverified')
        return None


def _unchanged(home, config, record):
    if (runtime.settings(home) != config or runtime.takeover_disabled(home) or
            runtime._read(runtime.directory(home) / 'active.json') != record):
        _block('changed')


def _receipt(home, record):
    value = _private(runtime.directory(home) / 'retirement.json')
    if value is None:
        return False
    if (set(value) != {'version', 'generation', 'state'} or
            type(value['version']) is not int or value['version'] != 1 or
            not isinstance(value['generation'], str) or not _GENERATION.fullmatch(value['generation']) or
            value['state'] not in ('requested', 'closed')):
        _block('unverified')
    return value['generation'] == record['generation']


def _task_children(target):
    from bridge.platforms.windows import runtime_child
    # A console host is not a task. Do not infer this from a basename alone.
    conhost = os.path.normcase(str((Path(os.environ['SystemRoot']) / 'System32/conhost.exe').resolve()))
    for pid in runtime_child.child_processes(target['pid']):
        child = runtime.process_identity(pid)
        if (child['image'] != conhost or child['parent'] != target['pid'] or
                child['session'] != target['session'] or child['created'] < target['created'] or
                runtime_child.child_processes(pid)):
            return True
    return False


def _prove_orphan(home, config, record):
    """Check live identity, private registration, native role and child inventory."""
    from bridge.platforms.windows import codex_daemon_env, zcode_pipe
    rows = _record(home, config, record)
    target = rows[-1]
    if (not all(_absent(item) for item in rows[:-1]) or _absent(target) or
            runtime.process_identity(target['pid']) != target):
        _block('changed')
    if not runtime.launch_registered(home):
        _block('unverified')
    runtime.require_adapter_image(config, record['adapter'])
    if 'dispatcher' in record:
        dispatcher = runtime.takeover_state(home).get('installedEnvironment')
        if not dispatcher or os.path.normcase(str(Path(dispatcher).resolve())) != record['dispatcher']['image']:
            _block('unverified')
    args = zcode_pipe.process_args(target['pid'])
    if (not args or not Path(args[0]).is_absolute() or Path(args[0]).resolve() != Path(config['cli']) or
            runtime.server_arguments(args[1:], Path('unused')) is None):
        _block('unverified')
    values, _ = codex_daemon_env.read_process_environment(
        target['pid'], {'processStartTime': str(target['created'])}, config['cli'],
        {'CODEX_HOME', 'CODEX_SQLITE_HOME', 'CODEX_CLI_PATH'})
    for key, expected in (('CODEX_HOME', home), ('CODEX_SQLITE_HOME', home), ('CODEX_CLI_PATH', config['cli'])):
        if key == 'CODEX_SQLITE_HOME' and not values.get(key):
            continue
        path = Path(values.get(key) or '')
        if not path.is_absolute() or path.resolve() != Path(expected).resolve():
            _block('unverified')
    if _task_children(target):
        return 'children'
    _unchanged(home, config, record)
    return 'orphan'


def _inspect(home, config, record):
    if record is None:
        return 'empty'
    if isinstance(record, dict) and not record.get('runtime'):
        return 'incomplete'
    rows = _record(home, config, record)
    if _absent(rows[-1]):
        return 'exited' if _absent(record['adapter']) else 'draining'
    if not _absent(record['adapter']):
        try:
            runtime.verify_record(record)
        except (OSError, ValueError):
            return 'draining'
        return 'active' if record['ready'] else 'starting'
    if any(not _absent(row) for row in rows[:-2]):
        return 'draining'
    if _receipt(home, record):
        return 'unknown'
    return _prove_orphan(home, config, record)


def inspect(home):
    """Return a fixed classification; never return a private record to a caller."""
    try:
        if sys.platform != 'win32' or runtime.takeover_disabled(home):
            return 'disabled', None
        config = runtime.settings(home)
        if config is None:
            return 'unconfigured', None
        record = _private(runtime.directory(home) / 'active.json')
        state = _inspect(home, config, record)
        if state == 'orphan':
            return state, runtime._registration_digest([config, record])
        return state, None
    except (OSError, ValueError, RuntimeError, TypeError, KeyError, AttributeError):
        return 'unverified', None


def _retire(home, config, record):
    """Called under the writer lock; only exact, proven-dead records may leave."""
    if not _absent(record['runtime']) or not _absent(record['adapter']):
        _block('busy')
    _unchanged(home, config, record)
    (runtime.directory(home) / 'active.json').unlink()


def reconcile(home, config, *, wait=0):
    """Admit the next writer or fail closed. Never signals an existing process."""
    if sys.platform != 'win32':
        raise ValueError('仅 Windows 桌面接入使用此核验')
    try:
        active = runtime.directory(home) / 'active.json'
        record = _private(active)
        if record is None:
            return
        _record(home, config, record)
        until = time.monotonic() + wait
        while not _absent(record['runtime']) and time.monotonic() < until:
            time.sleep(.1)
        if _absent(record['runtime']):
            _retire(home, config, record)
            return
        state = _inspect(home, config, record)
        if state == 'exited':
            _retire(home, config, record)
            return
        _block(state if state in ('children', 'orphan', 'unknown', 'draining') else 'busy')
    except RecoveryBlocked:
        raise
    except (OSError, TypeError, KeyError, ValueError, RuntimeError, AttributeError) as exc:
        raise RecoveryBlocked('原共享运行时归属无法核验，已保留原记录 [CDX-UNVERIFIED]') from exc


def reclaim(home, expected, checkpoint):
    """Local confirmation only. Persist intent before one handle-bound dispatch."""
    from bridge.platforms.windows.runtime_child import verified_process
    if sys.platform != 'win32' or not isinstance(expected, str) or not expected:
        _block('changed')
    home = Path(home).resolve()
    with runtime.initialization_lock(home), runtime.exclusive_lock(home, 'runtime'):
        config = runtime.settings(home)
        root = runtime.directory(home)
        record = runtime._read(root / 'active.json')
        if (not hmac.compare_digest(expected, runtime._registration_digest([config, record])) or
                _inspect(home, config, record) != 'orphan'):
            _block('changed')
        marker = root / 'retirement.json'
        receipt = {'version': 1, 'generation': record['generation'], 'state': 'requested'}
        with verified_process(record['runtime']) as finish:
            def dispatch():
                checkpoint()
                if _prove_orphan(home, config, record) != 'orphan' or _receipt(home, record):
                    _block('changed')
                checkpoint()
                _unchanged(home, config, record)
                # A task can start while the account/status check is in flight.
                if _task_children(record['runtime']):
                    _block('children')
                runtime._write(marker, json.dumps(receipt))
            finish(dispatch, timeout=5)
        _retire(home, config, record)
        runtime._write(marker, json.dumps(dict(receipt, state='closed')))


@contextlib.contextmanager
def _startup_commit(config, record):
    """Order each short admission step against release_takeover()."""
    home = Path(config['home'])
    _record(home, config, record)
    if record['adapter']['pid'] != os.getpid():
        _block('changed')
    # The adapter already holds runtime. Follow the registration lock order,
    # never acquiring initialize or waiting on Desktop I/O inside this lock.
    with runtime.exclusive_lock(home, 'ordinary-launch', timeout=2):
        runtime.verify_record(record)
        _unchanged(home, config, record)
        yield runtime.directory(home) / 'active.json'


def resume(child, config, record):
    """A suspended writer may run only after its complete identity is durable."""
    if not hasattr(child, 'close_job'):
        return
    with _startup_commit(config, record):
        if record['ready'] or record['runtime']['pid'] != child.pid:
            _block('changed')
        child.resume()
        child.desktop_started = True


def publish_ready(config, record):
    """A native handshake cannot restore a withdrawn or replaced registration."""
    with _startup_commit(config, record) as active:
        runtime._write(active, json.dumps(dict(record, ready=True)))
        record['ready'] = True


def wait_for_stop(stopped, child, record):
    """Watch the actual Desktop even if another process inherited a stdio handle."""
    if not hasattr(child, 'close_job'):
        stopped.wait()
        return
    roles = [record[k] for k in ('app', 'host', 'dispatcher') if k in record]
    while not stopped.wait(1):
        # A failed process query is inconclusive. Only positive evidence of
        # an exit, or a closed pipe, may initiate draining a healthy writer.
        with contextlib.suppress(OSError):
            if child.poll() is not None:
                stopped.set()
                return
        for row in roles:
            with contextlib.suppress(OSError):
                if _absent(row):
                    stopped.set()
                    return


_BUSY_GRACE = 25
_IDLE_GRACE = 4


def close_child(child, active, record, *, busy=True, router=None, disconnect=None):
    """Give EOF and the runtime one shared deadline, even with a blocked write."""
    import threading
    if not hasattr(child, 'close_job'):
        if router is not None:
            router.close()
        if disconnect is not None:
            disconnect()
        return
    eof = threading.Event()
    worker = None

    def drain():
        nonlocal busy
        try:
            if router is not None:
                busy = router.close()
            with contextlib.suppress(OSError):
                child.stdin.close()
            eof.set()
        finally:
            if disconnect is not None:
                disconnect()

    try:
        if router is None:
            drain()
            grace = _BUSY_GRACE if busy else _IDLE_GRACE
        else:
            # A sender can hold router.lock indefinitely inside WriteFile.
            # Stop admission now. An unresolved write gets the full busy grace
            # but the owner of the private job never waits on the pipe itself.
            router.stop_accepting()
            deadline = time.monotonic() + _BUSY_GRACE
            worker = threading.Thread(target=drain, name='desktop-runtime-drain', daemon=True)
            worker.start()
            eof.wait(_BUSY_GRACE)
            grace = min(_BUSY_GRACE if busy else _IDLE_GRACE, max(0, deadline - time.monotonic()))
        if getattr(child, 'desktop_started', False):
            try:
                child.wait(timeout=grace)
            except subprocess.TimeoutExpired:
                pass  # Release only the job atomically bound at creation.
    finally:
        child.close_job()
    try:
        child.wait(timeout=5)
    except subprocess.TimeoutExpired:
        print('运行时退出尚未确认，保留原接入记录 [CDX-UNKNOWN]', file=sys.stderr)
        return
    if worker is not None:
        worker.join(timeout=1)
    if eof.is_set() and child.returncode is not None and _private(active) == record:
        active.unlink()
