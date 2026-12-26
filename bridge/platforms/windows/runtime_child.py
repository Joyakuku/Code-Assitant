"""Launch a Windows stdio runtime as the only member of a private job.

The owner publishes the suspended process identity before calling resume().
An abrupt owner exit closes the job. No process is ever adopted by PID.
"""
import ctypes as C
from ctypes import wintypes as W
from contextlib import ExitStack, contextmanager
from functools import lru_cache
import math
import os
import subprocess
import sys
import threading

if sys.platform == 'win32':
    import _winapi
    import msvcrt


_JOB_LIST = 0x0002000D
_HANDLE_LIST = 0x00020002
_KILL_ON_JOB_CLOSE = 0x2000
_SILENT_BREAKAWAY_OK = 0x1000
_CREATE_SUSPENDED = 0x00000004
_CREATE_UNICODE_ENVIRONMENT = 0x00000400
_EXTENDED_STARTUPINFO_PRESENT = 0x00080000
_ERROR_NO_MORE_FILES = 18


@lru_cache(maxsize=1)
def _kernel():
    from .terminal import api, PROCESSENTRY32W
    k = api()
    k.CreateToolhelp32Snapshot.argtypes = [W.DWORD, W.DWORD]
    k.CreateToolhelp32Snapshot.restype = W.HANDLE
    for name in ('Process32FirstW', 'Process32NextW'):
        function = getattr(k, name)
        function.argtypes = [W.HANDLE, C.POINTER(PROCESSENTRY32W)]
        function.restype = W.BOOL
    return k


def _checked(value):
    if not value:
        raise C.WinError(C.get_last_error())
    return value


def child_processes(pid):
    """One complete Toolhelp snapshot. A failed enumeration never proves idle."""
    from .terminal import PROCESSENTRY32W
    if type(pid) is not int or not 0 < pid <= 0xffffffff:
        raise ValueError('Invalid process ID')
    k = _kernel()
    snapshot = k.CreateToolhelp32Snapshot(2, 0)  # TH32CS_SNAPPROCESS
    if not snapshot or snapshot == _winapi.INVALID_HANDLE_VALUE:
        raise C.WinError(C.get_last_error())
    try:
        row = PROCESSENTRY32W()
        row.dwSize = C.sizeof(row)
        _checked(k.Process32FirstW(snapshot, C.byref(row)))
        children = []
        while True:
            if row.th32ParentProcessID == pid:
                children.append(row.th32ProcessID)
            if not k.Process32NextW(snapshot, C.byref(row)):
                if C.get_last_error() != _ERROR_NO_MORE_FILES:
                    raise C.WinError(C.get_last_error())
                return children
    finally:
        _winapi.CloseHandle(snapshot)


def _environment(env):
    if env is None:
        return None
    values = []
    for key, value in sorted(env.items(), key=lambda pair: pair[0].upper()):
        if not key or '=' in key[1:] or '\0' in key or '\0' in value:
            raise ValueError('Invalid environment variable')
        values.append(key + '=' + value)
    # create_unicode_buffer supplies the second terminator, even for an empty block.
    return C.create_unicode_buffer('\0'.join(values) + '\0')


def _pipe(owned, temporary, *, child_reads):
    read, write = os.pipe()
    child, parent = (read, write) if child_reads else (write, read)
    temporary.callback(os.close, child)
    stream = owned.enter_context(os.fdopen(parent, 'wb' if child_reads else 'rb', buffering=0))
    handle = msvcrt.get_osfhandle(child)
    os.set_handle_inheritable(handle, True)
    return stream, handle


def _stderr(temporary):
    # Do not change inheritability on the adapter's own error stream.
    source = _winapi.GetStdHandle(_winapi.STD_ERROR_HANDLE)
    if source in (None, 0, _winapi.INVALID_HANDLE_VALUE):
        sink = temporary.enter_context(open(os.devnull, 'wb', buffering=0))
        source = msvcrt.get_osfhandle(sink.fileno())
    own = _winapi.GetCurrentProcess()
    duplicate = _winapi.DuplicateHandle(own, source, own, 0, True, _winapi.DUPLICATE_SAME_ACCESS)
    temporary.callback(_winapi.CloseHandle, duplicate)
    return duplicate


class _RuntimeChild:
    def __init__(self, args, info, job, stdin, stdout):
        self.args = args
        self.pid = info.dwProcessId
        self.stdin, self.stdout = stdin, stdout
        self.returncode = None
        self._process = subprocess.Handle(info.hProcess)
        self._thread = subprocess.Handle(info.hThread)
        self._job = job
        self._lock = threading.Lock()

    def resume(self):
        with self._lock:
            if self._thread.closed:
                raise RuntimeError('Runtime is no longer suspended')
            try:
                previous = _kernel().ResumeThread(self._thread)
                if previous == 0xffffffff:
                    raise C.WinError(C.get_last_error())
                if previous != 1:
                    raise RuntimeError('Unexpected runtime suspension count')
            except BaseException:
                self._job.Close()
                raise
            finally:
                self._thread.Close()

    def close_job(self):
        """Release only this runtime's containment. Retain its wait handle."""
        with self._lock:
            self._job.Close()
            self._thread.Close()

    def wait(self, timeout=None):
        # Keep a strong reference while waiting; close_job must remain callable
        # from another thread, including while a caller waits indefinitely.
        with self._lock:
            if self.returncode is not None:
                return self.returncode
            process = self._process
        millis = _winapi.INFINITE if timeout is None else min(0xfffffffe, max(0, math.ceil(timeout * 1000)))
        if _winapi.WaitForSingleObject(process, millis) == _winapi.WAIT_TIMEOUT:
            raise subprocess.TimeoutExpired(self.args, timeout)
        with self._lock:
            self.returncode = _winapi.GetExitCodeProcess(process)
            self._process = None
            return self.returncode

    def poll(self):
        try:
            return self.wait(0)
        except subprocess.TimeoutExpired:
            return None


