"""Per-gateway foreground Tailscale lifecycle for the Windows portable app."""
import ctypes
import json
import os
from pathlib import Path
import subprocess
import threading
import time

from .serve import check_service
from .gateway_serve import verify_mapping


def cli():
    path = Path(os.environ['ProgramFiles']) / 'Tailscale' / 'tailscale.exe'
    if not path.is_file():
        raise ValueError('请先安装 Windows 系统版 Tailscale，再打开网关。')
    return str(path)


def _run(*args, timeout=8):
    return subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout,
                          creationflags=subprocess.CREATE_NO_WINDOW)


def connect(stop=None):
    """Only a launch may bring a deliberately disconnected node back up."""
    exe = cli()
    requested = False
    for attempt in range(12):
        if stop and stop.is_set():
            return
        result = _run(exe, 'status', '--json')
        if result.stdout:
            state = json.loads(result.stdout).get('BackendState')
            if state == 'Running':
                check_service()
                return
            if state in ('NeedsLogin', 'NeedsMachineAuth'):
                raise ValueError('请在 Tailscale 中登录并批准这台设备，然后重新打开网关。')
            if state == 'Stopped' and not requested:
                requested = True
                _run(exe, 'up', timeout=20)
                continue
        if not attempt and (not result.stdout or state == 'NoState'):
            sc = Path(os.environ['SystemRoot']) / 'System32' / 'sc.exe'
            start = _run(str(sc), 'start', 'Tailscale')
            if start.returncode not in (0, 1056):
                raise ValueError('无法启动 Tailscale 服务，请检查系统服务和启动权限。')
        time.sleep(1)
    raise ValueError('Tailscale 尚未连接，请检查网络、设备登录和服务状态。')


def configuration():
    result = _run(cli(), 'serve', 'status', '--json')
    if result.returncode:
        raise ValueError('无法读取 Tailscale Serve 配置。')
    config = json.loads(result.stdout)
    if not isinstance(config, dict):
        raise ValueError('无法识别 Tailscale Serve 配置。')
    return config


def available(config):
    """Do not change existing web handlers, TCP forwarding or public exposure."""
    for rule in [config, *config.get('Foreground', {}).values()]:
        if (any(rule.get('AllowFunnel', {}).values()) or '443' in rule.get('TCP', {})
                or any(key.endswith(':443') for key in rule.get('Web', {}))):
            return False
    return True


class ServeProcess:
    """Start suspended so a supervisor crash cannot leave a live proxy behind."""
    def __init__(self, port):
        import _winapi
        from .terminal import api, checked, JOB_EXTENDED_LIMITS
        self.kernel = k = api()
        self.job = k.CreateJobObjectW(None, None)
        self.process = None
        checked(self.job)
        try:
            limits = JOB_EXTENDED_LIMITS()
            limits.basic.flags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
            checked(k.SetInformationJobObject(self.job, 9, ctypes.byref(limits), ctypes.sizeof(limits)))
            exe = cli()
            args = [exe, 'serve', '--https=443', f'http://127.0.0.1:{port}']
            self.process, thread, _, _ = _winapi.CreateProcess(
                exe, subprocess.list2cmdline(args), None, None, False,
                subprocess.CREATE_NO_WINDOW | 4, None, str(Path(exe).parent), subprocess.STARTUPINFO())
            try:
                checked(k.AssignProcessToJobObject(self.job, self.process))
                checked(k.ResumeThread(thread) != 0xffffffff)
            finally:
                k.CloseHandle(thread)
        except BaseException:
            if self.process:
                k.TerminateProcess(self.process, 1)
            self.close()
            raise

    def alive(self):
        return self.kernel.WaitForSingleObject(self.process, 0) == 258

    def close(self):
        if self.job:
            self.kernel.CloseHandle(self.job)
            self.job = None
        if self.process:
            self.kernel.WaitForSingleObject(self.process, 5000)
            self.kernel.CloseHandle(self.process)
            self.process = None


class Forwarding:
    """Only the owner of the exclusive listener may supervise its CLI process."""
    def __init__(self, origin, port, ready, *, connect_once=None):
        self.origin, self.port, self.ready = origin, port, ready
        self.connect_once = connect_once
        self.stop = threading.Event()
        self.worker = threading.Thread(target=self._watch, name='windows-serve', daemon=True)
        self.process = None
        self.detail = '正在核验网关和私网转发'

    def _drop(self):
        if self.process:
            self.process.close()
            self.process = None

    def refresh(self):
        if self.process and not self.process.alive():
            self._drop()
        if not self.ready():
            self._drop()
            self.detail = '请检查 Tailscale 登录状态和网关地址'
            return
        config = configuration()
        if self.process:
            try:
                verify_mapping(config, self.origin, self.port)
            except ValueError:
                self._drop()
            else:
                self.detail = ''
                return
        if not available(config):
            self.detail = '已有 443 转发或 Funnel 配置，未修改。请核对 Tailscale 设置。'
            return
        if not self.stop.is_set():
            self.process = ServeProcess(self.port)
            self.detail = '正在建立私网转发。持续未连接时请检查 Serve 授权。'

    def _watch(self):
        try:
            if self.connect_once:
                try:
                    self.connect_once(self.stop)
                except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError):
                    pass
            while not self.stop.is_set():
                try:
                    self.refresh()
                except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError):
                    self._drop()
                    self.detail = ('本机可用。手机连接需要安装并登录 Tailscale。' if not self.origin else
                                   '转发未就绪，正在重试。请检查 Tailscale 和 Serve 授权。')
                for _ in range(5 if self.detail else 20):
                    if self.stop.wait(1) or (self.process and not self.process.alive()):
                        break
        finally:
            self._drop()

    def start(self):
        self.worker.start()

    def close(self):
        self.stop.set()
        self.worker.join()
        # The daemon removes foreground rules asynchronously on client disconnect.
        for _ in range(10):
            try:
                if available(configuration()):
                    return
            except (ValueError, OSError, KeyError, AttributeError, TypeError, subprocess.SubprocessError):
                return
            time.sleep(.1)
