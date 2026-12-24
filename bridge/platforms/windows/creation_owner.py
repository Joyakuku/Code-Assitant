"""Windows creation defaults for the dedicated gateway, tray and updater processes."""
import ctypes
from ctypes import wintypes


_TOKEN_QUERY = 0x0008
_TOKEN_ADJUST_DEFAULT = 0x0080
_TOKEN_USER = 1
_TOKEN_OWNER = 4


def _sid_buffer(api, token, kind):
    # TOKEN_USER and TOKEN_OWNER both begin with a pointer into this buffer.
    size = wintypes.DWORD()
    api.GetTokenInformation(token, kind, None, 0, ctypes.byref(size))
    if not size.value:
        raise ctypes.WinError(ctypes.get_last_error())
    buffer = ctypes.create_string_buffer(size.value)
    if not api.GetTokenInformation(token, kind, buffer, size, ctypes.byref(size)):
        raise ctypes.WinError(ctypes.get_last_error())
    return buffer


def _ensure_owner(api, kernel):
    token = wintypes.HANDLE()
    process = kernel.GetCurrentProcess()
    if not api.OpenProcessToken(process, _TOKEN_QUERY, ctypes.byref(token)):
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        user = _sid_buffer(api, token, _TOKEN_USER)
        sid = ctypes.c_void_p.from_buffer(user)

        def matches():
            owner = _sid_buffer(api, token, _TOKEN_OWNER)
            return api.EqualSid(sid, ctypes.c_void_p.from_buffer(owner))

        if matches():
            return
        # Elevated tokens may default to Administrators. Python 3.13 mkdir(0700)
        # grants OWNER RIGHTS, so a later filtered login cannot use those paths.
        change = wintypes.HANDLE()
        if not api.OpenProcessToken(process, _TOKEN_ADJUST_DEFAULT, ctypes.byref(change)):
            raise ctypes.WinError(ctypes.get_last_error())
        try:
            if not api.SetTokenInformation(change, _TOKEN_OWNER, ctypes.byref(sid), ctypes.sizeof(sid)):
                raise ctypes.WinError(ctypes.get_last_error())
        finally:
            kernel.CloseHandle(change)
        if not matches():
            raise ValueError('无法确认网关新建文件的所有者，请用普通用户权限启动。')
    finally:
        kernel.CloseHandle(token)


def ensure_user_owner():
    """Call before writes in a standalone entry point. Never edit existing ACLs."""
    api = ctypes.WinDLL('advapi32', use_last_error=True)
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    kernel.GetCurrentProcess.restype = wintypes.HANDLE
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    api.OpenProcessToken.argtypes = [wintypes.HANDLE, wintypes.DWORD, ctypes.POINTER(wintypes.HANDLE)]
    api.GetTokenInformation.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p,
                                        wintypes.DWORD, ctypes.POINTER(wintypes.DWORD)]
    api.SetTokenInformation.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
    api.EqualSid.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    try:
        _ensure_owner(api, kernel)
    except OSError as exc:
        raise ValueError('无法设置网关新建文件的所有者，请用普通用户权限启动。') from exc
