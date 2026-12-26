"""Windows overview and secondary pages. Qt is confined to the local tray."""
from PySide6.QtCore import Qt, QPointF, QRectF, QSize
from PySide6.QtGui import QColor, QIcon, QPainter, QPainterPath, QPen, QPixmap, QPalette
from PySide6.QtWidgets import (QApplication, QCheckBox, QDialog, QFrame, QGridLayout,
                               QHBoxLayout, QLabel, QPushButton, QScrollArea,
                               QSizePolicy, QStackedWidget, QVBoxLayout, QWidget)

from . import tray
from .desktop_health import NAMES


def glyph(key, color, size=20):
    """Small geometric application and action marks, drawn at device scale."""
    pm = QPixmap(size * 3, size * 3)
    pm.fill(Qt.transparent)
    with QPainter(pm) as p:
        p.setRenderHint(QPainter.Antialiasing)
        p.scale(size * 3 / 24, size * 3 / 24)
        c = QColor(color)
        p.setPen(QPen(c, 1.9, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin))
        p.setBrush(Qt.NoBrush)

        def path(*args):
            v = QPainterPath(QPointF(*args[0]))
            for pt in args[1:]:
                v.lineTo(*pt)
            p.drawPath(v)

        def dot(x, y, r=2):
            p.drawEllipse(QPointF(x, y), r, r)

        if key == 'codex':
            p.drawRoundedRect(QRectF(2.5, 4, 19, 16), 4, 4)
            path((7, 9), (10, 12), (7, 15))
            path((13, 15), (17, 15))
        elif key == 'deepseek':
            path((2, 11), (7, 16), (12, 9), (16, 12), (21, 5), (21, 11))
            v = QPainterPath(QPointF(21, 11))
            v.cubicTo(18, 22, 6, 22, 2, 11)
            p.drawPath(v)
        elif key == 'claude':
            p.translate(12, 12)
            for _ in range(6):
                path((-9, 0), (9, 0))
                p.rotate(30)
        elif key == 'zcode':
            path((4, 5), (20, 5), (4, 19), (20, 19))
            path((7, 12), (17, 12))
        elif key == 'antigravity':
            path((3, 19), (12, 4), (21, 19), (12, 14), (3, 19))
        elif key == 'network':
            path((12, 8), (12, 12), (5, 12), (5, 15))
            path((12, 12), (19, 12), (19, 15))
            for x,y in ((12,5), (5,18), (19,18)):
                dot(x, y, 2.7)
        elif key == 'copy':
            p.drawRoundedRect(QRectF(8, 8, 13, 13), 3, 3)
            path((5, 16), (3, 16), (3, 3), (16, 3), (16, 5))
        elif key == 'refresh':
            p.drawArc(QRectF(4, 4, 16, 16), 40 * 16, 275 * 16)
            path((20, 3), (20, 8), (15, 8))
        elif key == 'settings':
            for y,x in ((5, 8), (12, 16), (19, 9)):
                path((3, y), (x-2.3, y))
                dot(x, y, 2.3)
                path((x+2.3, y), (21, y))
        elif key == 'diagnose':
            path((2, 12), (6, 12), (10, 4), (14, 20), (18, 12), (22, 12))
        elif key == 'back':
            path((10, 5), (3, 12), (10, 19))
            path((3, 12), (21, 12))
        elif key == 'update':
            path((12, 4), (12, 16))
            path((6, 10), (12, 16), (18, 10))
            path((4, 16), (4, 20), (20, 20), (20, 16))
        elif key == 'info':
            dot(12, 12, 9)
            path((12, 11), (12, 16))
            dot(12, 7.5, .25)
        elif key == 'shield':
            path((12, 2), (20, 5), (19, 15), (12, 22), (5, 15), (4, 5), (12, 2))
            path((8, 11), (11, 14), (16, 9))
    pm.setDevicePixelRatio(3)
    return QIcon(pm)


