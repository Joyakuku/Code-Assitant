"""Confirmed, local-only operations on the gateway's default native clients."""
from contextlib import ExitStack
import hashlib
import hmac
import json
import os
import secrets
import time

from . import desktop_inventory


_PROVIDERS = ('codex', 'deepseek', 'claude', 'zcode', 'antigravity')
_FIELDS = {'action', 'provider', 'operation', 'target', 'confirmed'}


def _available(manager):
    return (desktop_inventory._available(manager) and manager.bridge is not None
            and manager.bridge.host == 'local' and not manager.bridge.closed.is_set())


def refresh(manager):
    """One explicit inventory refresh. Never run scan, toggle or connect as a fallback."""
    if not _available(manager):
        return desktop_inventory.snapshot(None)
    deadline = time.monotonic() + 7
    try:
        if not manager.client_snapshot_lock.acquire(blocking=False):
            return {'state': 'pending', 'rows': [], 'ageSeconds': None}
        manager.client_snapshot_lock.release()
        result = manager.clients_status(refresh=True)
        if result.get('pending') is True and manager.client_snapshot_lock.acquire(blocking=False):
            try:
                done = manager.client_refresh_done if manager.client_refreshing else None
            finally:
                manager.client_snapshot_lock.release()
            if done is not None:
                done.wait(max(0, deadline - time.monotonic()))
        if not _available(manager):
            return desktop_inventory.snapshot(None)
        inventory = desktop_inventory.snapshot(manager)
        if 'refreshError' not in result or inventory['state'] == 'failed':
            return inventory
    except Exception:
        pass  # Local control errors can contain private profile names and paths.
    return {'state': 'failed', 'rows': [], 'ageSeconds': None}


def _admit(stack, manager, provider):
    # Match toggle_client's lock order. Its gates are reentrant. Never queue
    # an already confirmed change behind an account switch or a mobile write.
    gates = [manager.client_lock, manager.locks[provider], manager.interrupt_locks[provider]]
    if provider == 'codex':
        accounts = manager.bridge.accounts
        gates.extend((accounts.gate, accounts.lock))
    for gate in gates:
        if not gate.acquire(timeout=0):
            return False
        stack.callback(gate.release)
    return _available(manager) and not manager.binding_changes[provider]


def _binding(manager, provider):
    # The digest never leaves the process. Only a random single-use challenge
    # is returned to the local window, scoped to this manager and provider.
    config = manager.config
    material = [provider, manager.binding_epochs[provider], manager.native_enabled(provider),
                config.get('discovered', {}).get(provider),
                config.get('discoveryFingerprint'), config.get('discoveryPackages'),
                {key: value for key, value in config.items() if key.startswith(provider)}]
    if provider == 'codex':
        accounts = manager.bridge.accounts
        material.extend((str(accounts.home), str(accounts.runtime), {key: accounts.index.get(key) for key in
                        ('desktopExecutable', 'desktopExecutableSource', 'activeId', 'activeStamp')}))
    return hashlib.sha256(json.dumps(material, sort_keys=True, allow_nan=False).encode()).digest()


def _target(manager, row):
    provider = row.get('id')
    if provider not in _PROVIDERS or type(row.get('enabled')) is not bool:
        return None
    if not row['enabled'] and not (row.get('installed') is True or row.get('manual') is True):
        return None
    with ExitStack() as stack:
        if not _admit(stack, manager, provider) or row['enabled'] is not manager.native_enabled(provider):
            return None
        if provider == 'deepseek' and bool(manager.config.get('deepseekManualBinding')) != row.get('manual'):
            return None
        binding = _binding(manager, provider)
        challenges = vars(manager).setdefault('_desktop_access_targets', {})
        item = challenges.get(provider)
        now = time.monotonic()
        if not item or item[0] != binding or item[2] <= now:
            item = challenges[provider] = (binding, secrets.token_hex(16), now + 90)
        return item[1]


def decorate(manager, inventory):
    """Attach short-lived approvals without resolving any adapter or scanning the disk."""
    rows = [dict(row) for row in inventory['rows']]
    for row in rows:
        row.pop('target', None)
    result = {**inventory, 'rows': rows}
    if (inventory['state'] not in ('fresh', 'stale', 'empty') or not _available(manager)
            or not manager.client_lock.acquire(blocking=False)):
        return result
    try:
        # The overview can spend time inspecting Codex after reading this
        # inventory. Do not attach a new challenge to an old visible row.
        current = desktop_inventory.snapshot(manager)
        if current['state'] not in ('fresh', 'stale', 'empty'):
            return result
        for row in rows:
            if row != desktop_inventory._one(current['rows'], row.get('id')):
                continue
            try:
                target = _target(manager, row)
            except (AttributeError, KeyError, TypeError, ValueError):
                target = None
            if target:
                row['target'] = target
        return result
    finally:
        manager.client_lock.release()


