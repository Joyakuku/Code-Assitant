"""Optional, local-only Qt shell. The gateway never imports Qt."""
import hashlib
import os
import sys
import threading
import time

from PySide6.QtCore import QFileSystemWatcher, QObject, QLockFile, QTimer, Signal, Qt
from PySide6.QtGui import QIcon, QPainter, QPixmap, QColor, QPen
from PySide6.QtNetwork import QLocalServer, QLocalSocket
from PySide6.QtWidgets import (QApplication, QDialog, QLabel, QMenu, QPushButton,
                               QSystemTrayIcon, QVBoxLayout)
from .console import Status, register_desktop, snapshot


def icon(verified):
    pixels = QPixmap(64, 64)
    pixels.fill(Qt.transparent)
    with QPainter(pixels) as p:
        p.setRenderHint(QPainter.Antialiasing)
        p.setPen(Qt.NoPen)
        p.setBrush(QColor('#176352' if verified else '#596276'))
        p.drawRoundedRect(2, 2, 60, 60, 16, 16)
        p.setPen(QPen(Qt.white, 5, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin))
        p.drawRoundedRect(13, 15, 38, 26, 4, 4)
        p.drawLine(25, 49, 39, 49)
        if verified:
            p.drawLine(24, 28, 30, 33)
            p.drawLine(30, 33, 40, 23)
        else:
            p.drawLine(25, 28, 39, 28)
    return QIcon(pixels)


