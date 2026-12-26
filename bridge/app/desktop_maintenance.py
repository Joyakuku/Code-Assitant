"""Local Windows Desktop maintenance. Never exported on the mobile API."""
from __future__ import annotations

from contextlib import ExitStack
import hmac
import secrets
import threading
import time
from pathlib import Path

from bridge.clients.codex import desktop_recovery as recovery, desktop_runtime as runtime

ACTIONS = ('desktopOverview', 'checkDesktopOverview', 'reclaimDesktopRuntime', 'changeDesktopAccess')
_ERRORS = (OSError, ValueError, TypeError, AttributeError, RuntimeError, KeyError)


class DesktopMaintenance:
    def __init__(self, bridge, manager, upgrade):
        self.bridge = bridge
        self.manager = manager
        self.upgrade = upgrade
        self.home = Path(bridge.codex_home)
        self.lock = threading.Lock()
        self.challenge = None
        self.retiring = False

    def _enabled(self):
        return (not self.upgrade.trial and not self.upgrade.draining and self.bridge.host == 'local'
                and not self.bridge.closed.is_set() and not self.manager.closed.is_set()
                and self.manager.gateway_running and not self.manager.settings_unavailable)

    def _codex(self):
        return self._enabled() and self.manager.native_enabled('codex') and self.bridge.accounts is not None

    def _checkpoint(self):
        if not self._codex():
            raise ValueError('desktop disabled')
        accounts = self.bridge.accounts
        accounts.assert_editable()
        accounts.idle()
        if self.bridge.restart_impact(upgrade=True):
            raise ValueError('desktop busy')

    def _status(self):
        if not self._codex():
            return {'state': 'disabled'}
        state, target = recovery.inspect(self.home)
        update = getattr(self.bridge, 'desktop_adapter_update', '')
        result = {'state': state, 'adapter': update if update in ('current', 'pending', 'failed') else ''}
        if state != 'orphan':
            return result
        # One short-lived approval for the exact private before-image. Repeated
        # status reads cannot invalidate a confirmation dialog for the same target.
        with self.lock:
            if self.retiring:
                return {'state': 'draining'}
            now = time.monotonic()
            if not self.challenge or self.challenge[0] != target or self.challenge[2] <= now:
                self.challenge = (target, secrets.token_hex(16), now + 90)
            result['confirmation'] = self.challenge[1]
        return result

    def _reclaim(self, value):
        if (set(value) != {'action', 'confirmation', 'confirmed', 'tasksConfirmed'}
                or value['confirmed'] is not True or value['tasksConfirmed'] is not True
                or type(value['confirmation']) is not str or not value['confirmation'].isascii()
                or len(value['confirmation']) != 32):
            return {'state': 'changed'}
        with self.lock:
            item = self.challenge
            if (self.retiring or not item or item[2] <= time.monotonic() or
                    not hmac.compare_digest(value['confirmation'], item[1])):
                return {'state': 'changed'}
            self.challenge = None
            self.retiring = True
        try:
            if not self._codex():
                return {'state': 'disabled'}
            accounts = self.bridge.accounts
            def checkpoint():
                self._checkpoint()
                if item[2] <= time.monotonic():
                    raise ValueError('本次确认已过期')

            with ExitStack() as locks:
                for lock in (accounts.gate, accounts.lock):
                    if not lock.acquire(timeout=0):
                        return {'state': 'locked'}
                    locks.callback(lock.release)
                if item[2] <= time.monotonic():
                    return {'state': 'changed'}
                try:
                    checkpoint()
                except Exception:
                    return {'state': 'tasks'}
                recovery.reclaim(self.home, item[0], checkpoint)
                return {'state': 'closed'}
        except runtime.DesktopRuntimeBusy:
            return {'state': 'locked'}
        except Exception:
            # An interrupted or uncertain termination is never retried.
            state, _ = recovery.inspect(self.home)
            return {'state': state if state in ('unknown', 'children', 'unverified') else 'changed'}
        finally:
            with self.lock:
                self.retiring = False

    def control(self, value):
        if not isinstance(value, dict) or not self._enabled():
            raise ValueError('本机网关暂不可用')
        if value.get('action') == 'reclaimDesktopRuntime':
            return self._reclaim(value)
        from . import desktop_actions
        if value.get('action') == 'changeDesktopAccess':
            return desktop_actions.perform(self.manager, value)
        if set(value) != {'action'} or value['action'] not in ACTIONS[:2]:
            raise ValueError('未知的桌面检查操作')
        from . import desktop_inventory
        refresh = value['action'] == 'checkDesktopOverview'
        inventory = desktop_actions.refresh(self.manager) if refresh else desktop_inventory.snapshot(self.manager)
        result = {'runtime': self._status(), 'inventory': desktop_actions.decorate(self.manager, inventory)}
        if not self._enabled():
            raise ValueError('网关实例已变化')
        return result

    def _sweep(self, record):
        """Retire a dead generation after a hard adapter exit. No process control."""
        if (not record or not record.get('runtime') or not recovery._absent(record['adapter'])
                or not recovery._absent(record['runtime']) or not self.upgrade.acquire()):
            return False
        try:
            with runtime.exclusive_lock(self.home, 'runtime'):
                path = runtime.directory(self.home) / 'active.json'
                if not self._codex() or runtime._read(path) != record:
                    return False
                recovery.reconcile(self.home, runtime.settings(self.home))
                return True
        except runtime.DesktopRuntimeBusy:
            return False  # Another adapter has already taken over this lock.
        finally:
            self.upgrade.release()

    def _watch(self):
        path = runtime.directory(self.home) / 'active.json'
        stamp = record = None
        while not self.manager.closed.wait(3) and not self.bridge.closed.is_set():
            try:
                if not self._codex():
                    continue
                info = path.lstat()
                current = (info.st_ino, info.st_mtime_ns, info.st_size)
                if current != stamp:
                    record = runtime._read(path)
                    stamp = current
                if self._sweep(record):
                    stamp = record = None
            except _ERRORS:
                stamp = record = None

    def start(self):
        threading.Thread(target=self._watch, daemon=True, name='desktop-exit-watch').start()
