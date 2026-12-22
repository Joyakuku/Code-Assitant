"""niri single-window capture, non-blocking worker I/O and peer shutdown."""
from contextlib import contextmanager, suppress
import fcntl
import os
from pathlib import Path
import select
import subprocess
import tempfile

from ..window_stream import Capabilities
from . import window_apps, window_control, window_source


class LinuxWindowHost:
    capabilities = Capabilities(1, True, True, True, '')
    source = window_source
    controls = window_control
    apps = window_apps

    @staticmethod
    @contextmanager
    def editing(root):
        root.mkdir(mode=0o700, parents=True, exist_ok=True)
        with (root/'.edit.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            yield

    @staticmethod
    def verify(key, message, sig):
        with tempfile.TemporaryDirectory() as tmp:
            pub, proof = Path(tmp)/'key', Path(tmp)/'proof'
            pub.write_bytes(key)
            proof.write_bytes(sig)
            return subprocess.run(['/usr/bin/openssl','dgst','-sha256','-keyform','DER','-verify',pub,
                '-signature',proof],input=message.encode(),stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,timeout=2).returncode == 0

    @staticmethod
    def open_media(proc):
        os.set_blocking(proc.stdin.fileno(), False)
        return os.dup(proc.stdout.fileno())

    @staticmethod
    def chunks(fd, peer, current):
        # No timer wake-ups on static pictures. Closing the owner stops the
        # producer and wakes poll via HUP, even if no frame has ever arrived.
        events = select.poll()
        events.register(fd, select.POLLIN)
        events.register(peer, select.POLLRDHUP)
        staging = memoryview(bytearray(65536))
        while current():
            ready = events.poll()
            if any(descriptor != fd for descriptor, _ in ready) or not current():
                break
            size = os.readv(fd, [staging])
            if not size or not current():
                break
            yield staging[:size]

    @staticmethod
    def close_media(fd):
        os.close(fd)

    @staticmethod
    def feedback(proc, payload):
        try:
            return proc.stdin.write(payload) == len(payload)
        except OSError:
            return False

    @staticmethod
    def stop(proc):
        try:
            proc.terminate()
            try:
                proc.wait(timeout=.4)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=.5)
        finally:
            with suppress(OSError):
                proc.stdin.close()
            proc.stdout.close()