def label(text='', role='body', wrap=False):
    widget = QLabel(text)
    widget.setObjectName(role)
    widget.setWordWrap(wrap)
    widget.setTextFormat(Qt.PlainText)
    return widget


def button(caption, callback, role='normal', tip=''):
    widget = QPushButton(caption)
    widget.setAutoDefault(False)
    widget.setCursor(Qt.PointingHandCursor)
    widget.setObjectName(role)
    if tip:
        widget.setToolTip(tip)
    widget.clicked.connect(callback)
    return widget


def line():
    item = QFrame()
    item.setObjectName('line')
    item.setFixedHeight(1)
    return item


def row(parent, *children, spacing=10):
    layout = QHBoxLayout()
    layout.setSpacing(spacing)
    for child in children:
        if child is None:
            layout.addStretch()
        elif isinstance(child, QVBoxLayout):
            layout.addLayout(child)
        else:
            layout.addWidget(child)
    parent.addLayout(layout)
    return layout


def surface(layout):
    block = QFrame()
    block.setObjectName('surface')
    inner = QVBoxLayout(block)
    inner.setContentsMargins(19, 16, 19, 17)
    inner.setSpacing(13)
    layout.addWidget(block)
    return inner


def scroll(stack):
    page = QScrollArea()
    page.setWidgetResizable(True)
    page.setFrameShape(QFrame.NoFrame)
    page.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
    container = QWidget()
    container.setObjectName('canvas')
    layout = QVBoxLayout(container)
    layout.setSpacing(15)
    layout.setContentsMargins(23, 0, 23, 8)
    page.setWidget(container)
    stack.addWidget(page)
    return layout


class Switch(QCheckBox):
    # Keep native toggle, tab, space and accessibility behavior.
    def __init__(self, caption):
        super().__init__(caption)
        self.setCursor(Qt.PointingHandCursor)
        self.setMinimumHeight(32)
        self.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Fixed)
        self.colors = {}

    def hitButton(self, pos):
        return self.rect().contains(pos)

    def sizeHint(self):
        return QSize(self.fontMetrics().horizontalAdvance(self.text()) + 72, 32)

    def paintEvent(self, event):
        if not self.colors:
            return super().paintEvent(event)
        with QPainter(self) as painter:
            painter.setRenderHint(QPainter.Antialiasing)
            if not self.isEnabled():
                painter.setOpacity(.58)
            if self.hasFocus():
                painter.setPen(QPen(QColor(self.colors['deepseek']), 1.5))
                painter.drawRoundedRect(QRectF(self.rect()).adjusted(1, 1, -1, -1), 8, 8)
            painter.setPen(QColor(self.colors['ink']))
            painter.drawText(self.rect().adjusted(4, 0, -55, 0), Qt.AlignLeft | Qt.AlignVCenter, self.text())
            left, mid = self.width() - 44, self.height() / 2
            painter.setPen(Qt.NoPen)
            painter.setBrush(QColor(self.colors['accent' if self.isChecked() else 'dotneutral']))
            painter.drawRoundedRect(QRectF(left, mid - 10, 39, 20), 10, 10)
            painter.setBrush(QColor(self.colors['selectedText'] if self.isChecked() else '#ffffff'))
            painter.drawEllipse(QPointF(left + (29 if self.isChecked() else 10), mid), 7, 7)


class Address(QLabel):
    def __init__(self):
        super().__init__()
        self.setTextFormat(Qt.PlainText)
        self.setObjectName('address')
        self.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Preferred)
        self.origin = ''

    def show_value(self, origin, hint):
        self.origin = origin
        self.setWordWrap(not origin)
        self.setToolTip(origin)
        self.setAccessibleDescription(origin or hint)
        if origin:
            self.fit()
        else:
            self.setText(hint)

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.fit()

    def fit(self):
        if self.origin:
            available = self.contentsRect().width()
            self.setText(self.fontMetrics().elidedText(self.origin, Qt.ElideMiddle, max(1, available - 4)))


