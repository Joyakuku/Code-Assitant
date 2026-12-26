"""Exercise the local admission gate with no desktop, disk, gateway or network."""
import copy
import json
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from bridge.app import desktop_actions as actions, desktop_inventory
from bridge.clients.manager import DesktopSessions
from bridge.features.accounts.operation_gate import OperationGate


class DesktopActions(unittest.TestCase):
    providers = ('codex', 'deepseek', 'claude', 'zcode', 'antigravity')

    def setUp(self):
        # Use the real local dispatcher and native_enabled. No constructor,
        # adapter factories, account stores or external client processes.
        manager = self.manager = DesktopSessions.__new__(DesktopSessions)
        manager.gateway_running = True
        manager.instance = None
        manager.closed = threading.Event()
        manager.settings_unavailable = False
        self.accounts = SimpleNamespace(gate=OperationGate(), lock=threading.RLock(),
                                        home='private-home', runtime='private-runtime',
                                        index={'activeId': 'private-account'})
        manager.bridge = SimpleNamespace(host='local', accounts=self.accounts, closed=threading.Event(),
                                         suspend_observation=Mock())
        manager.config = dict(enabled=dict.fromkeys(self.providers, True), discovered={
            key: dict(id=key, executable='private-path', installed=True) for key in self.providers})
        manager.client_lock = threading.RLock()
        manager.client_snapshot_lock = threading.Lock()
        manager.client_refreshing = manager.client_refresh_error = False
        manager.client_refresh_done = None
        manager.locks = {key: threading.RLock() for key in self.providers}
        manager.interrupt_locks = {key: threading.RLock() for key in self.providers}
        manager.binding_epochs = dict.fromkeys(self.providers, 0)
        manager.binding_changes = dict.fromkeys(self.providers, 0)
        manager.adapters = {key: Mock() for key in self.providers}
        manager.clients_status = Mock(side_effect=AssertionError('unexpected automatic refresh'))
        manager.control = Mock(wraps=manager.control)
        manager._discovery_preferences = Mock(return_value={})
        manager._codex_executable = Mock(return_value='private-path')
        manager.toggle_client = Mock(side_effect=self.toggle)
        manager.connect_claude = Mock(side_effect=lambda restart: self.publish('claude', connected=True))
        manager.connect_deepseek = Mock(side_effect=lambda restart: self.publish('deepseek', connected=True))
        self.inventory_current = self.enterContext(patch('bridge.clients.discovery.inventory_current', return_value=True))
        self.publish()

    def publish(self, selected=None, **fields):
        rows = []
        for provider in self.providers:
            row = dict(id=provider, enabled=self.manager.native_enabled(provider), installed=True,
                       connected=False, reason='private-reason')
            if selected == provider:
                row.update(fields)
            # Keep an enabled WSL target even when the native target is off.
            remote = dict(id='wsl:private-target', enabled=True, connected=True)
            if provider == 'codex':
                row.update(entries=[dict(row, id='desktop', kind='desktop'), remote], enabled=True)
            if provider == 'claude':
                row.update(nativeEnabled=row['enabled'], enabled=True, entries=[remote])
            rows.append(row)
        result = dict(gatewayRunning=True, clients=rows)
        self.manager.client_snapshot = copy.deepcopy(result)
        self.manager.client_cache = time.monotonic(), result
        return result

    def toggle(self, value):
        self.manager.config['enabled'][value['provider']] = value['enabled']
        return self.publish()

    def rows(self):
        original = desktop_inventory.snapshot(self.manager)
        result = actions.decorate(self.manager, original)
        self.assertNotIn('private-', json.dumps(result))
        self.assertTrue(all('target' not in row for row in original['rows']))
        return {row['id']: row for row in result['rows']}

    def request(self, provider, operation='disable'):
        return dict(action='changeDesktopAccess', provider=provider, operation=operation,
                    target=self.rows()[provider]['target'], confirmed=True)

    def assertState(self, state, request):
        self.assertEqual({'state': state}, actions.perform(self.manager, request))

    def test_overview_uses_reusable_per_target_challenge_without_side_effects(self):
        first, second = self.rows(), self.rows()
        self.assertEqual(first, second)
        self.assertEqual(5, len({row['target'] for row in first.values()}))
        for row in first.values():
            self.assertRegex(row['target'], '^[0-9a-f]{32}$')
        self.manager.client_refreshing = True
        self.assertFalse(any('target' in row for row in self.rows().values()))
        self.manager.client_refreshing = False
        self.manager.client_refresh_error = True
        self.assertFalse(any('target' in row for row in self.rows().values()))
        self.inventory_current.assert_not_called()
        self.manager._codex_executable.assert_not_called()
        self.manager.clients_status.assert_not_called()
        self.manager.control.assert_not_called()

    def test_snapshot_replaced_before_decoration_gets_no_new_approval(self):
        old = desktop_inventory.snapshot(self.manager)
        self.publish('deepseek', connected=True)
        result = actions.decorate(self.manager, old)
        self.assertNotIn('target', next(row for row in result['rows'] if row['id'] == 'deepseek'))
        self.assertIn('target', self.rows()['deepseek'])
        self.manager.config['enabled']['codex'] = False
        self.publish()
        self.manager._codex_executable.return_value = 'private-other-path'
        self.assertState('changed', self.request('codex', 'enable'))
        self.manager.control.assert_not_called()

    def test_rejects_extra_inputs_profiles_wrong_owner_and_reused_target(self):
        request = self.request('deepseek')
        for extra in ({'confirmed': 1}, {'confirmed': False}, {'forceDesktop': True}, {'quitDesktop': True},
                      {'entry': 'desktop'}, {'provider': 'wsl:other'}, {'provider': 'claude:other'},
                      {'provider': ['codex']}, {'action': 'toggle-client'}, {'operation': 'restart'}):
            with self.subTest(extra=extra):
                self.assertState('blocked', {**request, **extra})
        self.assertState('changed', dict(request, provider='claude'))
        self.assertState('changed', dict(request, target='非' * 32))
        for owner, attr, value in ((self.manager, 'instance', object()), (self.manager, 'settings_unavailable', True),
                                   (self.manager.bridge, 'host', 'other'), (self.manager, 'gateway_running', False)):
            with patch.object(owner, attr, value):
                self.assertState('unavailable', request)
        self.manager.control.assert_not_called()
        self.assertState('disabled', request)
        self.assertState('changed', request)
        self.manager.control.assert_called_once()

    def test_disable_never_closes_any_native_app_and_preserves_wsl(self):
        manager = self.manager
        del manager.toggle_client  # This test also exercises the real disable branches.
        manager._save_client_settings = Mock()
        manager._stop_client = Mock(side_effect=AssertionError('must not stop'))
        manager.clients = Mock(side_effect=lambda **kwargs: self.publish())
        manager.runtime_preparation_cancel = threading.Event()
        manager.pending_resumes = {key: {} for key in self.providers}
        manager.read_lock = threading.Lock()
        manager.deepseek_changes = threading.Condition(manager.read_lock)
        manager.read_epochs = dict.fromkeys(self.providers, 0)
        manager.read_changes = dict.fromkeys(self.providers, 0)
        for provider in self.providers:
            with self.subTest(provider=provider):
                self.assertState('disabled', self.request(provider))
                manager.control.assert_called_with(dict(action='toggle-client', provider=provider,
                                                        enabled=False, quitDesktop=False))
                self.assertFalse(manager.native_enabled(provider))
        manager._stop_client.assert_not_called()
        manager.bridge.suspend_observation.assert_called_once_with()
        self.assertEqual(5, manager._save_client_settings.call_count)
        self.inventory_current.assert_not_called()

    def test_enable_uses_existing_control_only_once_for_each_native_target(self):
        self.manager.config['enabled'] = dict.fromkeys(self.providers, False)
        self.publish()
        for provider in self.providers:
            with self.subTest(provider=provider):
                self.assertState('enabled', self.request(provider, 'enable'))
                self.manager.toggle_client.assert_called_with(dict(action='toggle-client', provider=provider,
                                                                   enabled=True))
        self.assertEqual(5, self.manager.control.call_count)
        self.assertEqual(5, self.inventory_current.call_count)

    def test_preflight_keeps_settled_or_connecting_operations_idle(self):
        self.assertState('enabled', self.request('codex', 'enable'))
        self.manager.config['enabled']['claude'] = False
        self.publish()
        self.assertState('disabled', self.request('claude'))
        self.assertState('blocked', self.request('claude', 'connect'))
        for provider in ('codex', 'zcode', 'antigravity'):
            self.assertState('blocked', self.request(provider, 'connect'))
        for fields, state in [({'connected': True}, 'connected'), ({'connectionState': 'connecting'}, 'pending'),
                              ({'connected': True, 'setupStatus': 'restart-required'}, 'blocked')]:
            self.publish('deepseek', **fields)
            self.assertState(state, self.request('deepseek', 'connect'))
        self.manager.control.assert_not_called()

    def test_only_confirmed_default_dsh_and_claude_connect_without_restart(self):
        for provider in ('claude', 'deepseek'):
            self.assertState('connected', self.request(provider, 'connect'))
            self.manager.control.assert_called_with({'action': 'connect-' + provider})
            getattr(self.manager, 'connect_' + provider).assert_called_once_with(restart=False)
        self.manager.config['deepseekManualBinding'] = {'file': 'private-binding', 'instanceId': 'private-id'}
        self.publish('deepseek', bindingMode='manual', webProfile=True)
        self.assertState('manual', self.request('deepseek', 'connect'))
        self.assertEqual(2, self.manager.control.call_count)

    def test_connect_does_not_bypass_permission_initialization_or_recovery(self):
        for status in ('needs-permission', 'needs-initialization', 'needs-unlock', 'needs-first-launch',
                       'needs-trust', 'needs-developer-mode', 'needs-screen-saver', 'needs-desktop',
                       'recovery-required', 'restart-required', 'owner-conflict', 'unsupported', 'unconfigured'):
            with self.subTest(status=status):
                self.publish('claude', setupStatus=status)
                self.assertState('blocked', self.request('claude', 'connect'))
        self.publish('claude', setupStatus='needs-retry', connectionState='needs-initialization')
        self.assertState('blocked', self.request('claude', 'connect'))
        self.publish('deepseek', setupStatus='connecting')
        self.assertState('pending', self.request('deepseek', 'connect'))
        self.manager.control.assert_not_called()
        self.inventory_current.assert_not_called()
        for status in ('needs-retry', 'failed', 'timeout'):
            self.publish('claude', setupStatus=status)
            self.assertState('connected', self.request('claude', 'connect'))
        self.assertEqual(3, self.manager.connect_claude.call_count)

    def test_only_an_explicit_status_check_can_advance_startup(self):
        manager = self.manager
        now = time.monotonic()
        with patch.object(actions.time, 'monotonic', return_value=now) as clock:
            manager.clients_status.side_effect = lambda **kw: dict(
                self.publish('deepseek', connectionState='connecting'), pending=False)
            self.assertTrue(actions.refresh(manager)['followUp'])
            clock.return_value = now + 1.6
            for _ in range(3):
                visible = actions.decorate(manager, desktop_inventory.snapshot(manager))
                self.assertEqual('stale', visible['state'])
                self.assertTrue(visible['followUp'])
            manager.clients_status.assert_called_once_with(refresh=True)
            manager.clients_status.side_effect = lambda **kw: dict(
                self.publish('deepseek', connected=True, connectionState='connected'), pending=False)
            result = actions.refresh(manager)
            self.assertNotIn('followUp', result)
            self.assertIs(next(r for r in result['rows'] if r['id'] == 'deepseek')['connected'], True)
        self.assertEqual(2, manager.clients_status.call_count)
        manager.control.assert_not_called()
        self.inventory_current.assert_not_called()

    def test_expiry_rebind_account_and_changed_installation_cannot_inherit_approval(self):
        request = self.request('codex')
        self.accounts.index['activeId'] = 'private-new-account'
        self.assertState('changed', request)
        request = self.request('deepseek')
        self.manager.binding_epochs['deepseek'] += 2
        self.assertState('changed', request)
        request = self.request('deepseek')
        self.manager.config['deepseekManualBinding'] = {'instanceId': 'private-id'}
        self.assertState('changed', request)
        request = self.request('zcode')
        self.manager.config['zcodeConnectionMode'] = 'official-remote'
        self.assertState('changed', request)
        request = self.request('claude')
        with patch.object(actions.time, 'monotonic', return_value=time.monotonic() + 91):
            self.assertState('changed', request)
        request = self.request('antigravity')
        self.manager.config['discovered']['antigravity']['executable'] = 'private-replacement'
        self.assertState('changed', request)
        self.inventory_current.return_value = False
        self.assertState('changed', self.request('claude', 'connect'))
        self.manager.control.assert_not_called()

    def test_account_and_mobile_writers_do_not_queue_a_late_action(self):
        for gate in (self.manager.client_lock, self.manager.locks['codex'], self.manager.interrupt_locks['codex'],
                     self.accounts.gate.host('local'), self.accounts.lock):
            request = self.request('codex')
            with gate:
                result = []
                thread = threading.Thread(target=lambda: result.append(actions.perform(self.manager, request)))
                thread.start()
                thread.join(1)
                self.assertFalse(thread.is_alive())
                self.assertEqual([{'state': 'blocked'}], result)
        self.manager.control.assert_not_called()

    def test_changed_during_admission_and_unknown_delivery_are_not_retried(self):
        request = self.request('claude', 'connect')
        def replaced(*args):
            self.manager.config['claudeHome'] = 'private-replaced'
            return True
        self.inventory_current.side_effect = replaced
        self.assertState('changed', request)
        self.manager.control.assert_not_called()
        request = self.request('codex')
        self.manager.control.side_effect = TimeoutError('private-operation')
        self.assertState('unknown', request)
        self.assertState('changed', request)
        self.manager.control.assert_called_once()

    def test_explicit_refresh_joins_one_request_without_connecting_any_app(self):
        manager = self.manager
        with manager.client_snapshot_lock:
            self.assertEqual('pending', actions.refresh(manager)['state'])
        manager.clients_status.assert_not_called()
        manager.client_refreshing = True
        manager.client_refresh_done = done = Mock()
        manager.clients_status.side_effect = lambda **kwargs: {'pending': True}
        def complete(timeout):
            self.assertGreater(timeout, 0)
            self.assertLessEqual(timeout, 7)
            self.assertFalse(manager.client_snapshot_lock.locked())
            self.publish('deepseek', connected=True)
            manager.client_refreshing = False
        done.wait.side_effect = complete
        result = actions.refresh(manager)
        self.assertEqual('fresh', result['state'])
        self.assertNotIn('private-', json.dumps(result))
        manager.clients_status.assert_called_once_with(refresh=True)
        done.wait.assert_called_once()
        manager.client_refreshing = True
        done.wait.side_effect = None
        self.assertEqual('pending', actions.refresh(manager)['state'])
        manager.clients_status.side_effect = TimeoutError('private-service')
        self.assertEqual({'state': 'failed', 'rows': [], 'ageSeconds': None}, actions.refresh(manager))
        manager.closed.set()
        self.assertEqual('unavailable', actions.refresh(manager)['state'])
        self.assertEqual(3, manager.clients_status.call_count)
        manager.control.assert_not_called()

    def test_real_inventory_coordinator_joins_an_in_flight_check(self):
        manager = self.manager
        del manager.clients_status
        manager.client_refresh_retry_at = 0
        started, finish = threading.Event(), threading.Event()

        def worker():
            started.set()
            try:
                if finish.wait(3):
                    with manager.client_lock:
                        self.publish('deepseek', connected=True)
            finally:
                manager._finish_client_refresh(failed=False)

        manager._refresh_clients_status = Mock(side_effect=worker)
        self.assertTrue(manager.clients_status(refresh=True)['pending'])
        try:
            self.assertTrue(started.wait(1))
            original = manager.clients_status

            def joining(**kwargs):
                result = original(**kwargs)
                finish.set()
                return result

            manager.clients_status = Mock(side_effect=joining)
            inventory = actions.refresh(manager)
            self.assertEqual('fresh', inventory['state'])
            self.assertTrue(next(row for row in inventory['rows'] if row['id'] == 'deepseek')['connected'])
            manager.clients_status.assert_called_once_with(refresh=True)
            manager._refresh_clients_status.assert_called_once_with()
            manager.control.assert_not_called()
        finally:
            finish.set()
            self.assertTrue(manager.client_refresh_done.wait(1))
