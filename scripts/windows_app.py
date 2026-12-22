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
from bridge.platforms.windows.local_service import directory
from bridge.app.lifecycle import read_record, request_pairing
from bridge.app import portable_update
from bridge.features.releases import windows_entry
from bridge.platforms.windows.login_start import login_start
from bridge.features.auth.tls import client_context
from PySide6.QtCore import QLockFile, QTimer, Signal
from PySide6.QtWidgets import QApplication, QMessageBox, QPushButton

ROOT = Path(sys.executable).resolve().parent
EXE = ROOT / 'gateway' / 'native' / 'codex-mobile-gateway.exe'


def launch(root, args, *, check=False):
    options = dict(cwd=root, creationflags=subprocess.CREATE_NO_WINDOW,
                   env=dict(os.environ, PYINSTALLER_RESET_ENVIRONMENT='1', PYTHONUTF8='1'))
    command = [str(root/'Code-Assitant.exe'), *args]
    if check:
        return subprocess.run(command, timeout=50, check=True, **options)
    return subprocess.Popen(command, **options)


def ensure_running(manager, root=ROOT):
    exe = root/'gateway/native/codex-mobile-gateway.exe'
    manager.portable = True
    lock = QLockFile(str(manager.directory / 'desktop-launch.lock'))
    if not lock.tryLock(30000):
        raise ValueError('网关正在启动，请稍后再试。')
    try:
        if manager.record.exists():
            try:
                info = manager.inspect()
            except Exception:
                record = read_record(manager.record)
                if not isinstance(record, dict) or type(record.get('pid')) is not int:
                    raise ValueError('网关控制记录异常，请先检查原实例。')
                kernel = ctypes.WinDLL('kernel32', use_last_error=True)
                kernel.OpenProcess.restype = ctypes.c_void_p
                handle = kernel.OpenProcess(0x1000, False, record['pid'])
                if handle:
                    kernel.CloseHandle(ctypes.c_void_p(handle))
                    raise ValueError('原网关仍在运行，暂时无法核验。请稍后再试。')
                if ctypes.get_last_error() != 87:
                    raise ValueError('无法确认原网关是否已经退出。')
            else:
                if Path(info['root']).resolve() != exe.parent.parent.resolve():
                    raise ValueError('其他目录的网关正在运行。请从原托盘选择“停止网关并退出”，再打开新版。')
                if not info.get('autoServe'):
                    raise ValueError('已有手动启动的网关，请先正常关闭它，再打开此应用。')
                return
        if manager.file.exists():
            raise ValueError('已有托管配置，请使用原来的管理命令启动网关。')
        if not exe.is_file() or exe.resolve() != exe:
            raise ValueError('网关文件缺失或位置已变化。请完整解压应用。')
        env = dict(os.environ, PYINSTALLER_RESET_ENVIRONMENT='1', PYTHONUTF8='1')
        with (manager.directory / 'windows-startup.log').open('ab') as log:
            proc = subprocess.Popen([str(exe), 'serve-auto', '--data-dir', str(manager.directory)],
                    cwd=exe.parent.parent, env=env, stdin=subprocess.DEVNULL,
                    stdout=log, stderr=log, creationflags=subprocess.CREATE_NO_WINDOW)
        for _ in range(250):
            if proc.poll() is not None:
                raise ValueError('网关启动失败。请检查本机端口和启动日志。\n' +
                                 str(manager.directory / 'windows-startup.log'))
            if (read_record(manager.record) or {}).get('pid') == proc.pid:
                return
            time.sleep(.1)
        raise ValueError('网关尚未就绪，请稍后再打开应用。')
    finally:
        lock.unlock()


