"""Wake a local reader on publication. Events carry no authority or payload."""
from contextlib import ExitStack, contextmanager
import ctypes
import math
import os
import select
import struct
import threading
import time


_EVENT = struct.Struct('iIII')
_CLOSE_WRITE, _MOVED_TO = 0x08, 0x80
_LOST = 0x400 | 0x800 | 0x4000 | 0x8000  # delete/move self, overflow, ignored
_DIRECTORY, _NOFOLLOW = 0x01000000, 0x02000000


def _watch(stack, paths):
    libc = ctypes.CDLL(None, use_errno=True)
    init, add = libc.inotify_init1, libc.inotify_add_watch
    init.argtypes = (ctypes.c_int,)
    add.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32)
    fd = init(os.O_NONBLOCK | os.O_CLOEXEC)
    if fd < 0:
        raise OSError(ctypes.get_errno(), 'inotify_init1')
    stack.callback(os.close, fd)
    watches = {}
    for path, match in paths:
        wd = add(fd, os.fsencode(path), _CLOSE_WRITE | _MOVED_TO | 0x400 | 0x800 | _DIRECTORY | _NOFOLLOW)
        if wd < 0 or wd in watches:
            raise OSError(ctypes.get_errno(), 'inotify_add_watch')
        watches[wd] = match
    return fd, watches


class _Wait:
    def __init__(self, stack, paths, fallback, cancellable):
        self.fd, self.watches = _watch(stack, paths)
        self.fallback = fallback
        self.poll = select.poll()
        self.poll.register(self.fd, select.POLLIN)
        self.lock = threading.Lock()
        self.cancel = None
        if cancellable:
            self.cancel = os.eventfd(0, os.EFD_NONBLOCK | os.EFD_CLOEXEC)
            stack.callback(self.close)
            self.poll.register(self.cancel, select.POLLIN)

    def close(self):
        with self.lock:
            os.close(self.cancel)
            self.cancel = None

    def wake(self):
        with self.lock:
            if self.cancel is not None:
                os.eventfd_write(self.cancel, 1)

    @property
    def rescan_interval(self):
        # The server can sleep until publication, cancellation or a safety scan.
        return 30 if self.watches else .2

    def __call__(self, timeout):
        if not self.watches:
            return self.fallback(timeout)
        deadline = time.monotonic() + timeout
        try:
            while (left := deadline - time.monotonic()) > 0:
                events = self.poll.poll(math.ceil(left * 1000))
                if not events or any(fd == self.cancel for fd, _ in events):
                    return
                if any(mask & (select.POLLHUP | select.POLLERR | select.POLLNVAL) for _, mask in events):
                    self.watches.clear()
                    return
                data = os.read(self.fd, 65536)
                pos = 0
                changed = False
                while pos < len(data):
                    wd, mask, _, size = _EVENT.unpack_from(data, pos)
                    pos += _EVENT.size
                    if mask & _LOST or wd not in self.watches:
                        self.watches.clear()
                        return
                    name = data[pos:pos + size].split(b'\0', 1)[0]
                    pos += size
                    changed |= self.watches[wd](name)
                if changed:
                    return
        except OSError:
            self.watches.clear()  # Rescan now, then use the original polling path.


@contextmanager
def directory_wait(paths, fallback, *, cancellable=False):
    with ExitStack() as stack:
        try:
            wait = _Wait(stack, paths, fallback, cancellable)
        except (OSError, AttributeError):
            stack.close()
            wait = fallback
        yield wait