class AppButton(QPushButton):
    """A checkable native button with a separate, non-color-only status label."""
    def __init__(self, key, choose):
        super().__init__()
        self.key = key
        self.setCheckable(True)
        self.setAutoDefault(False)
        self.setObjectName('appPill')
        self.setCursor(Qt.PointingHandCursor)
        self.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Fixed)
        self.setMinimumHeight(44)
        self.setAccessibleName(NAMES[key])
        self.clicked.connect(lambda: choose(key))
        self.tone = 'neutral'
        self.title = NAMES[key]
        self.colors = {}

    def sizeHint(self):
        return QSize(self.fontMetrics().horizontalAdvance(self.title) + 62, 44)

    def minimumSizeHint(self):
        return self.sizeHint()

    def display(self, card, selected, colors):
        self.colors = colors
        self.title = card.name
        self.setChecked(selected)
        self.tone = card.tone
        self.setToolTip(f'{card.name} · {card.label}')
        self.setAccessibleName(card.name + '，' + card.label)
        self.setAccessibleDescription('查看这项应用的接入详情')
        self.updateGeometry()
        self.update()

    def paintEvent(self, event):
        super().paintEvent(event)
        if not self.colors:
            return
        chosen = self.isChecked()
        color = self.colors['selectedText'] if chosen else self.colors['ink']
        mark = color if chosen else self.colors[self.key]
        with QPainter(self) as p:
            p.setRenderHint(QPainter.Antialiasing)
            width = p.fontMetrics().horizontalAdvance(self.title)
            x = int((self.width() - width - 40) / 2)
            y = self.height() // 2
            p.drawPixmap(x, y - 10, glyph(self.key, mark).pixmap(QSize(20, 20), 3))
            p.setPen(QColor(color))
            p.drawText(x + 26, 0, width + 3, self.height(), Qt.AlignLeft | Qt.AlignVCenter, self.title)
            p.setPen(Qt.NoPen)
            dot = self.colors[('active' if chosen else 'dot') + self.tone]
            p.setBrush(QColor(dot))
            p.drawEllipse(QPointF(x + width + 37, y), 3.6, 3.6)


