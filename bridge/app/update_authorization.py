"""Respond to authenticated mobile update checks from the local tray only."""
import re
import threading

from PySide6.QtCore import Qt, QTimer, Signal
from PySide6.QtWidgets import (QDialog, QFrame, QHBoxLayout, QLabel, QPushButton,
                               QScrollArea, QVBoxLayout, QWidget)

from bridge.features.releases.desktop import ApprovalError, authorization_rows, change_grant


class UpdateAuthorization(QDialog):
    finished_work = Signal(object, str)
    names = {'android': 'Android', 'harmony': 'HarmonyOS'}

    def __init__(self, directory, parent):
        super().__init__(parent)
        self.directory = directory
        self.busy = False
        self.waiting = None
        self.rows = None
        self.actions = {}
        self.setWindowTitle('版本更新授权')
        self.setMinimumWidth(460)
        self.resize(490, 350)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(22, 20, 22, 18)
        layout.setSpacing(12)
        head = QHBoxLayout()
        head.addWidget(self.label('版本更新授权', 'heading'), 1)
        self.reload = self.button('检查设备', self.refresh)
        head.addWidget(self.reload)
        layout.addLayout(head)
        layout.addWidget(self.label('只允许你认识的设备使用本机签名。官方签名版 Android 无需授权。'))
        self.list = QScrollArea()
        self.list.setFrameShape(QFrame.NoFrame)
        self.list.setWidgetResizable(True)
        self.list.setAccessibleName('设备更新请求')
        self.list.setStyleSheet('QScrollArea, QWidget#requests { background: transparent; }')
        layout.addWidget(self.list, 1)
        self.status = self.label('正在检查设备…', 'body')
        layout.addWidget(self.status)
        layout.addWidget(self.button('关闭', self.reject), 0, Qt.AlignRight)
        self.finished_work.connect(self.complete)
        self.timer = QTimer(self)
        self.timer.timeout.connect(self.refresh)
        self.timer.start(4000)
        self.finished.connect(self.timer.stop)
        self.refresh()

    @staticmethod
    def label(text, role='muted'):
        widget = QLabel(text)
        widget.setTextFormat(Qt.PlainText)
        widget.setObjectName(role)
        widget.setWordWrap(True)
        return widget

    @staticmethod
    def button(text, callback, role=''):
        button = QPushButton(text)
        button.setAutoDefault(False)
        button.setObjectName(role)
        button.setCursor(Qt.PointingHandCursor)
        button.clicked.connect(callback)
        return button

    def reject(self):
        if not self.busy:
            super().reject()

    def refresh(self):
        self.run_job()

    def run_job(self, change=None):
        if change:
            if not self.list.isEnabled():
                return
            self.list.setEnabled(False)
            self.reload.setEnabled(False)
            self.status.show()
            self.status.setText('正在撤销授权…' if change[2] else '正在核验本机签名…')
        if self.busy:
            if change:
                self.waiting = change  # Keep a click that coincided with a read-only refresh.
            return
        self.busy = True

        def work():
            message = ''
            if change:
                platform, device, grant, seen = change
                try:
                    change_grant(self.directory, platform, device, revoke_id=grant, request_seen=seen)
                    message = '已撤销授权。' if grant else '已允许。请在设备上重新检查更新。'
                except ApprovalError as exc:
                    message = str(exc)
                except Exception:
                    message = '未确认授权结果，请重新检查设备。'
            try:
                rows = authorization_rows(self.directory)
            except Exception:
                rows, message = None, '无法读取设备，请重新检查。'
            self.finished_work.emit(rows, message)
        threading.Thread(target=work, daemon=True).start()

    def complete(self, rows, message):
        self.busy = False
        self.reload.setEnabled(True)
        self.list.setEnabled(rows is not None)
        if self.waiting:
            change, self.waiting = self.waiting, None
            if rows and change in rows:
                self.run_job(change)
                return
            message = '请求已变化，请重新核对设备。'
        if message or rows != self.rows:
            self.status.setText(message)
            self.status.setVisible(bool(message))
        if rows is None or rows == self.rows:
            if rows is None:
                self.rows = None
            return
        self.rows = rows
        self.actions.clear()
        content = QWidget()
        content.setObjectName('requests')
        layout = QVBoxLayout(content)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(10)
        for row in rows:
            platform, device, grant, seen = row
            if platform not in self.names or not re.fullmatch('[a-f0-9]{16}', device):
                continue
            card = QFrame()
            card.setObjectName('section')
            line = QHBoxLayout(card)
            line.setContentsMargins(16, 14, 16, 14)
            info = QVBoxLayout()
            name = self.names[platform]
            info.addWidget(self.label(name + ('  ·  已授权' if grant else '  ·  请求签名更新'), 'title'))
            info.addWidget(self.label('设备编号  ' + device))
            line.addLayout(info, 1)
            title = '撤销授权' if grant else '允许'
            action = self.button(title, lambda checked=False, item=row: self.run_job(item),
                                 'stop' if grant else 'primary')
            action.setAccessibleName(f'{title} {name} {device}')
            self.actions[platform, device] = action
            line.addWidget(action)
            layout.addWidget(card)
        if not self.actions:
            layout.addStretch()
            for text, role in (('暂无设备请求', 'title'), ('在手机或平板的“版本更新”页点“检查更新”。', 'muted')):
                label = self.label(text, role)
                label.setAlignment(Qt.AlignCenter)
                layout.addWidget(label)
        layout.addStretch()
        self.list.setWidget(content)
