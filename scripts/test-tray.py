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
        entered, release = threading.Event(), threading.Event()
        def register(target, instance):
            assert target is manager and instance == 'test'
            entered.set()
            assert release.wait(3)
        initial = Status('网关运行中', '未核验', 'test', desktop='未连接', registered=False)
        done = Status('网关运行中', '未核验', 'test', desktop='未连接', registered=True)
        with patch('bridge.app.tray.register_desktop', side_effect=register) as save, \
                patch('bridge.app.tray.snapshot', return_value=done) as read:
            tray.render(initial)
            assert tray.register_action.isEnabled() and not tray.copy.isEnabled()
            tray.register_button.click()
            assert entered.wait(3)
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
            assert '未连接' in tray.details.text() and '已登记' in tray.details.text()
            tray.probe()
            deadline = time.monotonic() + 3
            while tray.running and time.monotonic() < deadline:
                app.processEvents()
                time.sleep(.005)
            read.assert_called_with(manager, probe=True)
            assert not tray.running and not list(Path(directory).iterdir())


if __name__ == '__main__':
    main()