def _current_installation(manager, provider):
    # Enabling an app normally refreshes changed installations. A different
    # executable must be presented for confirmation before it may be launched.
    from bridge.clients.discovery import inventory_current
    discovered = manager.config.get('discovered', {})
    if provider == 'codex':
        selected = manager._codex_executable(manager.bridge.accounts)
        recorded = discovered.get(provider, {}).get('executable')
        if not selected or not recorded or os.path.normcase(selected) != os.path.normcase(recorded):
            return False
    return (discovered.get(provider, {}).get('installed') is True
            and not any(row.get('pendingInstallation') for row in discovered.values())
            and inventory_current(manager.config, manager._discovery_preferences()))


def _connection(row):
    phase, setup = row.get('connectionState'), row.get('setupStatus')
    if phase == 'needs-initialization' or setup in desktop_inventory.SETUP_REQUIRED:
        return 'blocked'
    if row.get('connected') is True:
        return 'connected'
    if phase in ('starting', 'connecting') or setup in ('starting', 'connecting'):
        return 'pending'
    return None


def _outcome(manager, result, provider, operation):
    if not _available(manager) or result.get('gatewayRunning') is not True:
        return 'unknown'
    row = desktop_inventory._native(provider, desktop_inventory._one(result['clients'], provider))
    expected = operation != 'disable'
    if row.get('enabled') is not expected or manager.native_enabled(provider) is not expected:
        return 'unknown'
    if operation == 'connect':
        return _connection(row) or 'unknown'
    return 'enabled' if expected else 'disabled'


def _perform(manager, value):
    if (type(value) is not dict or set(value) != _FIELDS or value['action'] != 'changeDesktopAccess'
            or value['confirmed'] is not True or value['provider'] not in _PROVIDERS
            or value['operation'] not in ('enable', 'disable', 'connect')):
        return 'blocked'
    provider, operation, target = value['provider'], value['operation'], value['target']
    if type(target) is not str or len(target) != 32 or not target.isascii():
        return 'changed'
    if not _available(manager):
        return 'unavailable'
    with ExitStack() as stack:
        if not _admit(stack, manager, provider):
            return 'blocked'
        challenges = vars(manager).get('_desktop_access_targets', {})
        item = challenges.get(provider)
        if not item or not hmac.compare_digest(item[1], target):
            return 'changed'
        del challenges[provider]
        if item[2] <= time.monotonic() or item[0] != _binding(manager, provider):
            return 'changed'
        enabled = manager.native_enabled(provider)
        manual = provider == 'deepseek' and bool(manager.config.get('deepseekManualBinding'))
        if operation == 'connect':
            if manual:
                return 'manual'
            if not enabled or provider not in ('deepseek', 'claude'):
                return 'blocked'
            inventory = desktop_inventory.snapshot(manager)
            row = desktop_inventory._one(inventory['rows'], provider)
            if (inventory['state'] != 'fresh' or row.get('connected') is None
                    or row.get('installed') is not True or row.get('enabled') is not True):
                return 'changed'
            settled = _connection(row)
            if settled:
                return settled
            command = {'action': 'connect-' + provider}
        else:
            desired = operation == 'enable'
            if enabled is desired:
                return 'enabled' if desired else 'disabled'
            command = {'action': 'toggle-client', 'provider': provider, 'enabled': desired}
            if not desired:
                command['quitDesktop'] = False
        if operation != 'disable' and not manual and not _current_installation(manager, provider):
            return 'changed'
        if not _available(manager) or item[2] <= time.monotonic() or item[0] != _binding(manager, provider):
            return 'changed'
        try:
            # Deliberately issue exactly one existing command. A failure can
            # arrive after the process was started or preferences were saved.
            return _outcome(manager, manager.control(command), provider, operation)
        except Exception:
            return 'unknown'


def perform(manager, value):
    try:
        return {'state': _perform(manager, value)}
    except Exception:
        return {'state': 'unavailable'}
