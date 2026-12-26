"""Local Windows package entry point. Keep the signed-channel host tree separate."""
import ctypes
import os
from pathlib import Path
import subprocess
import sys
import time
import threading

from bridge.app.upgrade import Coordinator
from bridge.app import tray
from bridge.app.windows_tray import WindowsTray
from bridge.platforms.windows.local_service import directory
from bridge.platforms.windows.creation_owner import ensure_user_owner
from bridge.app.lifecycle import read_record, request_pairing
from bridge.app import portable_update
from bridge.platforms.windows.login_start import login_start
from bridge.features.auth.tls import client_context
from PySide6.QtCore import QLockFile, QTimer, Signal
from PySide6.QtWidgets import QApplication, QMessageBox

ROOT = Path(sys.executable).resolve().parent
EXE = ROOT / 'gateway' / 'native' / 'codex-mobile-gateway.exe'


def launch(root, args, *, check=False):
    options = dict(cwd=root, creationflags=subprocess.CREATE_NO_WINDOW,
                   env=dict(os.environ, PYINSTALLER_RESET_ENVIRONMENT='1', PYTHONUTF8='1'))
    command = [str(root/'Code-Assitant.exe'), *args]
    if check:
        return subprocess.run(command, timeout=50, check=True, **options)
    return subprocess.Popen(command, **options)


_STARTUP_MESSAGES = {
    'GW-LOCK': '另一个窗口正在启动网关，等它完成后再打开。',
    'GW-RECORD': '无法核对本机控制记录。请使用原 Windows 用户检查启动日志，保留原配置。',
    'GW-RUNNING': '网关进程仍在运行，暂时无法验证。请稍后重新打开，避免重复启动。',
    'GW-PROCESS': '无法核实上次网关是否已退出。请在原用户的桌面检查运行状态。',
    'GW-OTHER': '其他目录的网关正在运行。请在原托盘选择“停止网关并退出”，再打开新版。',
    'GW-MANUAL': '手动启动的网关仍在运行。请正常关闭原网关后再打开此应用。',
    'GW-MANAGED': '已配置托管网关。请使用原管理命令启动，已保留托管配置。',
    'GW-FILES': '缺少网关组件或目录已改变。请完整解压应用，保留 gateway 和 _tray 文件夹。',
    'GW-EXIT': '网关启动时已退出。请检查本机端口和启动日志 windows-startup.log。',
    'GW-SLOW': '网关尚未就绪。请稍后再打开，已有进程会继续启动。',
    'GW-TRIAL': '新版网关正在验收。请等待版本切换完成，再打开网关。',
    'GW-ACCESS': '当前用户不能访问网关文件。请用原安装用户检查文件权限。',
    'GW-DISK': '写入空间不足。请清理可用空间并保留网关配置，再重新打开。',
    'GW-START': '未能启动网关。请检查原安装目录、用户权限和本机启动日志。',
}


class StartupError(ValueError):
    def __init__(self, code):
        self.code = code
        super().__init__(_STARTUP_MESSAGES[code] + ' [' + code + ']')


def startup_message(error):
    if isinstance(error, StartupError):
        return str(error)
    if isinstance(error, PermissionError):
        return str(StartupError('GW-ACCESS'))
    if isinstance(error, OSError) and (error.errno == 28 or getattr(error, 'winerror', None) == 112):
        return str(StartupError('GW-DISK'))
    return str(StartupError('GW-START'))


def _previous_running(record):
    if (not isinstance(record, dict) or type(record.get('pid')) is not int
            or not 0 < record['pid'] <= 0xffffffff):
        raise StartupError('GW-RECORD')
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    kernel.OpenProcess.restype = ctypes.c_void_p
    handle = kernel.OpenProcess(0x1000, False, record['pid'])
    if handle:
        kernel.CloseHandle(ctypes.c_void_p(handle))
        return True
    if ctypes.get_last_error() != 87:
        raise StartupError('GW-PROCESS')
    return False


def _existing(manager, exe, *, starting=None):
    """Recheck only a transient status failure. Never start a second server on uncertainty."""
    until = time.monotonic() + 3
    for attempt in range(4):
        record = read_record(manager.record)
        try:
            info = manager.inspect()
        except Exception:
            if not _previous_running(record):
                if starting is not None:
                    raise StartupError('GW-EXIT')
                if read_record(manager.record) != record:
                    raise StartupError('GW-RECORD')
                return False
            if attempt == 3 or time.monotonic() >= until:
                raise StartupError('GW-RUNNING') from None
            time.sleep(.18 * (attempt + 1))
            continue
        if (not isinstance(record, dict) or info.get('pid') != record.get('pid') or
                info.get('instance') != record.get('instanceId') or read_record(manager.record) != record or
                starting is not None and starting != info.get('pid')):
            raise StartupError('GW-RECORD')
        if Path(info['root']).resolve() != exe.parent.parent.resolve():
            raise StartupError('GW-OTHER')
        if info.get('trial'):
            raise StartupError('GW-TRIAL')
        if not info.get('autoServe'):
            raise StartupError('GW-MANUAL')
        return True


