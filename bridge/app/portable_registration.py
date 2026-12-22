"""One-time, local-only migration from the Windows updater without successor proofs."""
from pathlib import Path
import sys
import threading
import time

from bridge.clients.codex import desktop_portable as portable, desktop_runtime as runtime
from bridge.clients.desktop_app import DesktopApp


def start(directory, bridge, manager):
    if sys.platform != 'win32' or not getattr(sys, 'frozen', False):
        return
    image = Path(sys.executable).resolve()
    if (directory != portable.data_directory() or len(image.parents) < 3 or
            image.parents[2].parent != directory or not portable.FOLDER.fullmatch(image.parents[2].name)
            or image != image.parents[2]/portable.NATIVE):
        return
    threading.Thread(target=_restore, args=(bridge, manager, image),
                     name='portable-registration', daemon=True).start()


def _restore(bridge, manager, image):
    home = bridge.codex_home
    stop = manager.closed

    def enabled():
        return (not stop.is_set() and not bridge.closed.is_set() and manager.gateway_running
                and not manager.settings_unavailable and manager.native_enabled('codex'))

    try:
        if not enabled() or not runtime.launch_registered(home):
            return
        previous = runtime.settings(home)
        if previous.get('portableLauncher') or runtime._accepts_gateway(previous):
            return
        # The old tray publishes the active pointer only after verifying service startup.
        deadline = time.monotonic() + 90
        while enabled():
            try:
                if portable._pointer(image.parents[2]):
                    break
            except FileNotFoundError:
                pass
            if time.monotonic() >= deadline or stop.wait(.5):
                return
        else:
            return
        launcher = portable.legacy_origin(previous, image)
        if not launcher:
            return
        app = DesktopApp(Path(previous['application']), home)
        bridge.portable_registration = previous
        active = runtime.directory(home)/'active.json'
        while enabled() and runtime.settings(home) == previous and not runtime.takeover_disabled(home):
            if active.exists() or active.is_symlink():
                try:
                    runtime.require_inactive(runtime._read(active))
                except ValueError:
                    if stop.wait(2):
                        return
                    continue
            if not app.processes():
                accounts = bridge.accounts
                try:
                    busy = bridge.restart_impact(upgrade=True)
                except ValueError:
                    busy = True
                if not busy:
                    with accounts.gate, accounts.lock:
                        accounts.assert_editable()
                        if portable.migrate(home, previous, launcher, enabled):
                            manager.watch_codex_launch()
                            return
            if stop.wait(2):
                return
    except Exception:
        # A missing or changed registration stays on the ordinary manual repair path.
        print('无法自动迁移 Codex 登记，请在网关检查连接。', file=sys.stderr, flush=True)
    finally:
        bridge.portable_registration = None
