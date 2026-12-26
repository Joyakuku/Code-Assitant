"""Startup-only Windows registration maintenance. Status reads never install an adapter."""
from contextlib import ExitStack
from pathlib import Path
import sys
import threading
import time

from bridge.clients.codex import desktop_portable as portable, desktop_runtime as runtime
from bridge.clients.desktop_app import DesktopApp


def start(directory, bridge, manager, *, upgrade=None):
    if sys.platform != 'win32' or not getattr(sys, 'frozen', False):
        return
    image = Path(sys.executable)
    legacy = (directory == portable.data_directory() and len(image.parents) >= 3 and
              image.parents[2].parent == directory and portable.FOLDER.fullmatch(image.parents[2].name) is not None
              and image == image.parents[2]/portable.NATIVE)
    threading.Thread(target=_restore, args=(bridge, manager, image),
                     kwargs={'legacy': legacy, 'upgrade': upgrade}, name='portable-registration', daemon=True).start()


def _publish_when_idle(accounts, enabled, upgrade, publish):
    # Do not race upgrade-stop or wait behind a foreground operation. The
    # upgrade barrier is held only for the actual registration transaction.
    with ExitStack() as locks:
        if upgrade is not None:
            if not upgrade.acquire():
                return False
            locks.callback(upgrade.release)
        if not enabled() or not accounts.gate.acquire(timeout=0):
            return False
        locks.callback(accounts.gate.release)
        if not accounts.lock.acquire(blocking=False):
            return False
        locks.callback(accounts.lock.release)
        return publish()


def _refresh(bridge, manager, previous, image, enabled, upgrade, relocation=None):
    from bridge.clients.codex.desktop_recovery import RecoveryBlocked
    plan = portable.AdapterRefresh(bridge.codex_home, previous, image, relocation=relocation)
    if plan.current:
        return True
    if not enabled():
        return False
    # Prepare once, even if the old App is active. This only takes the separate
    # bundle lock and never changes a command, an environment or a writer.
    plan.prepare()
    accounts = bridge.accounts

    def ready():
        if not enabled():
            return False
        try:
            accounts.assert_editable()
            accounts.idle()
            manager.assert_upgrade_idle()
            return not bridge.restart_impact(upgrade=True) and enabled()
        except (OSError, ValueError):
            return False

    waiting_for_exit = False
    while (enabled() and plan.pending() and not runtime.takeover_disabled(plan.home)
           and runtime.settings(plan.home) == previous):
        if plan.idle(waiting_for_exit=waiting_for_exit) and ready():
            try:
                if _publish_when_idle(accounts, enabled, upgrade, lambda: plan.apply(ready)):
                    try:
                        manager.watch_codex_launch()
                    except (RuntimeError, OSError, ValueError):
                        print('Codex 登记已更新，无法跟踪下一次启动。', file=sys.stderr, flush=True)
                    return True
            except RecoveryBlocked:
                # Never repeatedly reconcile or hash a live orphan.
                # Only its verified exit or removal can unblock us.
                waiting_for_exit = True
            except runtime.DesktopRuntimeBusy:
                pass
        # During a live connection only the small active record and the
        # recorded adapter birth are checked. Do not poll the process inventory
        # at that rate while waiting on a busy App, a task or an orphan.
        if manager.closed.wait(.5 if plan.waiting_adapter else 2):
            break
    return False


def _restore(bridge, manager, image, *, legacy=True, upgrade=None):
    home = bridge.codex_home
    stop = manager.closed

    def enabled():
        return (getattr(bridge, 'host', 'local') == 'local' and getattr(bridge, 'accounts', None) is not None
                and not stop.is_set() and not bridge.closed.is_set() and manager.gateway_running
                and not manager.settings_unavailable and manager.native_enabled('codex'))

    refreshing = migrating = False
    try:
        if not enabled() or upgrade is not None and upgrade.trial:
            return
        previous = runtime.settings(home)
        if not previous or runtime.takeover_disabled(home):
            return
        original = portable.registered_image(previous, image)
        relocation = None
        if not original and not legacy and upgrade is not None:
            relocation = portable.pending_relocation(home, image)
        if not original and relocation is None:
            if (not legacy or not runtime.launch_registered(home) or
                    not previous.get('portableLauncher') and runtime._accepts_gateway(previous)):
                return
            # Both generations of tray updates start the gateway first. Never
            # prepare a retained adapter until the owner publishes its pointer.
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
            if runtime.settings(home) != previous or runtime.takeover_disabled(home):
                return
        if original or relocation is not None or previous.get('portableLauncher'):
            if relocation is not None:
                migrating = True
                bridge.portable_registration = previous
            refreshing = True
            bridge.desktop_adapter_update = 'pending'
            if _refresh(bridge, manager, previous, image, enabled, upgrade, relocation):
                bridge.desktop_adapter_update = 'current'
            elif enabled():
                bridge.desktop_adapter_update = 'failed'
            return
        launcher = portable.legacy_origin(previous, image)
        if not launcher:
            return
        app = DesktopApp(Path(previous['application']), home)
        accounts = bridge.accounts

        def migrate():
            accounts.assert_editable()
            return portable.migrate(home, previous, launcher, enabled)

        migrating = True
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
                try:
                    busy = bridge.restart_impact(upgrade=True)
                except ValueError:
                    busy = True
                if not busy and _publish_when_idle(accounts, enabled, upgrade, migrate):
                    manager.watch_codex_launch()
                    return
            if stop.wait(2):
                return
    except Exception:
        # A missing or changed registration stays on the ordinary manual repair path.
        if refreshing:
            bridge.desktop_adapter_update = 'failed'
        print('无法自动迁移 Codex 登记，请在网关检查连接。', file=sys.stderr, flush=True)
    finally:
        if migrating:
            bridge.portable_registration = None