def ensure_running(manager, root=ROOT):
    exe = root/'gateway/native/codex-mobile-gateway.exe'
    manager.portable = True
    lock = QLockFile(str(manager.directory / 'desktop-launch.lock'))
    if not lock.tryLock(30000):
        raise StartupError('GW-LOCK')
    try:
        if manager.record.exists() and _existing(manager, exe):
            return
        if manager.file.exists():
            raise StartupError('GW-MANAGED')
        if not exe.is_file() or exe.resolve() != exe:
            raise StartupError('GW-FILES')
        env = dict(os.environ, PYINSTALLER_RESET_ENVIRONMENT='1', PYTHONUTF8='1')
        with (manager.directory / 'windows-startup.log').open('ab') as log:
            proc = subprocess.Popen([str(exe), 'serve-auto', '--data-dir', str(manager.directory)],
                    cwd=exe.parent.parent, env=env, stdin=subprocess.DEVNULL,
                    stdout=log, stderr=log, creationflags=subprocess.CREATE_NO_WINDOW)
        for _ in range(250):
            if proc.poll() is not None:
                raise StartupError('GW-EXIT')
            record = read_record(manager.record)
            if isinstance(record, dict) and record.get('pid') == proc.pid:
                _existing(manager, exe, starting=proc.pid)
                return
            time.sleep(.1)
        raise StartupError('GW-SLOW')
    finally:
        lock.unlock()


class DesktopTray(WindowsTray):
    """The portable app is the only UI allowed to replace its own installation."""
    portable = True
    stopped = Signal(object, str)
    progress = Signal(str)

    def __init__(self, manager, *, quiet=False):
        super().__init__(manager)
        self.launcher = portable_update.active_app(manager.directory, ROOT)[1]/'Code-Assitant.exe'
        self.progress.connect(self.update_note.setText)
        self.login = self.menu.addAction('登录 Windows 时启动网关')
        self.login.setCheckable(True)
        self.login_available = True
        try:
            self.login.setChecked(login_start(str(self.launcher)))
            self.login.triggered.connect(self.toggle_login)
        except (ValueError, OSError):
            self.login_available = False
            note = '已有其他登录入口或启动项无法核实。请在原安装中检查，已保留原设置。'
            self.login_check.setText('登录启动项待核验 · GW-LOGIN')
            self.login_check.setToolTip(note)
            self.login_check.setAccessibleDescription(note)
            self.journal.record('设置', 'GW-LOGIN', '启动项待核验', note)
        self.login_check.setChecked(self.login.isChecked())
        self.login_check.clicked.connect(self.login.trigger)
        self.login.toggled.connect(self.login_check.setChecked)
        self.stop_action = self.menu.addAction('停止网关并退出', self.stop_gateway)
        self.stopped.connect(self.stop_result)
        self.sync_controls()
        if not quiet:
            QTimer.singleShot(0, self.show)

    def require_owner(self, instance):
        portable_update.owner(self.manager, ROOT, instance)

    def toggle_login(self, enabled):
        try:
            if self.pending:
                raise ValueError('busy')
            if login_start(str(self.launcher), enabled) is not enabled:
                raise ValueError('changed')
        except (ValueError, OSError):
            self.login.setChecked(not enabled)
            note = '无法更改登录启动项，请核对是否已有其他安装。'
            self.journal.record('设置', 'GW-LOGIN', '设置未更改', note)
            QMessageBox.warning(self.window, '启动设置', note)

    def check_update(self):
        token = self._begin('update', '')
        if not token:
            return
        self.update_note.setText('正在检查签名清单…')

        def update():
            try:
                text = portable_update.install(self.manager, ROOT, token[1], self.progress.emit,
                                              lambda path: launch(path, ['--self-check'], check=True),
                                              ensure_running, launch)
            except portable_update.Deferred as exc:
                text = str(exc)
            except Exception:
                text = '更新未完成。请核对网络、磁盘空间和发行版本后重试。'
            self.update_result.emit(text)
        try:
            threading.Thread(target=update, daemon=True).start()
        except RuntimeError:
            self.updated('更新未启动，请稍后重试。')

    def updated(self, text):
        if not self.pending or self.pending[2] != 'update':
            return
        if not text:
            QApplication.quit()
            return
        self._release(self.pending)
        self.update_note.setText(text)
        code = '' if text.startswith(('已是最新版本', '新版已安装')) else 'GW-UPDATE'
        self.journal.record('版本', code, '版本更新', text, repeat=True)
        self.refresh()

    def stop_gateway(self):
        token = self._begin('stop', '')
        if not token:
            return
        if not self._confirm('停止网关', '将断开移动端连接并撤销本次临时转发。是否继续？'):
            self._release(token)
            self.refresh()
            return
        self.stop_button.setText('正在检查任务…')

        def stop():
            try:
                instance = token[1]
                _, record = portable_update.owner(self.manager, ROOT, instance)
                impact = request_pairing(self.manager.directory, {'action': 'restart-impact'},
                                         timeout=30, expected=record)
                if impact != {}:
                    self.stopped.emit(token, '仍有未完成的工作或任务状态不明，请先处理后重试。')
                    return
                if portable_update.owner(self.manager, ROOT, instance)[1] != record:
                    raise ValueError('实例已变化')
                request_pairing(self.manager.directory,
                                {'action':'restart-for-settings', 'instanceId':instance, 'impact':{}},
                                timeout=30, expected=record)
                for _ in range(300):
                    if not self.manager.record.exists():
                        self.stopped.emit(token, '')
                        return
                    if read_record(self.manager.record) != record:
                        break
                    time.sleep(.1)
            except Exception:
                pass
            self.stopped.emit(token, '无法确认网关已停止，请先检查运行实例和任务。')
        try:
            threading.Thread(target=stop, daemon=True).start()
        except RuntimeError:
            self.stop_result(token, '停止操作未启动，请稍后重试。')

    def stop_result(self, token, message):
        if not self._release(token):
            return
        if not message:
            QApplication.quit()
            return
        self.stop_button.setText('停止网关并退出')
        self.journal.record('网关', 'GW-STOP', '停止待核对', message, repeat=True)
        self.refresh()
        QMessageBox.warning(self.window, '停止网关', message)


