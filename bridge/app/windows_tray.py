"""Instance-bound Windows app controls. Opening a capsule never changes access."""
from __future__ import annotations
import threading
import time

from PySide6.QtCore import QSize, Qt, QTimer, Signal
from PySide6.QtWidgets import QApplication, QMessageBox, QSizePolicy

from . import console, desktop_health as health, tray
from .windows_layout import OverviewLayout, glyph


def request(manager, instance, value, timeout):
    info = manager.inspect()
    if not instance or info.get('instance') != instance:
        raise ValueError('本机实例已变化')
    return console._account_request(manager, info, value, timeout)


def read_overview(manager, previous, *, probe=False, watch=False, apps=False):
    observed = {}
    status = (console.watch_snapshot(manager, previous, observed=observed) if watch else
              console.snapshot(manager, probe=probe, observed=observed))
    if not status.instance or observed.get('instance') != status.instance:
        return status, {}
    # Share only this read's health inspection. The local RPC still checks its
    # owner before and after the call. Explicit checks never follow a successor.
    apps = apps and previous.instance == status.instance
    try:
        data = console._account_request(manager, observed,
                       {'action': 'checkDesktopOverview' if apps else 'desktopOverview'}, 15 if apps else 6)
        if (isinstance(data.get('runtime'), dict) and isinstance(data.get('inventory'), dict)
                and isinstance(data['inventory'].get('rows'), list)):
            return status, data
    except Exception:
        pass
    return status, {'inventory': {'state': 'unavailable', 'rows': []}}


_REPLIES = {
    'registered': ('', '已登记，等待打开 Codex。'),
    'enabled': ('', '已启用手机访问，正在核对应用通道。'),
    'disabled': ('', '已停用手机访问，原客户端保持运行。'),
    'connected': ('', '已核对连接。'),
    'closed': ('', '旧运行时已退出，可以重新打开 Codex。'),
    'pending': ('', '正在建立连接，请等待检查结果。'),
    'manual': ('DSH-MANUAL', '此接入由原客户端管理，请在其中重载插件。'),
    'changed': ('APP-CHANGED', '目标或确认已变化，请检查最新状态。'),
    'unavailable': ('GW-STATUS', '本机状态不可用，请检查网关。'),
    'blocked': ('APP-BUSY', '当前接入暂不可修改，请等任务或其他操作结束。'),
    'tasks': ('CDX-TASKS', '存在任务或待确认的操作，请先在原客户端核对。'),
    'locked': ('CDX-LOCK', '另一个启动或退出操作正在进行，请稍后检查。'),
    'children': ('CDX-CHILDREN', '运行时仍有工作进程，暂不回收。'),
    'unverified': ('CDX-UNVERIFIED', '无法确认原进程归属，已保留原记录。'),
    'unknown': ('APP-UNKNOWN', '未收到确定回执。正在核对状态，不会重复操作。'),
}


