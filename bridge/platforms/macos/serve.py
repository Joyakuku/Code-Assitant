"""Darwin Unix stream peer identity for the open-source tailscaled daemon."""
import ctypes
import socket

CONTROL_SOCKET = '/var/run/tailscaled.socket'
_SOL_LOCAL = 0
_LOCAL_PEERPID = 2


def credentials(sock):
    getpeereid = ctypes.CDLL(None, use_errno=True).getpeereid
    getpeereid.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_uint), ctypes.POINTER(ctypes.c_uint)]
    getpeereid.restype = ctypes.c_int
    uid, gid = ctypes.c_uint(), ctypes.c_uint()
    if getpeereid(sock.fileno(), ctypes.byref(uid), ctypes.byref(gid)):
        raise OSError(ctypes.get_errno(), '无法读取 Unix 对端凭据')
    pid = sock.getsockopt(_SOL_LOCAL, _LOCAL_PEERPID)
    if pid <= 0:
        raise PermissionError('无法读取 Unix 对端进程')
    return pid, uid.value, gid.value