class Tray(QObject):
    received = Signal(int, object)
    update_result = Signal(str)
    registration_result = Signal(int, bool)

    def __init__(self, manager):
        super().__init__()
        self.manager = manager
        self.running = False
        self.probing = False
        self.generation = 0
        self.registering = False
        self.current = Status('正在检查网关', '等待本机核验')
        self.tray = QSystemTrayIcon(self)
        self.menu = QMenu()
        self.title = self.menu.addAction('正在检查网关')
        self.title.setEnabled(False)
        self.menu.addAction('打开网关概览', self.show)
        self.copy = self.menu.addAction('复制私网地址', self.copy_origin)
        self.menu.addAction('检查连接', self.probe)
        self.register_action = self.menu.addAction('下次启动 Codex 时自动接入', self.register)
        self.menu.addAction('版本与更新', self.show_version)
        self.menu.addAction('托盘设置', self.show_settings)
        self.menu.addSeparator()
        self.menu.addAction('退出托盘（网关继续运行）', QApplication.quit)
        self.tray.setContextMenu(self.menu)
        self.tray.activated.connect(self.activated)
        self.menu.aboutToShow.connect(self.refresh)
        self.window = QDialog()
        self.window.setWindowTitle('Code Assitant · 电脑网关')
        self.window.setMinimumWidth(360)
        layout = QVBoxLayout(self.window)
        layout.setContentsMargins(24, 22, 24, 22)
        layout.setSpacing(14)
        self.heading = QLabel()
        font = self.heading.font()
        font.setPointSizeF(max(16, font.pointSizeF() * 1.35))
        font.setBold(True)
        self.heading.setFont(font)
        self.details = QLabel()
        self.details.setTextFormat(Qt.PlainText)
        self.details.setWordWrap(True)
        self.details.setTextInteractionFlags(Qt.NoTextInteraction)
        layout.addWidget(self.heading)
        layout.addWidget(self.details)
        self.register_button = QPushButton(self.register_action.text())
        self.register_button.clicked.connect(self.register)
        layout.addWidget(self.register_button)
        self.registration = QLabel()
        self.registration.setWordWrap(True)
        layout.addWidget(self.registration)
        for text, callback in [('重新检查连接', self.probe), ('复制私网地址', self.copy_origin),
                               ('检查网关更新', self.check_update)]:
            button = QPushButton(text)
            button.clicked.connect(callback)
            layout.addWidget(button)
            if text.startswith('复制'):
                self.copy_button = button
            if text.startswith('检查网关'):
                self.check_button = button
        self.message = QLabel('更新和维护操作需在本机命令行确认。')
        self.message.setWordWrap(True)
        layout.addWidget(self.message)
        self.auto_check = QPushButton('实例变更时自动检查连接（本次运行）')
        self.auto_check.setCheckable(True)
        self.auto_check.setChecked(True)
        self.auto_check.toggled.connect(self.auto_changed)
        self.auto_check.hide()
        self.setting = QPushButton('托盘设置与管理命令')
        self.setting.setCheckable(True)
        self.instructions = QLabel('在原配置目录使用 manage.py，按需指定 --config。\n'
            '使用 start、stop 或 restart 管理托管实例。\n'
            '使用 install 或 rollback 切换已验版本。\n'
            '托盘和网关分别启动，不修改系统登录设置。')
        self.instructions.hide()
        self.setting.toggled.connect(self.instructions.setVisible)
        self.setting.toggled.connect(self.auto_check.setVisible)
        layout.addWidget(self.setting)
        layout.addWidget(self.auto_check)
        layout.addWidget(self.instructions)
        self.quit = QPushButton('退出托盘，保留网关')
        self.quit.clicked.connect(QApplication.quit)
        layout.addWidget(self.quit)
        for button in self.window.findChildren(QPushButton):
            button.setAutoDefault(False)
        self.received.connect(self.completed)
        self.update_result.connect(self.updated)
        self.registration_result.connect(self.registered)
        self.render(self.current)
        self.timer = QTimer(self)
        self.timer.timeout.connect(self.panel)
        self.timer.start(15000)
        self.watcher = QFileSystemWatcher(self)
        self.watcher.fileChanged.connect(self.panel)
        self.last_record = None
        self.panel()

    def activated(self, reason):
        if reason in (QSystemTrayIcon.Trigger, QSystemTrayIcon.DoubleClick):
            self.show()

    def show(self):
        self.window.show()
        self.window.raise_()
        self.window.activateWindow()
        self.refresh()

    def show_settings(self):
        self.setting.setChecked(True)
        self.show()
        self.auto_check.setFocus()

    def show_version(self):
        self.show()
        self.check_button.setFocus()

    def auto_changed(self, enabled):
        if enabled:
            self.refresh()

    def panel(self):
        available = QSystemTrayIcon.isSystemTrayAvailable()
        if available != self.tray.isVisible():
            self.tray.setVisible(available)
        if not available and not self.window.isVisible():
            self.window.show()
        try:
            info = self.manager.record.stat()
            record = info.st_ino, info.st_mtime_ns
            if not self.watcher.files():
                self.watcher.addPath(str(self.manager.record))
        except OSError:
            record = 0
        if record != self.last_record:
            self.last_record = record
            self.generation += 1
            self.message.setText('更新和维护操作需在本机命令行确认。')
            self.render(Status('正在检查网关', '控制记录已变化'))
            if self.auto_check.isChecked():
                self.refresh()
        elif not self.running and self.current.origin and time.time() - self.current.checked > 120:
            self.render(Status(self.current.label, '上次核验已过期，请重新检查连接。',
                               self.current.instance, self.current.version, self.current.mode))

    def probe(self):
        if not self.registering:
            self.refresh(probe=True)

    def refresh(self, *, probe=False):
        if self.running:
            if not probe or self.probing:
                return
            self.generation += 1
        self.probing = probe
        self.running = True
        generation = self.generation
        threading.Thread(target=lambda: self.received.emit(generation, snapshot(self.manager, probe=probe)), daemon=True).start()

    def completed(self, generation, result):
        if generation == self.generation:
            self.render(result)

    def render(self, state):
        self.current = state
        self.running = False
        self.tray.setIcon(icon(bool(state.origin)))
        self.title.setText(state.label)
        self.tray.setToolTip(state.label + ' · ' + state.detail + '\nCodex　' + state.desktop_detail)
        self.heading.setText(state.label)
        stamp = time.strftime('%H:%M:%S', time.localtime(state.checked)) if state.checked else '未核验'
        self.details.setText(f'私网　{state.detail}\nCodex　{state.desktop_detail}\n\n版本　{state.version}\n启动方式　{state.mode}\n'
                             f'已启用接入　{state.entries if state.entries is not None else "未知"}\n'
                             f'私网核验　{stamp}\n{state.origin}')
        self.render_registration()
        for action in (self.copy, self.copy_button):
            action.setEnabled(bool(state.origin))
            action.setToolTip('复制核验过的地址' if state.origin else '请先通过私网映射检查')

    def render_registration(self):
        state = self.current
        for action in (self.register_action, self.register_button):
            action.setEnabled(state.can_register and not self.registering)
        text = ''
        if self.registering:
            text = '正在核验本机启动入口…'
        elif state.registered and state.desktop == '未连接':
            text = '已登记。工作结束后，请正常退出 Codex，再从已登记入口打开。'
        elif state.can_register:
            text = '只登记以后的启动入口，当前窗口和任务保持不变。'
        self.registration.setText(text)
        self.registration.setVisible(bool(text))

    def register(self):
        if self.registering or not self.current.can_register:
            return
        self.registering = True
        generation, instance = self.generation, self.current.instance
        self.render_registration()
        self.window.show()
        self.window.raise_()
        def worker():
            try:
                register_desktop(self.manager, instance)
            except Exception:
                self.registration_result.emit(generation, False)
            else:
                self.registration_result.emit(generation, True)
        threading.Thread(target=worker, daemon=True).start()

    def registered(self, generation, ok):
        self.registering = False
        if generation != self.generation:
            self.render_registration()
            return
        # Discard older status probes, including those started while registering.
        self.generation += 1
        self.running = False
        self.message.setText('已登记，当前窗口不受影响。' if ok else
                             '未确认登记。请核对本机 Codex 安装和启动入口，再检查连接。')
        self.refresh()

    def copy_origin(self):
        if self.current.origin and 0 <= time.time() - self.current.checked <= 120:
            QApplication.clipboard().setText(self.current.origin)
        else:
            self.refresh()

    def check_update(self):
        self.check_button.setEnabled(False)
        self.message.setText('正在检查签名清单…')
        def worker():
            try:
                from bridge.features.releases.desktop import gateway_release
                release = gateway_release(self.manager.directory, download=False)
                text = '稳定版本 ' + release['tag'] + '，安装需在本机确认。'
            except Exception:
                text = '更新检查失败，当前版本保持不变。'
            self.update_result.emit(text)
        threading.Thread(target=worker, daemon=True).start()

    def updated(self, text):
        self.message.setText(text)
        self.check_button.setEnabled(True)