class WindowsTray(OverviewLayout, tray.Tray):
    action_done = Signal(object, str)
    portable = False

    def __init__(self, manager):
        self.selected = 'codex'
        self.cards = {}
        self.overview = {}
        self.journal = health.Journal()
        self.log_area_name = ''
        self.pending = None
        self.action_serial = 0
        self.notices = {}
        self.rechecks = 0
        self.app_follow_instance = ''
        self.refresh_requested = None
        self.read_started = 0
        super().__init__(manager)
        self.action_done.connect(self.action_completed)
        self.tray.setToolTip('Code Assitant · 电脑网关')
        self.timer.setInterval(15000)

    @staticmethod
    def badge(widget, text, role):
        tray.Tray.badge(widget, text, role)
        widget.setAlignment(Qt.AlignCenter)
        widget.setSizePolicy(QSizePolicy.Fixed, QSizePolicy.Fixed)
        widget.setFixedSize(widget.fontMetrics().horizontalAdvance(text) + 22, 26)

    def reset_page(self):
        self.set_page(0)

    def set_page(self, index):
        self.pages.setCurrentIndex(index)
        self.setting.setVisible(index == 0)
        self.back.setVisible(index != 0)
        self.title_label.setText(('电脑网关', '设置', '诊断记录')[index])
        self.window.setWindowTitle('Code Assitant · ' + self.title_label.text())
        if index == 2:
            self.display_log()
        if index == 0:
            self.setting.setFocus()
        else:
            self.back.setFocus()

    def home_page(self):
        self.set_page(0)

    def show_settings(self):
        self.set_page(1)
        self.show()

    def application_details(self):
        if self.selected == 'codex':
            self.probe()
        else:
            self._show_events(self.cards[self.selected].name)

    def show_diagnostics(self):
        self._show_events('')

    def _show_events(self, area):
        self.log_area_name = area
        self.set_page(2)
        self.log_area.verticalScrollBar().setValue(0)
        self.window.show()
        self.window.raise_()
        self.window.activateWindow()

    def show_version(self):
        self.show_settings()
        self.check_button.setFocus()

    def copy_diagnostics(self):
        report = self.journal.summary(self.log_area_name)
        if report:
            QApplication.clipboard().setText(report)
            self.copy_log.setText('已复制')
            QTimer.singleShot(1800, lambda: self.copy_log.setText('复制诊断摘要'))

    def show_network_test(self, result):
        if result.startswith('网络测试未'):
            self.journal.record('网络', 'NET-TEST', '测试未完成', '请检查系统 Tailscale 服务后重试。', repeat=True)
        self.network_report.setText(result)
        self.test_network.setEnabled(True)

    def authorize_updates(self):
        if not self.pending and not self.probing and self.current.instance:
            super().authorize_updates()

    def panel(self):
        before = self.last_record
        super().panel()
        if (self.window.isVisible() and self.auto_check.isChecked() and before == self.last_record
                and time.monotonic() - self.read_started > 12):
            self.refresh()

    def choose(self, key):
        if key not in self.cards:
            return
        if key != self.selected:
            self.rechecks = 0
            self.app_follow_instance = ''
        self.selected = key
        self.display_selected()

    def visit_application(self, key):
        self.home_page()
        self.choose(key)
        self.pages.currentWidget().ensureWidgetVisible(self.guide_box, 0, 12)

    def probe(self):
        if self.pages.currentIndex() != 0:
            self.home_page()
        if self.selected == 'codex':
            self.refresh(probe=True)
        else:
            self.check_applications()

    def check_applications(self):
        self.refresh(apps=True)

    def refresh(self, *, probe=False, watch=False, apps=False, follow=False):
        if self.pending:
            return
        if self.running:
            if (probe or apps) and not self.probing:
                self.refresh_requested = dict(probe=probe, apps=apps)
            return
        self.probing = probe or apps
        self.running = True
        if not follow:
            self.app_follow_instance = self.current.instance if apps else ''
            self.rechecks = 5 if self.probing else 0
            if self.probing:
                self.notices.pop(self.selected, None)
        self.read_started = time.monotonic()
        self.generation += 1
        serial, previous = self.generation, self.current
        self.sync_controls()
        self.verify_button.setText('核验中…' if not watch and not apps else '重新核验')
        if self.probing:
            (self.check_apps if apps else self.probe_button).setText('检查中…')

        def read():
            try:
                result = read_overview(self.manager, previous, probe=probe, watch=watch, apps=apps)
            except Exception:
                result = console.Status('无法核验实例', ''), {}
            self.received.emit(serial, result)

        try:
            threading.Thread(target=read, daemon=True, name='desktop-overview').start()
        except RuntimeError:
            self.completed(serial, (console.Status('无法核验实例', ''), {}))

    def completed(self, serial, result):
        if serial != self.generation:
            return
        status, overview = result
        self.render(status, overview)
        if self.refresh_requested:
            args, self.refresh_requested = self.refresh_requested, None
            self.refresh(**args)
        elif self.rechecks and status.instance and self.window.isVisible():
            inventory = self.overview.get('inventory', {})
            active_check = (self.app_follow_instance == status.instance and
                            inventory.get('followUp') is True and inventory.get('state') in ('fresh', 'stale'))
            if (active_check or inventory.get('state') == 'pending' or
                    self.cards['codex'].label in ('正在连接', '正在退出', '正在迁移')):
                self.rechecks -= 1
                QTimer.singleShot(1600, lambda: self._follow(serial, status.instance, active_check))
            else:
                self.rechecks = 0

    def _follow(self, serial, instance, active_check):
        if (serial == self.generation and self.current.instance == instance and self.window.isVisible()
                and not self.running and not self.pending):
            if active_check and self.app_follow_instance != instance:
                return
            self.refresh(watch=True, apps=active_check, follow=True)

    def render(self, status, overview=None):
        instance_changed = status.instance != self.current.instance
        if instance_changed or not status.instance:
            self.overview = {}
            self.notices.clear()
            self.app_follow_instance = ''
            self.rechecks = 0
            self.refresh_requested = None
        if overview is not None:
            self.overview = overview
        self.current = status
        self.running = self.probing = False
        self.tray.setIcon(tray.icon(bool(status.origin)))
        self.title.setText(status.label)
        self.badge(self.heading, '运行中' if status.instance else status.label, 'ok' if status.instance else 'neutral')
        self.version.setText(f'Code Assitant   {status.version}   ·   {status.mode}' if status.instance else 'Code Assitant')
        code, hint = health.network_issue(status)
        stamp = time.strftime('%H:%M:%S', time.localtime(status.checked)) if status.checked else ''
        self.address.show_value(status.origin, hint)
        self.verify_button.setText('重新核验')
        self.check_apps.setText('检查应用')
        self.network_note.setText(f'手机连接地址   ·   {stamp} 已核验' if status.origin else
                                  ('本机功能可用' if status.instance else '本机连接待核验') +
                                  ('   ·   ' + code if code else ''))
        self.badge(self.network_state, '已核验' if status.origin else
                   '仅本机' if status.mode == '本机模式' else '待核验',
                   'ok' if status.origin else 'attention' if code else 'neutral')
        self.tray.setToolTip(status.label + ' · ' + self.network_state.text() + '\nCodex   ' + status.desktop_detail)
        for item in (self.copy, self.copy_button):
            item.setEnabled(bool(status.origin))
            item.setToolTip('复制已核验的手机连接地址' if status.origin else '私网核验通过后可复制')
        if status.label != '正在检查网关':
            self.journal.record('网关', code, self.network_state.text() if status.instance else status.label, hint)
        if status.watch_seconds:
            self.watch_until = time.monotonic() + status.watch_seconds
            self.watch_timer.start(1000)
        else:
            self.watch_timer.stop()
            self.watch_until = 0
        try:
            if not isinstance(self.overview.get('inventory', {}), dict):
                raise ValueError('invalid inventory')
            entries = health.cards(status, self.overview)
        except (TypeError, ValueError, KeyError, AttributeError, OverflowError):
            self.overview = {}
            entries = health.cards(status, {})
            self.journal.record('应用', 'APP-FORMAT', '状态格式异常', '请检查网关与托盘版本是否一致。')
        self.cards = {c.key:c for c in entries}
        if self.selected not in self.cards:
            self.selected = 'codex'
        if self.overview.get('inventory', {}).get('state') == 'unavailable':
            self.journal.record('应用', 'APP-INVENTORY', '状态不可用', '请核对本机网关版本和权限。')
        if status.instance:
            for card in entries:
                self.journal.record(card.name, card.code, card.label, card.detail)
        warnings = sum(c.tone == 'warning' for c in entries) + bool(code)
        self.diagnostics.setText('诊断记录' + (f'  ·  {warnings}' if warnings else ''))
        self.diagnostics.setToolTip(f'当前有 {warnings} 项需要检查' if warnings else '查看最近的状态变化')
        if self.pages.currentIndex() == 2:
            self.display_log()
        self.display_selected()

    def watch_tick(self):
        remaining = max(0, int(self.watch_until - time.monotonic()))
        if self.selected == 'codex' and self.watch_until and self.cards['codex'].label == '等待启动':
            self.guide.setText(f'现在可以打开 Codex。自动检测剩余 {remaining // 60:02}:{remaining % 60:02}。')
        if not remaining:
            self.watch_timer.stop()
            self.watch_until = 0
            self.refresh()
        elif remaining % 3 == 0:
            self.refresh(watch=True)

    def display_selected(self):
        card = self.cards[self.selected]
        self.strip.populate(list(self.cards.values()), self.selected, self.colors)
        ready = sum(v.tone == 'ok' for v in self.cards.values())
        self.app_count.setText(f'{ready} 项已连接' if ready else '')
        self.app_title.setText(card.title)
        self.badge(self.desktop_state, card.label, 'attention' if card.tone == 'warning' else card.tone)
        for pair, fact in zip(self.facts, card.facts):
            pair[0].setText(fact[0])
            pair[1].setText(fact[1])
        self.guide.setText(card.detail)
        self.guide_code.setText(card.code)
        self.guide_code.setVisible(bool(card.code))
        self.guide_icon.setPixmap(glyph('info', self.colors['warn' if card.tone == 'warning' else 'accent'], 17)
                                  .pixmap(QSize(17,17), 3))
        self.guide_box.setProperty('attention', card.tone == 'warning')
        for widget in self.guide_box, self.guide:
            widget.style().unpolish(widget)
            widget.style().polish(widget)
        self.message.setText(self.notices.get(self.selected, ''))
        self.probe_button.setText('检查连接' if self.selected == 'codex' else '应用记录')
        self.action.setVisible(bool(card.primary))
        self.manage_button.setVisible(card.disable and card.primary != 'reclaim')
        self.action.setText({'register': '重新登记' if self.current.desktop == '需重新登记' else '登记启动入口',
                             'enable': '启用接入', 'reclaim':'回收旧运行时', 'connect':'连接 ' + card.name}.get(card.primary, ''))
        self.sync_controls()

    def sync_controls(self):
        if not self.cards:
            return
        free = not self.pending and not self.probing
        bound = bool(self.current.instance)
        self.verify_button.setEnabled(free and not self.running)
        self.check_apps.setEnabled(free and bound and not self.running)
        self.probe_button.setEnabled(self.selected != 'codex' or (free and bound and not self.running))
        self.register_action.setEnabled(free and self.cards['codex'].primary == 'register')
        self.register_action.setText('登记 Codex 启动入口' if free else '正在核验接入…')
        for widget in (self.action, self.manage_button, self.authorize_action, self.authorize_button):
            widget.setEnabled(free and bound)
        self.check_button.setEnabled(free and (bound or not self.portable))
        self.quit_action.setEnabled(not self.pending)
        self.quit.setEnabled(not self.pending)
        if self.stop_button:
            self.stop_button.setEnabled(free and bound)
        if hasattr(self, 'stop_action'):
            self.stop_action.setEnabled(free and bound)
        if hasattr(self, 'login'):
            self.login.setEnabled(free and self.login_available)
            self.login_check.setEnabled(free and self.login_available)

    def _begin(self, kind, key):
        if self.pending or self.probing or not self.current.instance:
            return None
        self.action_serial += 1
        self.generation += 1
        self.running = self.probing = False
        self.refresh_requested = None
        self.rechecks = 0
        self.app_follow_instance = ''
        self.pending = self.action_serial, self.current.instance, kind, key
        self.sync_controls()
        return self.pending

    def _release(self, token):
        if self.pending != token:
            return False
        self.pending = None
        self.sync_controls()
        return True

    def _confirm(self, caption, note):
        return QMessageBox.question(self.window, caption, note, QMessageBox.Yes | QMessageBox.No,
                                    QMessageBox.No) == QMessageBox.Yes

    def register(self):
        if self.pending or self.probing or self.cards['codex'].primary != 'register':
            return
        self.home_page()
        self.choose('codex')
        self.window.show()
        self.window.raise_()
        self._perform('register')

    def application_action(self):
        operation = self.cards[self.selected].primary
        if operation:
            self._perform(operation)

    def disable_application(self):
        if self.cards[self.selected].disable:
            self._perform('disable')

    def _perform(self, operation):
        key = self.selected
        card = self.cards[key]
        before = self.current.instance
        row = next((r for r in self.overview.get('inventory', {}).get('rows', []) if r.get('id') == key), {})
        value = None
        caption = note = ''
        if operation == 'reclaim':
            caption = '回收旧运行时'
            note = ('原桌面应用和适配器已退出，无法再查询进程内部的任务。'
                    '结束旧运行时会中断其中尚未完成的工作。网关会先检查身份、待处理操作和附属进程。'
                    '\n\n是否确认没有未完成的任务，并仅回收这一代运行时？')
            value = {'action':'reclaimDesktopRuntime', 'confirmation':self.overview['runtime'].get('confirmation'),
                     'confirmed':True, 'tasksConfirmed':True}
        elif operation in ('enable','disable','connect'):
            caption = {'enable':'启用接入', 'disable':'停用接入', 'connect':'连接应用'}[operation]
            note = {'disable':f'停止手机访问 {card.name}？桌面应用会保持运行。',
                    'enable':f'允许已授权的移动端访问 {card.name}？启用时可能启动本机应用或配置接入组件。',
                    'connect':f'现在连接 {card.name}？可能启动本机应用或配置接入组件。'}[operation]
            value = {'action':'changeDesktopAccess', 'provider':key, 'operation':operation,
                     'target':row.get('target'), 'confirmed':True}
        elif operation != 'register':
            return
        token = self._begin(operation, key)
        if not token:
            return
        if (caption and not self._confirm(caption, note)) or self.current.instance != before:
            self._release(token)
            self.refresh()
            return
        self.notices[key] = ('正在登记启动入口，请稍后打开 Codex。' if operation == 'register' else
                             '正在核对旧进程和任务…' if operation == 'reclaim' else '正在核验应用接入…')
        self.display_selected()

        def worker():
            try:
                self.require_owner(before)
                if operation == 'register':
                    console.register_desktop(self.manager, before)
                    result = 'registered'
                else:
                    result = request(self.manager, before, value, 30 if operation == 'reclaim' else 140).get('state')
                self.require_owner(before)
            except Exception:
                result = 'unknown'
            self.action_done.emit(token, result if type(result) is str and result in _REPLIES else 'unknown')

        try:
            threading.Thread(target=worker, daemon=True, name='confirmed-desktop-operation').start()
        except RuntimeError:
            self.action_completed(token, 'blocked')

    def require_owner(self, instance):
        info = self.manager.inspect()
        if info.get('instance') != instance or info.get('trial'):
            raise ValueError('网关实例已变化')

    def action_completed(self, token, result):
        if not self._release(token):
            return
        _, instance, action, key = token
        if self.current.instance == instance:
            code, message = _REPLIES[result]
            if action == 'reclaim' and result == 'disabled':
                code, message = 'CDX-DISABLED', '当前接入已停用，未回收运行时。'
            if result == 'unknown':
                code = 'CDX-UNKNOWN' if action == 'reclaim' else 'APP-UNKNOWN'
            self.notices[key] = message
            self.journal.record(health.NAMES[key], code, '操作反馈', message, repeat=True)
            self.message.setText(self.notices.get(self.selected, ''))
            self.rechecks = 5
            if action in ('enable', 'connect') and result in ('enabled', 'connected', 'pending'):
                self.app_follow_instance = instance
        # Re-read the result. Never resend an unacknowledged command.
        self.refresh(follow=True)

    def check_update(self):
        if not self.pending:
            self.check_button.setEnabled(False)
            self.update_note.setText('正在检查签名清单…')
            super().check_update()

    def updated(self, text):
        self.update_note.setText(text)
        self.check_button.setEnabled(not self.pending)
