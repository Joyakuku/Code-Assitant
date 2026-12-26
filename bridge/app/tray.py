"""Optional, local-only Qt shell. The gateway never imports Qt."""
from dataclasses import replace
import hashlib
import math
import os
import sys
import threading
import time

from PySide6.QtCore import QFileSystemWatcher, QObject, QLockFile, QTimer, Signal, Qt
from PySide6.QtGui import QIcon, QPainter, QPixmap, QColor, QPen, QPalette
from PySide6.QtNetwork import QLocalServer, QLocalSocket
from PySide6.QtWidgets import (QApplication, QDialog, QLabel, QMenu, QPushButton,
                               QCheckBox, QFrame, QHBoxLayout, QSystemTrayIcon, QVBoxLayout)
from .console import DshStatus, Status, dsh_status, network_report, register_desktop, snapshot, watch_snapshot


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
    network_result = Signal(str)
    dsh_result = Signal(int, str, object)

    def __init__(self, manager):
        super().__init__()
        self.manager = manager
        self.running = False
        self.probing = False
        self.generation = 0
        self.registering = False
        self.watch_until = 0.0
        self.watch_timer = QTimer(self)
        self.watch_timer.timeout.connect(self.watch_tick)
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
        self.authorize_action = self.menu.addAction('版本更新授权', self.authorize_updates)
        self.menu.addAction('托盘设置', self.show_settings)
        self.menu.addSeparator()
        self.quit_action = self.menu.addAction('退出托盘（网关继续运行）', QApplication.quit)
        self.tray.setContextMenu(self.menu)
        self.tray.activated.connect(self.activated)
        self.menu.aboutToShow.connect(self.refresh)
        self.build_window()
        self.apply_theme()
        QApplication.instance().paletteChanged.connect(self.apply_theme)
        self.received.connect(self.completed)
        self.update_result.connect(self.updated)
        self.registration_result.connect(self.registered)
        self.network_result.connect(self.show_network_test)
        self.render(self.current)
        self.timer = QTimer(self)
        self.timer.timeout.connect(self.panel)
        self.timer.start(15000)
        self.watcher = QFileSystemWatcher(self)
        self.watcher.fileChanged.connect(self.panel)
        self.last_record = None
        self.panel()

    def build_window(self):
        self.window = QDialog()
        self.window.setWindowTitle('Code Assitant · 电脑网关')
        self.window.setMinimumWidth(456)
        self.window.resize(504, 500)
        layout = QVBoxLayout(self.window)
        layout.setContentsMargins(22, 20, 22, 18)
        layout.setSpacing(14)

        def label(text='', role='body', wrap=False):
            widget = QLabel(text)
            widget.setObjectName(role)
            widget.setTextFormat(Qt.PlainText)
            widget.setWordWrap(wrap)
            return widget

        def button(text, callback, role=''):
            widget = QPushButton(text)
            widget.setObjectName(role)
            widget.clicked.connect(callback)
            widget.setCursor(Qt.PointingHandCursor)
            widget.setAutoDefault(False)
            return widget

        def section(title):
            frame = QFrame()
            frame.setObjectName('section')
            content = QVBoxLayout(frame)
            content.setContentsMargins(17, 15, 17, 15)
            content.setSpacing(10)
            row = QHBoxLayout()
            heading = label(title, 'title')
            row.addWidget(heading)
            row.addStretch()
            badge = label()
            row.addWidget(badge)
            content.addLayout(row)
            layout.addWidget(frame)
            return content, badge, heading

        header = QHBoxLayout()
        header.setSpacing(12)
        self.brand = label()
        header.addWidget(self.brand)
        identity = QVBoxLayout()
        identity.setSpacing(3)
        identity.addWidget(label('电脑网关', 'heading'))
        self.version = label('Code Assitant', 'muted')
        identity.addWidget(self.version)
        header.addLayout(identity)
        header.addStretch()
        self.header = header
        self.heading = label()
        header.addWidget(self.heading, 0, Qt.AlignVCenter)
        layout.addLayout(header)

        private, self.network_state, _ = section('Tailscale 私网')
        self.address = label('', 'address', True)
        self.address.setTextInteractionFlags(Qt.TextSelectableByMouse | Qt.TextSelectableByKeyboard)
        self.address.setAccessibleName('手机连接地址')
        private.addWidget(self.address)
        actions = QHBoxLayout()
        self.network_note = label('', 'muted', True)
        actions.addWidget(self.network_note, 1)
        self.verify_button = button('重新核验', self.refresh)
        self.verify_button.setAccessibleName('重新核验 Tailscale 私网')
        self.verify_button.setToolTip('重新检查本机网关、Tailscale 身份和私网转发')
        actions.addWidget(self.verify_button)
        self.copy_button = button('复制地址', self.copy_origin)
        actions.addWidget(self.copy_button)
        private.addLayout(actions)

        desktop, self.desktop_state, _ = section('Codex 桌面端')
        self.details = label('', 'body', True)
        desktop.addWidget(self.details)
        self.registration = label('', 'muted', True)
        desktop.addWidget(self.registration)
        controls = QHBoxLayout()
        self.register_button = button('登记启动入口', self.register, 'primary')
        self.probe_button = button('检查连接', self.probe)
        controls.addWidget(self.register_button)
        controls.addWidget(self.probe_button)
        controls.addStretch()
        desktop.addLayout(controls)
        self.dsh_button = None
        if sys.platform.startswith('linux'):
            self.dsh_serial = 0
            self.dsh_checked = 0.0
            self.dsh_instance = ''
            dsh, self.dsh_badge, self.dsh_title = section('DeepSeek Harness')
            line = QHBoxLayout()
            self.dsh_note = label('', 'muted', True)
            line.addWidget(self.dsh_note, 1)
            self.dsh_button = button('检查连接', self.check_dsh)
            self.dsh_button.setToolTip('只检查当前接入，不启动 DSH 或修改插件')
            line.addWidget(self.dsh_button)
            dsh.addLayout(line)
            self.dsh_result.connect(self.dsh_completed)
            self.probe_button.setAccessibleName('检查 Codex 桌面端连接')
        self.message = label('', 'muted', True)
        layout.addWidget(self.message)

        self.options = QFrame()
        self.options.setObjectName('section')
        self.settings_layout = QVBoxLayout(self.options)
        self.settings_layout.setContentsMargins(16, 14, 16, 14)
        self.settings_layout.setSpacing(10)
        self.auto_check = QCheckBox('自动检查接入状态' if self.dsh_button is not None else '实例变更时自动检查连接')
        self.auto_check.setChecked(True)
        self.auto_check.toggled.connect(self.auto_changed)
        self.settings_layout.addWidget(self.auto_check)
        network = QHBoxLayout()
        self.test_network = button('测试当前网络', self.start_network_test)
        self.test_network.setToolTip('通过 Tailscale 检测电脑到中继的延迟和 UDP 可用性。手机到电脑的延迟请在手机设置中测试。')
        self.network_report = label('测试电脑到 Tailscale 中继的网络。', 'muted', True)
        self.network_report.setAccessibleName('电脑网络测试结果')
        network.addWidget(self.test_network)
        network.addWidget(self.network_report, 1)
        self.settings_layout.addLayout(network)
        self.instructions = label('退出托盘后，网关仍会运行。使用 manage.py 管理已登记的网关。', 'muted', True)
        self.settings_layout.addWidget(self.instructions)
        self.check_button = button('检查网关更新', self.check_update)
        self.settings_layout.addWidget(self.check_button, 0, Qt.AlignLeft)
        self.options.hide()
        layout.addWidget(self.options)
        layout.addStretch()
        self.footer = QHBoxLayout()
        self.setting = button('设置', self.toggle_settings, 'subtle')
        self.setting.setCheckable(True)
        self.footer.addWidget(self.setting)
        self.authorize_button = button('更新授权', self.authorize_updates, 'subtle')
        self.authorize_button.setToolTip('管理 Android 与鸿蒙设备的本机签名授权')
        self.footer.addWidget(self.authorize_button)
        self.footer.addStretch()
        self.quit = button('退出托盘', QApplication.quit, 'subtle')
        self.quit.setToolTip('保留后台网关和私网转发')
        self.footer.addWidget(self.quit)
        layout.addLayout(self.footer)

    def apply_theme(self, *_):
        dark = QApplication.palette().color(QPalette.Window).lightness() < 128
        bg, surface, border, ink, muted, hover, accent, strong, tint, warm, warning, disabled = (
            ('#161c23', '#202832', '#394552', '#edf4fc', '#b4c1d0', '#2d3945', '#76e0c3',
             '#126751', '#193f38', '#ffcd85', '#483722', '#8593a2') if dark else
            ('#f3f6f8', '#ffffff', '#dbe2e7', '#182b39', '#516578', '#eaf0f4', '#10634f',
             '#116b56', '#e2f4ed', '#8b5008', '#fff1d8', '#798997'))
        self.window.setStyleSheet(f"""
            QDialog {{ background: {bg}; }}
            QLabel, QCheckBox {{ color: {ink}; background: transparent; }}
            QFrame#section {{ background: {surface}; border: 1px solid {border}; border-radius: 14px; }}
            QLabel#heading {{ font-size: 17pt; font-weight: 700; }}
            QLabel#title {{ font-size: 11pt; font-weight: 600; }}
            QLabel#body, QLabel#address, QCheckBox {{ font-size: 10pt; }}
            QLabel#address {{ background: {bg}; border-radius: 6px; padding: 9px; }}
            QLabel#muted {{ color: {muted}; font-size: 9.5pt; }}
            QLineEdit, QComboBox {{ background: {surface}; color: {ink}; border: 1px solid {border};
                                    border-radius: 7px; padding: 7px 9px; font-size: 10pt; min-height: 18px; }}
            QLineEdit:focus, QComboBox:focus {{ border-color: {accent}; }}
            QLabel#ok, QLabel#attention, QLabel#neutral {{
                padding: 4px 10px; border-radius: 10px; font-weight: 600; font-size: 9pt;
            }}
            QLabel#ok {{ color: {accent}; background: {tint}; }}
            QLabel#attention {{ color: {warm}; background: {warning}; }}
            QLabel#neutral {{ color: {muted}; background: {bg}; }}
            QPushButton {{ background: {surface}; color: {ink}; border: 1px solid {border};
                          border-radius: 7px; padding: 7px 13px; font-size: 10pt; min-height: 18px; }}
            QPushButton#subtle, QPushButton#stop {{ background: transparent; border-color: transparent; }}
            QPushButton#subtle {{ color: {muted}; }}
            QPushButton#stop {{ color: {'#ffaaa2' if dark else '#ab3937'}; }}
            QPushButton:hover, QPushButton#subtle:hover, QPushButton#stop:hover,
            QPushButton:checked {{ background: {hover}; }}
            QPushButton#primary {{ background: {strong}; color: white; border-color: {strong}; }}
            QPushButton#primary:hover {{ background: #167d66; }}
            QPushButton:focus {{ border: 2px solid {accent}; padding: 6px 12px; }}
            QPushButton:pressed, QPushButton#primary:pressed {{ background: #11473d; color: white; }}
            QPushButton:disabled, QPushButton#primary:disabled {{
                background: {bg}; color: {disabled}; border-color: {border}; }}
        """)

    @staticmethod
    def badge(widget, text, role):
        widget.setText(text)
        if widget.objectName() != role:
            widget.setObjectName(role)
            widget.style().unpolish(widget)
            widget.style().polish(widget)

    def toggle_settings(self, checked):
        self.options.setVisible(checked)
        self.setting.setText('收起设置' if checked else '设置')
        self.window.resize(self.window.width(), self.window.sizeHint().height())

    def activated(self, reason):
        if reason in (QSystemTrayIcon.Trigger, QSystemTrayIcon.DoubleClick):
            self.show()

    def show(self):
        self.window.show()
        self.window.raise_()
        self.window.activateWindow()
        self.refresh()
        if self.dsh_button is not None and time.monotonic() - self.dsh_checked >= 15:
            self.check_dsh(refresh=False)

    def show_settings(self):
        self.setting.setChecked(True)
        self.toggle_settings(True)
        self.show()
        self.auto_check.setFocus()

    def show_version(self):
        self.show_settings()
        self.check_button.setFocus()

    def authorize_updates(self):
        from .update_authorization import UpdateAuthorization
        panel = UpdateAuthorization(self.manager.directory, self.window)
        panel.exec()
        panel.deleteLater()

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
            self.message.clear()
            self.render(Status('正在检查网关', '控制记录已变化'))
            if self.auto_check.isChecked():
                self.refresh()
        elif not self.running and self.current.origin and not 0 <= time.time() - self.current.checked <= 120:
            self.render(replace(self.current, origin='', checked=0,
                                detail='上次核验已过期，请点击“重新核验”。'))
            if self.window.isVisible():
                self.refresh()

        if (self.dsh_button is not None and self.window.isVisible() and self.auto_check.isChecked()
                and time.monotonic() - self.dsh_checked >= 30):
            self.check_dsh(refresh=False)

    def check_dsh(self, *, refresh=True):
        instance = self.current.instance
        if not instance or not self.dsh_button.isEnabled():
            return
        self.dsh_serial += 1
        serial = self.dsh_serial
        self.dsh_button.setEnabled(False)
        self.dsh_button.setText('检查中…')
        self.badge(self.dsh_badge, '检查中', 'neutral')
        self.dsh_note.setText('正在核对本机接入…')

        def read():
            result = dsh_status(self.manager, instance, refresh=refresh)
            self.dsh_result.emit(serial, instance, result)
        threading.Thread(target=read, daemon=True).start()

    def dsh_completed(self, serial, instance, result):
        if serial != self.dsh_serial or instance != self.current.instance:
            return
        self.dsh_checked = time.monotonic()
        if instance and result.label == '状态未知':
            result = replace(result, title=self.dsh_title.text())
        self.dsh_title.setText(result.title)
        self.dsh_note.setText(result.detail)
        role = {'已连接': 'ok', '未连接': 'attention', '待重载': 'attention'}.get(result.label, 'neutral')
        self.badge(self.dsh_badge, result.label, role)
        self.dsh_button.setAccessibleName(f'检查 {result.title} 连接')
        self.dsh_button.setText('检查连接')
        self.dsh_button.setEnabled(bool(instance))

    def start_network_test(self):
        if not self.test_network.isEnabled():
            return
        self.test_network.setEnabled(False)
        self.network_report.setText('正在测试电脑到中继的网络…')

        def worker():
            try:
                result = network_report()
            except Exception:
                result = '网络测试未完成，请重试。'
            self.network_result.emit(result)

        try:
            threading.Thread(target=worker, daemon=True).start()
        except RuntimeError:
            self.show_network_test('网络测试未启动，请重试。')

    def show_network_test(self, result):
        self.network_report.setText(result)
        self.test_network.setEnabled(True)
        if self.options.isVisible():
            self.window.resize(self.window.width(), self.window.sizeHint().height())

    def probe(self):
        if not self.registering:
            self.refresh(probe=True)

    def refresh(self, *, probe=False, watch=False):
        if self.registering:
            return
        if self.running:
            if not probe or self.probing:
                return
            self.generation += 1
        self.probing = probe
        if probe:
            self.probe_button.setText('正在检查…')
            self.probe_button.setEnabled(False)
        self.running = True
        self.verify_button.setEnabled(False)
        self.verify_button.setText('核验中…' if not watch else '重新核验')
        generation, previous = self.generation, self.current
        def read():
            state = watch_snapshot(self.manager, previous) if watch else snapshot(self.manager, probe=probe)
            self.received.emit(generation, state)
        threading.Thread(target=read, daemon=True).start()

    def completed(self, generation, result):
        if generation == self.generation:
            self.render(result)
            if (self.dsh_button is not None and self.window.isVisible()
                    and time.monotonic() - self.dsh_checked >= 15):
                self.check_dsh(refresh=False)

    def render(self, state):
        self.current = state
        if self.dsh_button is not None and (not state.instance or self.dsh_instance != state.instance):
            self.dsh_instance = state.instance
            self.dsh_serial += 1
            self.dsh_completed(self.dsh_serial, state.instance, DshStatus())
            self.dsh_checked = float('-inf')
        self.running = False
        self.verify_button.setText('重新核验')
        self.verify_button.setEnabled(not self.registering)
        self.tray.setIcon(icon(bool(state.origin)))
        self.title.setText(state.label)
        self.tray.setToolTip(state.label + ' · ' + state.detail + '\nCodex　' + state.desktop_detail)
        self.brand.setPixmap(icon(bool(state.instance)).pixmap(44, 44))
        self.version.setText(f'Code Assitant   {state.version}   ·   {state.mode}' if state.instance else 'Code Assitant')
        self.version.setToolTip(f'已启用 {state.entries} 个接入' if state.entries is not None else '')
        self.badge(self.heading, '运行中' if state.instance else state.label, 'ok' if state.instance else 'neutral')
        stamp = time.strftime('%H:%M:%S', time.localtime(state.checked)) if state.checked else ''
        local = state.mode == '本机模式'
        self.badge(self.network_state, '已核验' if state.origin else '仅本机' if local else '待核验',
                   'ok' if state.origin else 'neutral')
        self.address.setText(state.origin or state.detail)
        self.network_note.setText(f'手机连接地址   ·   {stamp} 核验' if state.origin else
                                  '私网就绪后自动连接' if local else '核验通过后可复制手机连接地址')
        repair = state.desktop in ('需退出 Codex', '需重新登记')
        self.watch_until = time.monotonic() + state.watch_seconds if state.watch_seconds else 0.0
        if self.watch_until:
            self.watch_timer.start(1000)
        else:
            self.watch_timer.stop()
        if repair:
            self.badge(self.desktop_state, '登记已失效', 'attention')
        elif self.watch_until:
            self.badge(self.desktop_state, '等待启动', 'neutral')
        else:
            role = {'已连接': 'ok', '未连接': 'attention'}.get(state.desktop, 'neutral')
            self.badge(self.desktop_state, state.desktop, role)
        if state.registered and self.message.text().startswith('未确认登记'):
            self.message.clear()
        self.details.setText('启动入口指向其他网关' if repair else
                             '已登记，下次启动将自动接入' if state.registered else '尚未登记启动入口')
        self.details.setVisible(repair or state.registered is not None)
        self.probe_button.setText('检查连接')
        self.probe_button.setEnabled(not self.registering)
        self.render_registration()
        for action in (self.copy, self.copy_button):
            action.setEnabled(bool(state.origin))
            action.setToolTip('复制已核验的地址' if state.origin else '请先通过私网映射检查')

    def watch_tick(self):
        if not self.watch_until:
            return
        remaining = math.ceil(self.watch_until - time.monotonic())
        if remaining <= 0:
            self.watch_timer.stop()
            self.watch_until = 0.0
            self.badge(self.desktop_state, '正在核对', 'neutral')
            self.registration.setText('正在核对连接结果，已登记的启动入口会保留。')
            self.refresh()
            return
        self.watch_label(remaining)
        if remaining % 5 == 0:
            self.refresh(watch=True)

    def watch_label(self, remaining):
        self.registration.setText(f'现在可以从 Windows 开始菜单打开 Codex。自动检测剩余 '
                                  f'{remaining // 60:02}:{remaining % 60:02}。')

    def render_registration(self):
        state = self.current
        repair = state.desktop in ('需退出 Codex', '需重新登记')
        caption = '重新登记' if repair else '登记启动入口'
        for action in (self.register_action, self.register_button):
            action.setEnabled(state.can_register and not self.registering)
            action.setText('正在登记…' if self.registering else caption)
        self.register_button.setVisible(state.can_register or self.registering)
        text = ''
        if self.registering:
            self.badge(self.desktop_state, '正在登记', 'neutral')
            self.details.setText('请等登记完成后再打开 ChatGPT 或 Codex' if sys.platform == 'win32'
                                 else '请等登记完成后再打开 Codex')
            self.details.show()
            text = ('正在核验启动组件。看到 5 分钟倒计时后，就可以打开 Codex。'
                    if sys.platform == 'win32' else '正在核验启动入口，请稍候。')
        elif state.desktop == '等待迁移':
            text = '已保留原登记。请在工作结束后完全退出 ChatGPT 或 Codex，等网关显示“等待启动”后再打开，无需重新登记。'
        elif state.desktop == '需退出 Codex':
            text = '请先保存工作并完全退出 ChatGPT 或 Codex，然后点击“检查连接”。原进程退出后即可重新登记。'
        elif state.desktop == '需重新登记':
            text = '请保持 ChatGPT 和 Codex 关闭，点击“重新登记”。看到“等待启动”后再打开桌面应用。'
        elif self.watch_until:
            self.registration.show()
            self.watch_label(state.watch_seconds)
            return
        elif state.registered and state.desktop == '未连接':
            text = ('点击“检查连接”可开始 5 分钟自动检测。若登记时 Codex 已在运行，请保存工作后退出并从开始菜单重开。'
                    if sys.platform == 'win32' else '请从已登记的入口打开 Codex。如果登记时已在运行，请在工作结束后正常退出并重开。')
        elif state.can_register:
            text = '登记后，下次从系统入口打开 Codex 时会自动接入。当前任务不受影响。'
        elif state.desktop == '未启用':
            text = '请先启用本机的 Codex 桌面接入。'
        self.registration.setText(text)
        self.registration.setVisible(bool(text))

    def register(self):
        if self.registering or not self.current.can_register:
            return
        self.generation += 1
        self.running = False
        self.registering = True
        self.verify_button.setEnabled(False)
        self.message.clear()
        self.probe_button.setEnabled(False)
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
            self.probe_button.setEnabled(not self.running or not self.probing)
            self.refresh()
            return
        # Discard older status probes, including those started while registering.
        self.generation += 1
        self.running = False
        self.message.setText('' if ok else '未确认登记。请先核对最新状态。若 Codex 已提前打开，请保存工作并完全退出后再登记。')
        self.registration.setText('正在复核登记结果，请稍候。')
        self.refresh()

    def copy_origin(self):
        if self.current.origin and 0 <= time.time() - self.current.checked <= 120:
            QApplication.clipboard().setText(self.current.origin)
            self.copy_button.setText('已复制')
            QTimer.singleShot(1800, lambda: self.copy_button.setText('复制地址'))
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


def run(manager, *, factory=Tray, wait_for_exit=False):
    if sys.platform.startswith('linux') and not (os.environ.get('WAYLAND_DISPLAY') or os.environ.get('DISPLAY')
                                                  or os.environ.get('QT_QPA_PLATFORM')):
        raise ValueError('没有图形会话，请使用 manage.py status')
    app = QApplication(['Code Assitant'])
    app.setQuitOnLastWindowClosed(False)
    if not manager.directory.is_dir():
        raise ValueError('请先指定有效的网关配置目录')
    name = 'assitant-' + hashlib.sha256(str(manager.config).encode()).hexdigest()[:24]
    lock = QLockFile(str(manager.directory / 'tray.lock'))
    if not lock.tryLock(15000 if wait_for_exit else 0):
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
    tray = factory(manager)
    def raise_window():
        while server.hasPendingConnections():
            server.nextPendingConnection().deleteLater()
        tray.show()
    server.newConnection.connect(raise_window)
    # Without a panel, closing the visible window must also exit the shell.
    tray.window.finished.connect(lambda _: None if QSystemTrayIcon.isSystemTrayAvailable() else app.quit())
    return app.exec()