def run(manager):
    if sys.platform.startswith('linux') and not (os.environ.get('WAYLAND_DISPLAY') or os.environ.get('DISPLAY')
                                                  or os.environ.get('QT_QPA_PLATFORM')):
        raise ValueError('没有图形会话，请使用 manage.py status')
    app = QApplication(['Code Assitant'])
    app.setQuitOnLastWindowClosed(False)
    if not manager.directory.is_dir():
        raise ValueError('请先指定有效的网关配置目录')
    name = 'assitant-' + hashlib.sha256(str(manager.config).encode()).hexdigest()[:24]
    lock = QLockFile(str(manager.directory / 'tray.lock'))
    if not lock.tryLock(0):
        client = QLocalSocket()
        client.connectToServer(name)
        if not client.waitForConnected(1500):
            raise ValueError('托盘实例尚未就绪，请稍后重试')
        client.disconnectFromServer()
        return 0
    server = QLocalServer()
    server.setSocketOptions(QLocalServer.UserAccessOption)
    QLocalServer.removeServer(name)
    if not server.listen(name):
        raise ValueError('无法建立只限当前用户的托盘入口')
    tray = Tray(manager)
    def raise_window():
        while server.hasPendingConnections():
            server.nextPendingConnection().deleteLater()
        tray.show()
    server.newConnection.connect(raise_window)
    # Without a panel, closing the visible window must also exit the shell.
    tray.window.finished.connect(lambda _: None if QSystemTrayIcon.isSystemTrayAvailable() else app.quit())
    return app.exec()