class AppStrip(QWidget):
    def __init__(self, choose):
        super().__init__()
        # A previous wide grid must not set the scroll area's minimum width.
        # Resize to the viewport first, then measure each column's longest label.
        self.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Fixed)
        self.grid = QGridLayout(self)
        self.grid.setContentsMargins(0, 0, 0, 0)
        self.grid.setSpacing(8)
        self.buttons = {key: AppButton(key, choose) for key in NAMES}
        for item in self.buttons.values():
            item.setParent(self)
            item.hide()
        self.keys = ()
        self.arrangement = None

    def populate(self, cards, selected, colors):
        self.keys = tuple(card.key for card in cards)
        for card in cards:
            self.buttons[card.key].display(card, card.key == selected, colors)
        self.reflow()

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.reflow()

    def reflow(self):
        if not self.keys:
            return
        sizes = [self.buttons[k].sizeHint().width() for k in self.keys]
        for cols in (len(sizes), 3, 2, 1):
            need = sum(max(sizes[index::cols]) for index in range(cols))
            if need + self.grid.spacing() * (cols - 1) <= self.width():
                break
        if self.arrangement == (self.keys, cols):
            return
        self.arrangement = self.keys, cols
        for i, widget in enumerate(self.buttons.values()):
            self.grid.removeWidget(widget)
            widget.setVisible(widget.key in self.keys)
            self.grid.setColumnStretch(i, 0)
        for i, key in enumerate(self.keys):
            self.grid.addWidget(self.buttons[key], i // cols, i % cols)
            self.grid.setColumnStretch(i % cols, 1)
        self.updateGeometry()


class OverviewLayout:
    """The layout is shared by the Windows source tray and the portable shell."""
    def build_window(self):
        self.dsh_button = None
        self.window = QDialog()
        self.window.setWindowTitle('Code Assitant · 电脑网关')
        self.window.setWindowIcon(tray.icon(True))
        self.window.setMinimumSize(515, 410)
        available = QApplication.primaryScreen().availableGeometry()
        self.window.resize(min(718, available.width()-28), min(642, available.height()-58))
        main = QVBoxLayout(self.window)
        main.setContentsMargins(0, 0, 0, 0)
        main.setSpacing(0)
        top = QWidget()
        header = QHBoxLayout(top)
        header.setContentsMargins(25, 20, 24, 18)
        header.setSpacing(12)
        self.brand = label()
        self.brand.setPixmap(tray.icon(True).pixmap(46, 46))
        header.addWidget(self.brand)
        title = QVBoxLayout()
        title.setSpacing(1)
        self.title_label = label('电脑网关', 'heading')
        title.addWidget(self.title_label)
        self.version = label('Code Assitant', 'muted')
        title.addWidget(self.version)
        header.addLayout(title)
        header.addStretch()
        self.heading = label()
        header.addWidget(self.heading)
        self.setting = button('设置', self.show_settings, 'tool')
        self.back = button('返回', self.home_page, 'tool')
        self.back.hide()
        header.addWidget(self.setting)
        header.addWidget(self.back)
        main.addWidget(top)
        self.pages = QStackedWidget()
        main.addWidget(self.pages, 1)

        home = scroll(self.pages)
        net = surface(home)
        self.net_icon = label()
        self.network_state = label()
        self.verify_button = button('重新核验', self.refresh, 'text', '重新核验私网地址和系统转发')
        row(net, self.net_icon, label('Tailscale 私网', 'title'), self.network_state, None, self.verify_button)
        self.address = Address()
        self.address.setAccessibleName('手机连接地址或私网状态')
        self.copy_button = button('复制地址', self.copy_origin, 'primary')
        addresses = row(net, self.address, self.copy_button)
        addresses.setStretch(0, 1)
        self.network_note = label('', 'muted', True)
        net.addWidget(self.network_note)

        apps = surface(home)
        self.app_count = label('', 'muted')
        self.check_apps = button('检查应用', self.check_applications, 'text', '重新核对本机的安装和接入状态')
        row(apps, label('应用接入', 'title'), self.app_count, None, self.check_apps)
        self.strip = AppStrip(self.choose)
        apps.addWidget(self.strip)
        apps.addWidget(line())

        self.app_title = label('', 'subtitle')
        self.desktop_state = label()
        self.action = button('', self.application_action, 'primary')
        self.probe_button = button('检查连接', self.application_details)
        self.manage_button = button('停用接入', self.disable_application, 'text')
        self.manage_button.setToolTip('仅关闭此项手机访问，保留原客户端')
        row(apps, self.app_title, self.desktop_state, None, self.manage_button, spacing=9)
        self.facts = []
        values = QHBoxLayout()
        values.setSpacing(12)
        for n in range(3):
            if n:
                divider = QFrame()
                divider.setObjectName('line')
                divider.setFixedSize(1, 34)
                values.addWidget(divider, 0, Qt.AlignVCenter)
            box = QVBoxLayout()
            box.setSpacing(3)
            name, value = label('', 'muted'), label('', 'fact')
            self.facts.append((name, value))
            box.addWidget(name)
            box.addWidget(value)
            values.addLayout(box, 1)
        apps.addLayout(values)
        self.guide_box = QFrame()
        self.guide_box.setObjectName('hint')
        guide = QHBoxLayout(self.guide_box)
        guide.setContentsMargins(12, 9, 12, 9)
        guide.setSpacing(9)
        self.guide_icon = label()
        self.guide = label('', 'guide', True)
        self.guide_code = label('', 'code')
        self.guide_code.setTextInteractionFlags(Qt.TextSelectableByMouse | Qt.TextSelectableByKeyboard)
        guide.addWidget(self.guide_icon, 0, Qt.AlignVCenter)
        guide.addWidget(self.guide, 1)
        guide.addWidget(self.guide_code)
        apps.addWidget(self.guide_box)
        self.message = label('', 'muted', True)
        self.message.setAccessibleName('操作结果')
        actions = row(apps, self.message, self.action, self.probe_button)
        actions.setStretch(0, 1)
        home.addStretch()

        settings = scroll(self.pages)
        settings.setSpacing(10)
        options = surface(settings)
        options.addWidget(label('常规', 'title'))
        self.login_check = Switch('登录 Windows 时启动网关')
        self.login_check.setVisible(self.portable)
        options.addWidget(self.login_check)
        self.auto_check = Switch('自动检查网关与应用状态')
        self.auto_check.setChecked(True)
        self.auto_check.toggled.connect(self.auto_changed)
        options.addWidget(self.auto_check)
        options.addWidget(label('自动检查只读取已有状态。登记、启用或重载接入需要你主动操作。', 'muted', True))
        tools = surface(settings)
        self.test_network = button('测试当前网络', self.start_network_test)
        row(tools, label('网络诊断', 'title'), None, self.test_network)
        self.network_report = label('测量这台电脑到 Tailscale 中继的延迟和 UDP 可用性。', 'muted', True)
        self.network_report.setAccessibleName('电脑网络测试结果')
        tools.addWidget(self.network_report)
        self.check_button = button('更新网关' if self.portable else '检查更新', self.check_update)
        release = surface(settings)
        row(release, label('版本更新', 'title'), None, self.check_button)
        self.update_note = label('检查签名并安装更新。任务未结束时保留当前版本，空闲时可能重启网关。'
                                 if self.portable else '检查已发布的签名版本。', 'muted', True)
        release.addWidget(self.update_note)
        self.stop_button = None
        if self.portable:
            stop = surface(settings)
            self.stop_button = button('停止网关并退出', self.stop_gateway, 'stop')
            row(stop, label('停止服务', 'title'), None, self.stop_button)
            stop.addWidget(label('停止时会断开移动端并撤销本次临时转发。系统 Tailscale 会继续运行。', 'muted', True))
        for group in (options, tools, release):
            group.setSpacing(10)
        settings.addStretch()

        history = QWidget()
        records = QVBoxLayout(history)
        records.setContentsMargins(23, 0, 23, 8)
        records.setSpacing(13)
        self.copy_log = button('复制诊断摘要', self.copy_diagnostics)
        self.log_title = label('最近状态与错误', 'title')
        row(records, self.log_title, None, self.copy_log)
        self.log_area = QScrollArea()
        self.log_area.setFrameShape(QFrame.NoFrame)
        self.log_area.setWidgetResizable(True)
        self.log_area.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.log_area.setAccessibleName('最近状态与错误')
        body = QWidget()
        body.setObjectName('canvas')
        self.log_rows = QVBoxLayout(body)
        self.log_rows.setContentsMargins(0, 0, 5, 0)
        self.log_rows.setSpacing(9)
        self.log_area.setWidget(body)
        records.addWidget(self.log_area, 1)
        self.rendered_events = None
        records.addWidget(label('仅保留本次打开托盘以来的 30 条记录，不包含私网地址、账号、进程编号和对话。', 'muted', True))
        self.pages.addWidget(history)
        footer = QWidget()
        self.footer = QHBoxLayout(footer)
        self.footer.setContentsMargins(17, 3, 17, 10)
        self.footer.setSpacing(3)
        self.diagnostics = button('诊断记录', self.show_diagnostics, 'subtle')
        self.authorize_button = button('更新授权', self.authorize_updates, 'subtle', '管理移动设备的本机签名授权')
        self.quit = button('退出托盘', QApplication.quit, 'subtle', '保留网关和私网转发')
        self.footer.addWidget(self.diagnostics)
        self.footer.addWidget(self.authorize_button)
        self.footer.addStretch()
        self.footer.addWidget(self.quit)
        main.addWidget(footer)
        self.menu.insertAction(self.authorize_action, self.menu.addAction('诊断记录', self.show_diagnostics))
        self.menu.setSeparatorsCollapsible(True)
        self.window.rejected.connect(self.reset_page)

    def display_log(self):
        events = self.journal.entries(self.log_area_name)
        current = (self.log_area_name, events, tuple(c.name for c in self.cards.values()))
        if current == self.rendered_events:
            return
        self.rendered_events = current
        self.log_title.setText((self.log_area_name + ' · ' if self.log_area_name else '') + '最近状态与错误')
        self.copy_log.setEnabled(bool(events))
        while self.log_rows.count():
            item = self.log_rows.takeAt(0)
            if item.widget():
                item.widget().hide()
                item.widget().deleteLater()
        if not events:
            self.log_rows.addWidget(label('暂时没有状态记录。', 'muted'))
        destinations = {card.name: card.key for card in self.cards.values()}
        for stamp, area, code, state, note in events:
            entry = surface(self.log_rows)
            entry.setContentsMargins(15, 10, 15, 12)
            entry.setSpacing(5)
            info = label(f'{area}  ·  {state}', 'body', True)
            info.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Preferred)
            heading = row(entry, label(stamp, 'muted'), info)
            heading.setStretch(1, 1)
            if code:
                issue = label(code, 'code')
                issue.setTextInteractionFlags(Qt.TextSelectableByKeyboard | Qt.TextSelectableByMouse)
                heading.addWidget(issue)
            if area in destinations:
                key = destinations[area]
                link = button('查看', lambda checked=False, k=key: self.visit_application(k), 'text')
                link.setAccessibleName('查看 ' + area + ' 的当前状态')
                heading.addWidget(link)
            if note:
                entry.addWidget(label(note, 'muted', True))
        self.log_rows.addStretch()

    def apply_theme(self, *_):
        dark = QApplication.palette().color(QPalette.Window).lightness() < 128
        bg, paper, ink, muted, stroke, accent, soft, hover, chip, selected, white, warn, tint, danger, quiet = (
            ('#14191e','#20272e','#f2f5f7','#b2c1cb','#35424a','#77dbbf','#1b413d','#31434a','#29343d',
             '#78e1c4','#102d29','#ffd29a','#493724','#ffb0a6','#91a5b4') if dark else
            ('#f4f6f8','#ffffff','#182831','#536675','#dce4e9','#076452','#e2f5ef','#e7efef','#f0f4f6',
             '#115f51','#ffffff','#874408','#fff1dd','#a32a2a','#768996'))
        self.colors = dict(ink=ink, selectedText=white, codex=accent, deepseek='#87b4ff' if dark else '#305bc2',
            claude='#ffa780' if dark else '#b74926', zcode='#96b2ff' if dark else '#385897',
            antigravity='#c4b0ff' if dark else '#745aaf', dotok='#139572', dotwarning='#de801a',
            dotpending='#4783dc', dotneutral=quiet, activeok='#0b5f46' if dark else '#74f3c1',
            activewarning='#8d3907' if dark else '#ffcb79', activepending='#224d83' if dark else '#abd6ff',
            activeneutral='#405957' if dark else '#c5ddd8', warn=warn, accent=accent)
        self.window.setStyleSheet(f"""
            QDialog, QStackedWidget, QScrollArea, QWidget#canvas {{background:{bg}; color:{ink};}}
            QLabel, QCheckBox {{color:{ink}; background:transparent; font-size:10pt;}}
            QFrame#surface {{background:{paper}; color:{ink}; border:1px solid {stroke}; border-radius:18px;}}
            QFrame#line {{background:{stroke};}}
            QFrame#hint {{background:{chip}; border-radius:10px;}}
            QFrame#hint[attention="true"] {{background:{tint};}}
            QLabel#heading {{font-size:17pt; font-weight:700;}}
            QLabel#title {{font-size:12pt; font-weight:600;}}
            QLabel#subtitle {{font-size:11pt; font-weight:600;}}
            QLabel#muted, QLabel#guide, QLabel#code {{font-size:9.5pt; color:{muted};}}
            QLabel#code {{font-size:9pt; color:{warn}; font-weight:600;}}
            QFrame#hint[attention="true"] QLabel#guide {{color:{warn};}}
            QLabel#address {{background:{chip}; border-radius:10px; padding:9px 12px; font-size:10.5pt;}}
            QLabel#fact {{font-size:10.5pt; font-weight:600;}}
            QLabel#ok, QLabel#attention, QLabel#neutral, QLabel#pending {{
                font-size:9pt; font-weight:600; padding:0; border-radius:13px;
            }}
            QLabel#ok {{background:{soft}; color:{accent};}}
            QLabel#neutral {{background:{chip}; color:{muted};}}
            QLabel#pending {{background:{'#263b57' if dark else '#eaf2fe'}; color:{self.colors['deepseek']};}}
            QLabel#attention {{background:{tint}; color:{warn};}}
            QCheckBox {{spacing:9px; min-height:26px;}}
            QPushButton {{background:{paper}; color:{ink}; font-size:10pt; border:1px solid {stroke};
                border-radius:10px; padding:7px 14px; min-height:20px;}}
            QPushButton#primary {{background:{selected}; color:{white}; border-color:{selected}; font-weight:600;}}
            QPushButton#tool {{border-radius:17px; padding:6px 14px;}}
            QPushButton#text, QPushButton#subtle, QPushButton#stop {{
                padding:4px 8px; border:1px solid transparent; color:{accent}; background:transparent; font-size:9.5pt;}}
            QPushButton#subtle {{color:{muted}; padding:6px 9px;}}
            QPushButton#stop {{color:{danger};}}
            QPushButton#appPill {{background:{chip}; border-radius:22px; border:1px solid {chip};
                padding:0; font-size:10pt; font-weight:600;}}
            QPushButton:hover, QPushButton#appPill:hover, QPushButton#subtle:hover, QPushButton#text:hover,
            QPushButton#tool:hover, QPushButton#stop:hover {{background:{hover};}}
            QPushButton#primary:hover {{background:{'#a0efd6' if dark else '#0c705f'};}}
            QPushButton#appPill:checked {{background:{selected}; border-color:{selected};}}
            QPushButton:pressed {{background:{soft};}}
            QPushButton:focus, QPushButton#appPill:focus, QPushButton#primary:focus, QPushButton#tool:focus,
            QPushButton#subtle:focus, QPushButton#text:focus, QPushButton#stop:focus {{
                border:2px solid {'#b6c9ff' if dark else '#4274c4'};}}
            QPushButton:disabled, QPushButton#primary:disabled, QPushButton#text:disabled,
            QPushButton#subtle:disabled, QPushButton#stop:disabled {{
                background:{chip}; color:{quiet}; border-color:transparent;}}
            QScrollBar:vertical {{background:transparent; width:8px; margin:4px 0;}}
            QScrollBar::handle:vertical {{background:{stroke}; min-height:24px; border-radius:4px;}}
            QScrollBar::add-line:vertical, QScrollBar::sub-line:vertical {{height:0px;}}
        """)
        for widget, key, color in ((self.diagnostics,'diagnose',muted), (self.authorize_button,'shield',muted),
                                   (self.setting,'settings',ink), (self.back,'back',ink),
                                   (self.copy_button,'copy',white), (self.copy_log,'copy',ink),
                                   (self.verify_button,'refresh',accent), (self.check_apps,'refresh',accent),
                                   (self.check_button,'update',ink)):
            widget.setIcon(glyph(key, color, 17))
            widget.setIconSize(QSize(17, 17))
        self.net_icon.setPixmap(glyph('network', accent, 21).pixmap(QSize(21, 21), 3))
        for item in self.login_check, self.auto_check:
            item.colors = self.colors
            item.update()
        if self.cards:
            for item in self.heading, self.network_state:
                self.badge(item, item.text(), item.objectName())
            self.address.fit()
            self.display_selected()
