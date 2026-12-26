"""Identify the Windows Tailscale Serve worker without trusting HTTP headers."""
import ctypes
from ctypes import wintypes
from functools import lru_cache
import socket
import struct
import time

# Tailscale's LocalAPI is served by the worker, not the SCM supervisor.
_CONTROL_PIPE = r'\\.\pipe\ProtectedPrefix\Administrators\Tailscale\tailscaled'
_TCP_TABLE_OWNER_PID_CONNECTIONS = 4
_ESTABLISHED = 5
_ROW = struct.Struct('<I4s2s2x4s2s2xI')  # MIB_TCPROW_OWNER_PID, ports in network order


@lru_cache(maxsize=1)
def _tcp_query():
    # The function pointer is immutable. Every connection still reads a
    # fresh table and opens its own live system-service pipe.
    query = ctypes.WinDLL('iphlpapi').GetExtendedTcpTable
    query.argtypes = [ctypes.c_void_p, ctypes.POINTER(wintypes.DWORD), wintypes.BOOL,
                      wintypes.ULONG, ctypes.c_int, wintypes.ULONG]
    query.restype = wintypes.DWORD
    return query


def _tcp_table():
    query = _tcp_query()
    capacity = 32 * 1024
    maximum = 16 * 1024 * 1024
    for _ in range(4):
        # Avoid querying the whole TCP table twice for ordinary workloads.
        # Allocation is request-local. Never share port, PID or service data.
        buf = ctypes.create_string_buffer(capacity)
        size = wintypes.DWORD(capacity)
        result = query(buf, ctypes.byref(size), False, socket.AF_INET, _TCP_TABLE_OWNER_PID_CONNECTIONS, 0)
        if result == 0 and 4 <= size.value <= capacity:
            return memoryview(buf).cast('B')[:size.value]
        if result != 122 or not capacity < size.value <= maximum:  # ERROR_INSUFFICIENT_BUFFER
            raise OSError('无法读取 Windows TCP 连接表')
        capacity = min(maximum, size.value + 4096)
    raise OSError('Windows TCP 连接表持续变化')


def _owner(table, client, server):
    # The accepted socket belongs to the gateway. Look up the opposite direction.
    if len(table) < 4:
        raise PermissionError('TCP 连接表缺失')
    count, = struct.unpack_from('<I', table)
    if count > (len(table) - 4) // _ROW.size:
        raise PermissionError('TCP 连接表不完整')
    target = (socket.inet_aton(client[0]), struct.pack('!H', client[1]),
              socket.inet_aton(server[0]), struct.pack('!H', server[1]))
    match = None
    for state, local, port, remote, destination, pid in _ROW.iter_unpack(table[4:4 + count * _ROW.size]):
        if (local, port, remote, destination) == target:
            if state != _ESTABLISHED or not pid or match is not None:
                raise PermissionError('无法唯一确认 TCP 连接')
            match = pid
    if match is None:
        raise PermissionError('未找到 TCP 对端')
    return match


def _control():
    import _winapi
    from multiprocessing.connection import PipeConnection

    deadline = time.monotonic() + 2
    while True:
        try:
            # SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION, no impersonation.
            handle = _winapi.CreateFile(_CONTROL_PIPE, _winapi.GENERIC_READ | _winapi.GENERIC_WRITE,
                                        0, 0, _winapi.OPEN_EXISTING,
                                        _winapi.FILE_FLAG_OVERLAPPED | 0x00110000, 0)
            return PipeConnection(handle)
        except OSError as exc:
            if exc.winerror != _winapi.ERROR_PIPE_BUSY or time.monotonic() >= deadline:
                raise
            _winapi.WaitNamedPipe(_CONTROL_PIPE, max(1, int((deadline - time.monotonic()) * 1000)))


def _service_pid(pipe):
    from .zcode_pipe import peer_pid

    session = wintypes.ULONG()
    query = ctypes.WinDLL('kernel32').GetNamedPipeServerSessionId
    query.argtypes = [wintypes.HANDLE, ctypes.POINTER(wintypes.ULONG)]
    query.restype = wintypes.BOOL
    if not query(pipe.fileno(), ctypes.byref(session)) or session.value != 0:
        raise PermissionError('需要系统 Tailscale 服务')
    return peer_pid(pipe, server=False)


def check_service():
    try:
        with _control() as pipe:
            _service_pid(pipe)
    except OSError as exc:
        raise ValueError('无法核验系统 Tailscale 服务，请检查 Get-Service Tailscale 和客户端版本') from exc


def verify_proxy(connection):
    if connection.family != socket.AF_INET:
        raise PermissionError('需要 Windows 本机 Serve 连接')
    client, server = connection.getpeername(), connection.getsockname()
    if client[0] != '127.0.0.1' or server[0] != '127.0.0.1':
        raise PermissionError('仅允许本机 Serve')
    with _control() as pipe:
        pid = _service_pid(pipe)
        if not pid or _owner(_tcp_table(), client, server) != pid or not pipe_alive(pipe):
            raise PermissionError('无法确认 Tailscale Serve 进程')


def pipe_alive(pipe):
    import _winapi
    # A disconnected pipe may still retain the previous server PID.
    _winapi.PeekNamedPipe(pipe.fileno(), 0)
    return True