class DesktopTray(tray.Tray):
    stopped = Signal(str)
    progress = Signal(str)
    dsh_result = Signal(str)

    def __init__(self, manager, *, quiet=False):
        super().__init__(manager)
        self.launcher = portable_update.active_app(manager.directory, ROOT)[1]/'Code-Assitant.exe'
        self.window.setWindowIcon(tray.icon(True))
        self.check_button.setText('更新网关')
        self.check_button.setToolTip('自动验证并安装新版。更新时会重启网关。')
        self.settings_layout.removeWidget(self.check_button)
        self.header.addWidget(self.check_button)
        self.progress.connect(self.message.setText)
        self.dsh = QPushButton('连接 DSH')
        self.dsh.setToolTip('启用并连接本机 DeepSeek Harness，可能启动应用并安装接入插件')
        self.dsh.setAutoDefault(False)
        self.dsh.clicked.connect(self.connect_dsh)
        self.dsh_result.connect(self.dsh_done)
        self.window.layout().insertWidget(self.window.layout().indexOf(self.message), self.dsh)
        self.instructions.setText('点击“更新网关”自动验签并安装，空闲时会重启网关。\n'
                                  '退出托盘保留网关和私网转发。选择“停止网关并退出”可同时撤销临时转发。')
        self.login = self.menu.addAction('登录 Windows 时启动网关')
        self.login.setCheckable(True)
        try:
            self.login.setChecked(login_start(str(self.launcher)))
            self.login.triggered.connect(self.toggle_login)
        except (ValueError, OSError):
            self.login.setEnabled(False)
        self.login_check = tray.QCheckBox(self.login.text())
        self.login_check.setEnabled(self.login.isEnabled())
        self.login_check.setChecked(self.login.isChecked())
        self.login_check.clicked.connect(self.login.trigger)
        self.login.toggled.connect(self.login_check.setChecked)
        self.settings_layout.insertWidget(0, self.login_check)
        self.stop_button = QPushButton('停止网关')
        self.stop_button.setObjectName('stop')
        self.stop_button.setToolTip('撤销临时私网转发，停止网关并退出托盘')
        self.stop_button.setAutoDefault(False)
        self.footer.addWidget(self.stop_button)
        self.stop_button.clicked.connect(self.stop_gateway)
        self.stop_action = self.menu.addAction('停止网关并退出', self.stop_gateway)
        self.stopped.connect(self.stop_result)
        self.monitor = QTimer(self)
        self.monitor.timeout.connect(lambda: self.refresh() if self.auto_check.isChecked() else None)
        self.monitor.start(15000)
        QTimer.singleShot(2500, self.refresh)
        if not quiet:
            QTimer.singleShot(0, self.show)

    def toggle_login(self, enabled):
        try:
            login_start(str(self.launcher), enabled)
        except (ValueError, OSError):
            self.login.setChecked(not enabled)
            QMessageBox.warning(self.window, '启动设置', '无法更改登录启动项，请核对是否已有其他安装。')

    def connect_dsh(self):
        instance = self.current.instance
        if not instance:
            self.message.setText('请先核对本机网关状态。')
            return
        self.dsh.setEnabled(False)
        self.check_button.setEnabled(False)
        self.message.setText('正在核验 DeepSeek Harness…')

        def connect():
            try:
                _, record = portable_update.owner(self.manager, ROOT, instance)
                def command(value):
                    return request_pairing(self.manager.directory, {'action': 'desktop-sessions', 'value': value},
                                           timeout=90, expected=record)
                rows = command({'action': 'scan'})['clients']
                row = next((r for r in rows if r['id'] == 'deepseek'), {})
                if not row.get('installed'):
                    self.dsh_result.emit('未发现本机 DeepSeek Harness，请检查安装位置。')
                    return
                if not row.get('connected') or not row.get('enabled'):
                    action = ({'action': 'connect-deepseek'} if row.get('enabled') else
                              {'action': 'toggle-client', 'provider': 'deepseek', 'enabled': True})
                    rows = command(action)['clients']
                    row = next(r for r in rows if r['id'] == 'deepseek')
                portable_update.owner(self.manager, ROOT, instance)
                self.dsh_result.emit('DSH 已连接。' if row.get('connected') else
                                     '请完成 DSH 首次设置或重启 DSH，再点击连接核验。')
            except Exception:
                self.dsh_result.emit('未确认 DSH 连接，请检查应用状态和接入配置。')
        threading.Thread(target=connect, daemon=True).start()

    def dsh_done(self, text):
        self.dsh.setEnabled(True)
        self.check_button.setEnabled(True)
        self.message.setText(text)

    def update_controls(self, enabled):
        for control in (self.check_button, self.dsh, self.stop_button, self.stop_action,
                        self.quit_action, self.quit, self.authorize_button, self.authorize_action):
            control.setEnabled(enabled)

    def register(self):
        if self.check_button.isEnabled():
            super().register()

    def check_update(self):
        if self.registering or not self.stop_button.isEnabled():
            self.message.setText('请等待本次操作完成。')
            return
        instance = self.current.instance
        self.update_controls(False)
        self.message.setText('正在检查签名清单…')

        def update():
            try:
                text = portable_update.install(self.manager, ROOT, instance, self.progress.emit,
                                              lambda path: launch(path, ['--self-check'], check=True),
                                              ensure_running, launch)
            except portable_update.Deferred as exc:
                text = str(exc)
            except Exception:
                text = '更新未完成。请核对网络、磁盘空间和发行版本后重试。'
            self.update_result.emit(text)
        threading.Thread(target=update, daemon=True).start()

    def updated(self, text):
        if not text:
            QApplication.quit()
            return
        self.update_controls(True)
        super().updated(text)

    def stop_gateway(self):
        instance = self.current.instance
        if not instance:
            self.message.setText('尚未核验运行实例，请重新检查连接。')
            self.show()
            return
        if QMessageBox.question(self.window, '停止网关',
                                '将断开移动端连接并关闭本实例的临时转发。是否继续？',
                                QMessageBox.Yes | QMessageBox.No, QMessageBox.No) != QMessageBox.Yes:
            return
        self.stop_button.setEnabled(False)
        self.stop_action.setEnabled(False)
        self.message.setText('正在核对任务和运行实例…')

        def stop():
            try:
                record = read_record(self.manager.record)
                info = self.manager.inspect()
                if (not info.get('autoServe') or info['instance'] != instance
                        or info['trial'] or not record or record.get('instanceId') != instance):
                    raise ValueError('实例已变化')
                impact = request_pairing(self.manager.directory, {'action': 'restart-impact'},
                                         timeout=30, expected=record)
                if impact:
                    self.stopped.emit('仍有未完成的工作，请先处理后重试。')
                    return
                request_pairing(self.manager.directory,
                                {'action': 'restart-for-settings', 'instanceId': instance, 'impact': {}},
                                timeout=30, expected=record)
                for _ in range(300):
                    if not self.manager.record.exists():
                        self.stopped.emit('')
                        return
                    time.sleep(.1)
            except (OSError, ValueError, RuntimeError, KeyError):
                pass
            self.stopped.emit('无法确认网关已停止，请重新核对实例和任务。')
        threading.Thread(target=stop, daemon=True).start()

    def stop_result(self, message):
        if not message:
            QApplication.quit()
            return
        self.stop_button.setEnabled(True)
        self.stop_action.setEnabled(True)
        self.show()
        self.message.setText(message)


def main():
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
    # A signed in-app update already has a private directory. All other copies
    # use the same per-user entry even if the downloaded folder is later moved.
    if ROOT.parent != data:
        entry = windows_entry.prepare(data, ROOT, directory)
        if entry != ROOT:
            entry = portable_update.external_entry(manager, ROOT, entry)
            launch(entry, sys.argv[1:])
            return 0
    active, launcher = portable_update.active_app(data, ROOT)
    if not after:
        active = portable_update.pending_app(manager, launcher, active,
                                            lambda path: launch(path, ['--self-check'], check=True), ensure_running)
    if active != ROOT:
        pointer = read_record(data/'portable-current.json') or {}
        portable_update.verify_active(data, active, pointer)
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
        message = str(exc) if isinstance(exc, ValueError) else '请检查应用目录、当前用户权限和网关启动日志。'
        ctypes.windll.user32.MessageBoxW(None, message, 'Code Assitant · 电脑网关', 0x10)
        sys.exit(1)