def main():
    ensure_user_owner()
    if sys.argv[1:] == ['--self-check']:
        import base64
        import tempfile
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
        from bridge.app.update_authorization import UpdateAuthorization
        from bridge.features.releases.manifest import PUBLIC_KEY
        os.environ['QT_QPA_PLATFORM'] = 'offscreen'
        app = QApplication(['test'])
        client_context()
        with tempfile.TemporaryDirectory() as tmp:
            Ed25519PublicKey.from_public_bytes(base64.b64decode(PUBLIC_KEY))
            panel = DesktopTray(Coordinator(Path(tmp)/'config.json'))
            panel.choose('deepseek')
            if panel.selected != 'deepseek' or not panel.strip.buttons['deepseek'].isChecked():
                return 3
            panel.choose('codex')
            panel.set_page(2)
            panel.set_page(0)
            if panel.pending or panel.action.isVisible() or panel.manage_button.isVisible():
                return 3
            grants = UpdateAuthorization(Path(tmp), panel.window)
            limit = time.monotonic() + 5
            while grants.busy and time.monotonic() < limit:
                app.processEvents()
                time.sleep(.01)
            if grants.busy or grants.rows != [] or grants.status.text() or grants.actions:
                return 3
            grants.close()
            app.processEvents()
            return 0 if panel.window.isVisible() and not panel.copy.isEnabled() and EXE.is_file() else 3
    quiet = sys.argv[1:] == ['--login']
    after = sys.argv[1:] == ['--after-update']
    if sys.argv[1:] and not quiet and not after:
        return 2
    base = Path(os.environ['LOCALAPPDATA']) / 'Programs' / 'Code-Assitant'
    base.mkdir(parents=True, exist_ok=True)
    data = directory(base/'.local', create=True)
    manager = Coordinator(data/'config.json')
    active, launcher = portable_update.active_app(data, ROOT)
    if not after:
        active = portable_update.pending_app(manager, launcher, active,
                                            lambda path: launch(path, ['--self-check'], check=True), ensure_running)
    if active != ROOT or active.parent == data:
        try:
            portable_update.verify_active(data, active, launcher)
        except (OSError, ValueError, KeyError, TypeError) as exc:
            raise StartupError('GW-FILES') from exc
    if active != ROOT:
        launch(active, sys.argv[1:])
        return 0
    ensure_running(manager)
    return tray.run(manager, factory=lambda manager: DesktopTray(manager, quiet=quiet), wait_for_exit=after)


if __name__ == '__main__':
    try:
        sys.exit(main())
    except Exception as exc:
        if sys.argv[1:] == ['--self-check']:
            sys.exit(1)
        message = startup_message(exc)
        ctypes.windll.user32.MessageBoxW(None, message, 'Code Assitant · 电脑网关', 0x10)
        sys.exit(1)