def spawn(cli, arguments, env):
    """Atomically attach a suspended runtime to an unnamed, non-inheritable job."""
    from .terminal import JOB_EXTENDED_LIMITS, STARTUPINFOEX, PROCESS_INFORMATION
    args = [os.fsdecode(arg) for arg in (cli, *arguments)]
    if not os.path.isabs(args[0]) or any('\0' in arg for arg in args):
        raise ValueError('Invalid runtime command')
    command = C.create_unicode_buffer(subprocess.list2cmdline(args))
    environment = _environment(env)
    k = _kernel()
    with ExitStack() as owned, ExitStack() as temporary:
        job = subprocess.Handle(_checked(k.CreateJobObjectW(None, None)))
        owned.callback(job.Close)
        limits = JOB_EXTENDED_LIMITS()
        limits.basic.flags = _KILL_ON_JOB_CLOSE | _SILENT_BREAKAWAY_OK
        _checked(k.SetInformationJobObject(job, 9, C.byref(limits), C.sizeof(limits)))

        startup = STARTUPINFOEX()
        standard = startup.StartupInfo
        standard.cb = C.sizeof(startup)
        standard.dwFlags = _winapi.STARTF_USESTDHANDLES
        stdin, standard.hStdInput = _pipe(owned, temporary, child_reads=True)
        stdout, standard.hStdOutput = _pipe(owned, temporary, child_reads=False)
        standard.hStdError = _stderr(temporary)
        jobs = (W.HANDLE * 1)(job)
        handles = (W.HANDLE * 3)(standard.hStdInput, standard.hStdOutput, standard.hStdError)

        size = C.c_size_t()
        k.InitializeProcThreadAttributeList(None, 2, 0, C.byref(size))
        _checked(size.value)
        attributes = C.create_string_buffer(size.value)
        _checked(k.InitializeProcThreadAttributeList(attributes, 2, 0, C.byref(size)))
        temporary.callback(k.DeleteProcThreadAttributeList, attributes)
        # JOB_LIST is assigned by CreateProcess, not inherited. An adapter
        # crash between process creation and publication cannot strand a child.
        for key, values in ((_JOB_LIST, jobs), (_HANDLE_LIST, handles)):
            _checked(k.UpdateProcThreadAttribute(attributes, 0, key, values, C.sizeof(values), None, None))
        startup.lpAttributeList = C.cast(attributes, W.LPVOID)
        flags = (_CREATE_SUSPENDED | _CREATE_UNICODE_ENVIRONMENT | _EXTENDED_STARTUPINFO_PRESENT |
                 subprocess.CREATE_NO_WINDOW)
        info = PROCESS_INFORMATION()
        _checked(k.CreateProcessW(args[0], command, None, None, True, flags, environment, None,
                                  C.byref(startup), C.byref(info)))
        child = _RuntimeChild(args, info, job, stdin, stdout)
        owned.pop_all()
        return child


@contextmanager
def verified_process(identity):
    """Hold one same-user, same-session process through a single checked exit."""
    from .force_exit import _Native
    from . import zcode_pipe
    if (not isinstance(identity, dict) or set(identity) != {'pid', 'parent', 'session', 'created', 'image'}
            or any(type(identity[key]) is not int or not 0 < identity[key] <= 0xffffffff
                   for key in ('pid', 'parent', 'session'))
            or type(identity['created']) is not int or not 0 < identity['created'] < 2**64
            or not isinstance(identity['image'], str) or not os.path.isabs(identity['image'])):
        raise ValueError('无法核验运行时进程身份')
    original = dict(identity)
    expected = {key: value for key, value in original.items() if key != 'parent'}
    pid = original['pid']
    native = _Native()
    if pid in native.protected_pids:
        raise ValueError('不能结束网关或其启动进程')
    lock = threading.RLock()
    used = False
    handle = native.open(pid, terminate=True)

    def verify():
        if (not native.alive(handle) or native.identity(handle) != expected
                or zcode_pipe._identity(pid, parent=True) != original or not native.alive(handle)):
            raise ValueError('运行时身份或状态已变化')

    def finish(checkpoint, timeout=5):
        nonlocal used
        with lock:
            if used:
                raise ValueError('运行时退出核验已使用或过期')
            used = True
            if not math.isfinite(timeout) or not 0 <= timeout <= 0xfffffffe / 1000:
                raise ValueError('运行时退出超时参数无效')
            verify()
            if checkpoint() is False or not native.alive(handle):
                raise ValueError('运行时退出条件已变化')
            native.terminate(handle)
            if native.kernel.WaitForSingleObject(handle, math.ceil(timeout * 1000)) != 0:
                raise OSError('运行时退出结果尚未确认')

    try:
        verify()
        yield finish
    finally:
        with lock:
            used = True
            native.close(handle)
