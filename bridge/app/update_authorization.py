"""Local-only mobile update grants for the computer tray."""
import re
import threading

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import (QComboBox, QDialog, QFileDialog, QHBoxLayout, QLabel,
                               QLineEdit, QMessageBox, QPushButton, QVBoxLayout)

from bridge.features.releases.desktop import change_grant, device_rows


class UpdateAuthorization(QDialog):
    finished_work = Signal(object, str)
    names = {'android': 'Android', 'harmony': 'HarmonyOS'}

    def __init__(self, directory, parent):
        super().__init__(parent)
        self.directory = directory
        self.busy = False
        self.setWindowTitle('版本更新授权')
        self.setMinimumWidth(480)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(22, 20, 22, 20)
        layout.setSpacing(12)

        def label(text, role='muted'):
            widget = QLabel(text)
            widget.setTextFormat(Qt.PlainText)
            widget.setObjectName(role)
            widget.setWordWrap(True)
            layout.addWidget(widget)
            return widget

        label('版本更新授权', 'heading')
        label('允许指定设备使用这台电脑签名更新。官方签名版 Android 无需授权。')
        label('已授权和最近 15 分钟检查更新的设备', 'body')
        devices = QHBoxLayout()
        self.list = QComboBox()
        self.list.setAccessibleName('更新设备')
        self.reload = QPushButton('刷新')
        devices.addWidget(self.list, 1)
        devices.addWidget(self.reload)
        layout.addLayout(devices)
        form = QHBoxLayout()
        self.platform = QComboBox()
        self.platform.setAccessibleName('设备系统')
        for key, name in self.names.items():
            self.platform.addItem(name, key)
        self.device = QLineEdit()
        self.device.setAccessibleName('16 位设备编号')
        self.device.setPlaceholderText('输入手机更新页的 16 位设备编号')
        form.addWidget(self.platform)
        form.addWidget(self.device, 1)
        layout.addLayout(form)
        self.hint = label('')
        self.status = label('', 'body')
        buttons = QHBoxLayout()
        self.close_button = QPushButton('关闭')
        self.apply = QPushButton()
        for button in (self.apply, self.close_button, self.reload):
            button.setAutoDefault(False)
            button.setCursor(Qt.PointingHandCursor)
        buttons.addWidget(self.close_button)
        buttons.addStretch()
        buttons.addWidget(self.apply)
        layout.addLayout(buttons)
        self.close_button.clicked.connect(self.reject)
        self.reload.clicked.connect(lambda: self.run_job())
        self.list.currentIndexChanged.connect(self.selected)
        self.platform.currentIndexChanged.connect(self.update_action)
        self.device.textChanged.connect(self.update_action)
        self.apply.clicked.connect(self.confirm)
        self.finished_work.connect(self.complete)
        self.run_job()

    def reject(self):
        if not self.busy:
            super().reject()

    def selected(self):
        item = self.list.currentData()
        if item:
            self.platform.setCurrentIndex(self.platform.findData(item[0]))
        self.device.setText(item[1] if item else '')
        self.status.clear()
        self.update_action()

    def update_action(self):
        item = self.list.currentData()
        revoke = bool(item and item[2])
        self.device.setVisible(not item)
        self.platform.setVisible(not item)
        self.apply.setText('撤销授权' if revoke else '选择签名配置并授权…')
        self.apply.setObjectName('stop' if revoke else 'primary')
        self.apply.style().unpolish(self.apply)
        self.apply.style().polish(self.apply)
        self.apply.setEnabled(not self.busy and bool(re.fullmatch('[0-9a-fA-F]{16}', self.device.text().strip())))
        self.hint.setText('撤销后，设备将无法继续使用这台电脑签名更新。' if revoke else
                          '请核对设备编号，用 HDC 仅连接该设备，再选择鸿蒙签名配置 JSON。'
                          if self.platform.currentData() == 'harmony' else
                          '请先核对设备编号，再选择与原安装包签名一致的 Android 本机配置 JSON。')

    def confirm(self):
        if self.busy or not self.apply.isEnabled():
            return
        platform, device = self.platform.currentData(), self.device.text().strip().lower()
        item = self.list.currentData()
        revoke = item[2] if item else None
        profile = None
        if not revoke:
            profile, _ = QFileDialog.getOpenFileName(self, '选择可信的本机签名配置', '', 'JSON (*.json)')
            if not profile:
                return
        question = '撤销本机签名授权？' if revoke else '允许此设备使用本机签名更新？请仅使用自己信任的配置和工具。'
        if QMessageBox.question(self, '确认更新授权', f'{self.names[platform]}    {device}\n\n{question}',
                                QMessageBox.Yes | QMessageBox.No, QMessageBox.No) == QMessageBox.Yes:
            self.run_job((platform, device, profile, revoke))

    def run_job(self, change=None):
        if self.busy:
            return
        self.busy = True
        self.setEnabled(False)
        self.status.setText('正在核验授权…' if change else '正在读取设备…')

        def work():
            message = ''
            try:
                if change:
                    platform, device, profile, revoke = change
                    change_grant(self.directory, platform, device, profile=profile, revoke_id=revoke)
                    message = '已撤销授权。' if revoke else '已授权。请在设备上重新检查更新。'
                rows = device_rows(self.directory)
            except Exception:
                rows = None
                message = ('未确认结果，请刷新列表并核对设备、签名配置和工具。' if change else
                           '无法读取授权，请检查本机更新目录与验签环境。')
            self.finished_work.emit(rows, message)
        threading.Thread(target=work, daemon=True).start()

    def complete(self, rows, message):
        self.busy = False
        self.setEnabled(True)
        self.list.blockSignals(True)
        self.list.clear()
        self.list.addItem('手动输入设备编号')
        for platform, device, grant in rows or []:
            if platform in self.names and re.fullmatch('[0-9a-f]{16}', device):
                label = '已授权' if grant else '未授权'
                self.list.addItem(f'{self.names[platform]}   {device}   ·   {label}', (platform, device, grant))
        self.list.blockSignals(False)
        self.selected()
        self.status.setText(message)
