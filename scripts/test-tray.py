"""Optional headless smoke and idle sampler. Does not touch the user's gateway."""
import argparse
import json
import os
from pathlib import Path
import statistics
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
os.environ['QT_QPA_PLATFORM'] = 'offscreen'


def main():
    from bridge.app.tray import QApplication, QTimer, Tray
    from bridge.app.upgrade import Coordinator
    parser = argparse.ArgumentParser()
    parser.add_argument('--seconds', type=int, default=30)
    args = parser.parse_args()
    app = QApplication(['tray-test'])
    app.setQuitOnLastWindowClosed(False)
    (ROOT/'.tmp').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT/'.tmp') as directory:
        manager = Coordinator(Path(directory)/'config.json')
        tray = Tray(manager)
        app.processEvents()
        tray.show_settings()
        assert tray.setting.isChecked() and tray.auto_check.isChecked()
        tray.auto_check.click()
        assert not tray.auto_check.isChecked()
        tray.show_version()
        tray.setting.click()
        tray.auto_check.setChecked(True)
        durations = []
        for _ in range(100):
            start = time.perf_counter()
            tray.menu.ensurePolished()
            tray.menu.sizeHint()
            tray.window.show()
            app.processEvents()
            tray.window.hide()
            durations.append(1000*(time.perf_counter()-start))
        tray.window.show()
        app.processEvents()
        # Drain pending window layout and font initialization before sampling.
        settle = time.monotonic() + 2
        while time.monotonic() < settle:
            app.processEvents()
            time.sleep(.025)
        cpu = time.process_time()
        start = time.monotonic()
        QTimer.singleShot(args.seconds * 1000, app.quit)
        app.exec()
        fraction = (time.process_time()-cpu) / (time.monotonic()-start)
        assert not tray.copy.isEnabled() and not tray.current.instance
        assert not list(Path(directory).iterdir())
        metrics = dict(mode='offscreen', idle=args.seconds, cpuPercent=round(100*fraction, 4),
                       showMs=[statistics.median(durations), sorted(durations)[94], max(durations)])
        if sys.platform == 'linux':
            metrics['privateKiB'] = sum(int(row.split()[1]) for row in
                Path('/proc/self/smaps_rollup').read_text().splitlines()
                if row.startswith(('Private_Clean:', 'Private_Dirty:')))
        print(json.dumps(metrics))
        from bridge.app.console import Status
        from unittest.mock import patch
        import threading
        testing, complete = threading.Event(), threading.Event()
        def network():
            testing.set()
            assert complete.wait(3)
            return '中继最低延迟 45 ms · UDP 可用'
        with patch('bridge.app.tray.network_report', side_effect=network) as report:
            tray.test_network.click()
            assert testing.wait(2) and not tray.test_network.isEnabled()
            tray.test_network.click()
            complete.set()
            deadline = time.monotonic() + 3
            while not tray.test_network.isEnabled() and time.monotonic() < deadline:
                app.processEvents()
                time.sleep(.005)
            assert tray.test_network.isEnabled() and '45 ms' in tray.network_report.text()
            report.assert_called_once_with()
        entered, release = threading.Event(), threading.Event()
        def register(target, instance):
            assert target is manager and instance == 'test'
            entered.set()
            assert release.wait(3)
        initial = Status('网关运行中', '未核验', 'test', desktop='未连接', registered=False)
        done = Status('网关运行中', '未核验', 'test', desktop='未连接', registered=True)
        with patch('bridge.app.tray.register_desktop', side_effect=register) as save, \
                patch('bridge.app.tray.snapshot', return_value=done) as read:
            tray.render(Status('网关运行中', '未核验', 'test', desktop='需退出 Codex'))
            assert tray.register_button.isHidden() and not tray.register_action.isEnabled()
            assert '完全退出' in tray.registration.text()
            tray.render(Status('网关运行中', '未核验', 'test', desktop='需重新登记', registered=False))
            assert tray.register_button.text() == '重新登记' and tray.register_button.isEnabled()
            tray.render(initial)
            assert tray.register_button.text() == '登记启动入口'
            assert tray.register_action.isEnabled() and not tray.copy.isEnabled()
            tray.register_button.click()
            assert entered.wait(3)
            assert '等登记完成' in tray.details.text()
            tray.refresh()
            read.assert_not_called()
            tray.register_action.trigger()
            assert not tray.register_button.isEnabled()
            release.set()
            deadline = time.monotonic() + 3
            while (tray.registering or tray.running) and time.monotonic() < deadline:
                app.processEvents()
                time.sleep(.005)
            save.assert_called_once()
            read.assert_called_once_with(manager, probe=False)
            assert tray.current == done and not tray.register_action.isEnabled()
            assert tray.desktop_state.text() == '未连接' and '已登记' in tray.details.text()
            tray.probe()
            deadline = time.monotonic() + 3
            while tray.running and time.monotonic() < deadline:
                app.processEvents()
                time.sleep(.005)
            read.assert_called_with(manager, probe=True)
            assert not tray.running and not list(Path(directory).iterdir())
            tray.render(Status('网关运行中', '未核验', 'test', desktop='未连接', registered=True, watch_seconds=300))
            assert tray.watch_timer.isActive() and '05:00' in tray.registration.text()
            assert tray.desktop_state.text() == '等待启动' and tray.register_button.isHidden()
            tray.render(Status('网关运行中', '未核验', 'test', desktop='正在连接', registered=True, watch_seconds=298))
            assert tray.watch_timer.isActive() and '04:58' in tray.registration.text()
            assert tray.desktop_state.text() == '等待启动' and not tray.register_action.isEnabled()
            with patch.object(tray, 'refresh') as refresh:
                tray.watch_until = time.monotonic() + 1
                tray.watch_tick()
                assert '00:01' in tray.registration.text()
                tray.watch_until = time.monotonic() - 1
                tray.watch_tick()
                refresh.assert_called_once_with()
                assert not tray.watch_timer.isActive()
            tray.render(Status('网关运行中', '未核验', 'test', desktop='已连接', registered=True))
            assert tray.desktop_state.text() == '已连接' and not tray.watch_timer.isActive()
            save.assert_called_once()

        with patch('bridge.app.tray.register_desktop', side_effect=ValueError('已有登记设置被外部修改，已保留原文件')), \
                patch('bridge.app.tray.snapshot', return_value=initial):
            tray.render(initial)
            tray.register_button.click()
            deadline = time.monotonic() + 3
            while (tray.registering or tray.running) and time.monotonic() < deadline:
                app.processEvents()
                time.sleep(.005)
            assert not tray.registering and not tray.running and not tray.watch_timer.isActive()
            assert '不一致' in tray.message.text() and tray.register_button.isEnabled()
            tray.render(done)
            assert not tray.message.text()

        from bridge.app.update_authorization import UpdateAuthorization
        from PySide6.QtWidgets import QLineEdit
        from bridge.features.releases import desktop
        panel = UpdateAuthorization(Path(directory), tray.window)
        panel.show()

        def settle():
            deadline = time.monotonic() + 5
            while panel.busy and time.monotonic() < deadline:
                app.processEvents()
                time.sleep(.005)
            assert not panel.busy and panel.isEnabled()

        settle()
        assert not panel.actions and not panel.findChildren(QLineEdit)
        cache = desktop.Cache(directory)
        first = ('android', '0123456789abcdef')
        other = ('harmony', '123456789abcdef0')
        desktop.remember_check(cache, *first)
        desktop.remember_check(cache, *other)
        panel.timer.timeout.emit()
        settle()
        assert len(panel.actions) == 2 and panel.actions[first].text() == '允许'
        with patch.object(desktop.android, 'enroll_debug', return_value={'fixture': True}) as enroll:
            panel.actions[first].click()
            settle()
            enroll.assert_called_once()
            assert panel.actions[first].text() == '撤销授权' and panel.actions[other].text() == '允许'
            assert not desktop.binding(cache, other[1], other[0])
            panel.actions[first].click()
            settle()
            assert first not in panel.actions and not desktop.binding(cache, first[1], first[0])
        with patch.object(desktop.harmony, 'enroll_local', side_effect=ValueError('private fixture')):
            panel.actions[other].click()
            settle()
            assert '鸿蒙' in panel.status.text() and 'private' not in panel.status.text()
            assert panel.actions[other].isEnabled()
        panel.close()


if __name__ == '__main__':
    main()
