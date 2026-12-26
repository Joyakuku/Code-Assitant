"""Local diagnostics must stay passive, including while the gateway is busy."""
import copy
import json
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from bridge.app import desktop_inventory as inventory


class DesktopInventory(unittest.TestCase):
    def setUp(self):
        self.now = self.enterContext(patch.object(inventory.time, 'monotonic', return_value=100))
        self.manager = SimpleNamespace(
            instance=None, gateway_running=True, closed=threading.Event(), settings_unavailable=False,
            config={}, client_lock=threading.Lock(), client_snapshot_lock=threading.Lock(),
            client_refreshing=False, client_refresh_error=False, client_refresh_done=None,
            client_cache=None, client_snapshot=None,
            clients_status=Mock(side_effect=AssertionError('must not initiate discovery')),
            clients=Mock(side_effect=AssertionError('must not probe clients')))
        self.dsh = dict(id='deepseek', enabled=True, installed=True, connected=True,
                        setupStatus='ready', connectionState='connected')

    def publish(self, *rows, stamp=99):
        original = dict(clients=list(rows), gatewayRunning=True, computer='private-host')
        self.manager.client_cache = stamp, original
        self.manager.client_snapshot = copy.deepcopy(original)

    def read(self, state='fresh', *, check=False):
        result = (inventory.check if check else inventory.snapshot)(self.manager)
        self.assertEqual(state, result['state'])
        self.assertNotIn('private-', json.dumps(result, allow_nan=False))
        return {row['id']: row for row in result['rows']}

    def test_unavailable_never_builds_or_queries_any_services(self):
        self.assertEqual('unavailable', inventory.snapshot(None)['state'])
        self.publish(self.dsh)
        for key, value in [('gateway_running', False), ('instance', object()), ('settings_unavailable', True)]:
            with self.subTest(key=key), patch.object(self.manager, key, value):
                self.assertEqual({}, self.read('unavailable'))
                self.assertEqual({}, self.read('unavailable', check=True))
        self.manager.closed.set()
        self.assertEqual({}, self.read('unavailable'))

    def test_empty_reports_configuration_only_without_installation_guess_or_scan(self):
        self.manager.config = dict(
            enabled={'codex': True, 'claude': False},
            deepseekManualBinding={'file': 'private-binding', 'instanceId': 'private-id'},
            discovered={'codex': {'installed': True, 'executable': 'private-path'},
                        'zcode': {'installed': False}, 'antigravity': {'installed': True}})
        original = copy.deepcopy(self.manager.config)
        rows = self.read('empty', check=True)
        self.assertEqual(['codex', 'deepseek', 'claude', 'antigravity'], list(rows))
        self.assertIs(rows['codex']['installed'], True)
        self.assertIs(rows['claude']['enabled'], False)
        self.assertTrue(rows['deepseek']['manual'])
        self.assertFalse(rows['deepseek']['webProfile'])
        self.assertTrue(all(row['connected'] is None and row['running'] is None for row in rows.values()))
        self.assertIsNone(inventory.snapshot(self.manager)['ageSeconds'])
        self.assertEqual(original, self.manager.config)

    def test_projection_contains_no_values_from_profiles_models_or_errors(self):
        self.publish(
            dict(self.dsh, bindingMode='manual', webProfile=True, running=False,
                 name='private-name', capabilities={'token': 'private-token'}, setupStatus='restart-required',
                 reason='private-reason', entrySecret='private-id'),
            dict(id='antigravity', installed=True, enabled=True, connected=True, running=True),
            dict(id='zcode', installed=True, enabled=True, connected=False, setupStatus='history-only'),
            dict(id='claude:private-id', family='claude', configured=True, connected=True),
            dict(id='deepseek:private-id', label='private-profile', connected=False),
            dict(id='codex:private-id', kind='codex-local', connected=True),
            dict(id='private-provider', connected=True))
        saved = copy.deepcopy(self.manager.client_snapshot)
        rows = self.read()
        self.assertEqual(['codex', 'deepseek', 'claude', 'zcode', 'antigravity'], list(rows))
        self.assertEqual(dict(id='deepseek', installed=True, enabled=True, connected=True, lastConnected=True,
                              configured=None, running=None, connectionState='connected',
                              setupStatus='restart-required', manual=True, webProfile=True), rows['deepseek'])
        self.assertIsNone(rows['antigravity']['running'])
        self.assertFalse(rows['zcode']['webProfile'])
        self.assertEqual('history-only', rows['zcode']['setupStatus'])
        self.assertFalse(rows['zcode']['connected'])
        self.assertIsNone(rows['claude']['connected'])
        rows['deepseek']['connected'] = False
        self.assertEqual(saved, self.manager.client_snapshot)

    def test_codex_and_claude_do_not_inherit_wsl_or_cli_configuration(self):
        native = dict(id='desktop', kind='desktop', installed=False, configured=False,
                      connected=False, enabled=False, running=False, setupStatus='unconfigured')
        remote = dict(id='wsl:private-target', enabled=True, configured=True, connected=True)
        self.publish(dict(id='codex', installed=True, configured=True, enabled=True, running=True,
                          connected=True, setupStatus='ready', entries=[remote, native]),
                     dict(id='claude', enabled=True, configured=True, installed=True, connected=False,
                          nativeEnabled=False, entries=[remote]))
        rows = self.read()
        for field in ('enabled', 'configured', 'installed', 'connected', 'running'):
            self.assertIs(rows['codex'][field], False)
        self.assertEqual('unconfigured', rows['codex']['setupStatus'])
        self.assertIs(rows['claude']['enabled'], False)
        self.assertIsNone(rows['claude']['configured'])
        self.publish(dict(id='codex', enabled=True, connected=True, entries=[remote, native, native]))
        self.assertIsNone(self.read()['codex']['connected'])
        self.publish(dict(id='codex', enabled=True, installed=True, connected=True, desktopEnabled=False,
                          nativeConnected=False, nativeInstalled=False))
        self.assertIs(self.read()['codex']['connected'], False)

    def test_unknown_codes_wrong_types_duplicates_never_assert_success(self):
        self.publish(dict(self.dsh, connected=1, configured='true', running=[], webProfile='true',
                          installed='private-path', setupStatus=['private-error']))
        row = self.read()['deepseek']
        self.assertFalse(row['webProfile'])
        self.assertFalse(row['manual'])
        for key in ('connected', 'configured', 'installed', 'running', 'lastConnected'):
            self.assertIsNone(row[key])
        self.assertEqual(('unknown', 'unknown'), (row['connectionState'], row['setupStatus']))
        self.publish(self.dsh, self.dsh, None, dict(id=[]))
        self.assertIsNone(self.read()['deepseek']['connected'])
        self.publish(dict(self.dsh, connectionState='private-error', setupStatus='private-error'))
        self.assertEqual('unknown', self.read()['deepseek']['connectionState'])

    def test_age_expiry_invalidation_and_in_flight_threshold(self):
        self.publish(self.dsh, stamp=85.001)
        self.assertTrue(self.read()['deepseek']['connected'])
        self.assertEqual(14, inventory.snapshot(self.manager)['ageSeconds'])
        self.now.return_value = 100.001
        row = self.read('stale', check=True)['deepseek']
        self.assertTrue(row['lastConnected'])
        self.assertIsNone(row['connected'])
        self.assertEqual(('unknown', 'unknown'), (row['connectionState'], row['setupStatus']))
        self.assertEqual(15, inventory.snapshot(self.manager)['ageSeconds'])
        self.manager.client_cache = None
        self.assertIsNone(self.read('stale')['deepseek']['connected'])
        self.assertIsNone(inventory.snapshot(self.manager)['ageSeconds'])
        self.publish(self.dsh, dict(id='claude', connectionState='starting'), stamp=99.001)
        self.assertIsNone(self.read('stale')['deepseek']['connected'])
        for stamp in [101, True, float('nan'), -1]:
            with self.subTest(stamp=stamp):
                self.publish(self.dsh, stamp=stamp)
                self.assertIsNone(self.read('stale')['deepseek']['connected'])

    def test_recent_startup_hint_outlives_the_one_second_cache_but_never_refreshes_it(self):
        for provider in ('deepseek', 'claude', 'zcode'):
            with self.subTest(provider=provider):
                self.publish(dict(self.dsh, id=provider, connected=False, connectionState='connecting'), stamp=100)
                self.now.return_value = 100
                self.assertTrue(inventory.snapshot(self.manager)['followUp'])
                self.now.return_value = 101.6  # The tray's first visible follow-up.
                for read in (inventory.snapshot, inventory.check):
                    state = read(self.manager)
                    self.assertTrue(state['followUp'])
                    self.assertEqual('stale', state['state'])
                    row = next(item for item in state['rows'] if item['id'] == provider)
                    self.assertIsNone(row['connected'])
                    self.assertEqual('unknown', row['connectionState'])
                self.now.return_value = 115
                self.assertNotIn('followUp', inventory.snapshot(self.manager))
        self.manager.clients_status.assert_not_called()
        self.manager.clients.assert_not_called()

    def test_only_proven_native_startup_can_extend_an_existing_user_check(self):
        active = dict(self.dsh, connected=False, connectionState='starting')
        for fields in ({'id': 'claude:profile'}, {'id': 'wsl:other'}, {'id': 'codex'},
                       {'id': 'claude', 'nativeEnabled': False, 'entries': [{'enabled': True}]},
                       {'bindingMode': 'manual'}, {'webProfile': True}, {'installed': False},
                       {'connected': True}, {'connected': 0}, {'enabled': False}, {'connectionState': 'idle'},
                       {'setupStatus': 'needs-permission'}, {'setupStatus': 'failed'}):
            with self.subTest(fields=fields):
                self.publish(dict(active, **fields))
                self.assertNotIn('followUp', inventory.snapshot(self.manager))
        self.publish(active)
        for attr, value in [('client_refresh_error', True), ('client_refreshing', True), ('client_cache', None)]:
            with patch.object(self.manager, attr, value):
                self.assertNotIn('followUp', inventory.snapshot(self.manager))

    def test_pending_and_failed_do_not_publish_last_success_as_live(self):
        self.publish(self.dsh)
        self.manager.client_refresh_error = True
        self.assertIsNone(self.read('failed')['deepseek']['connected'])
        self.manager.client_refreshing = True
        done = self.manager.client_refresh_done = Mock()
        self.assertIsNone(self.read('pending')['deepseek']['connected'])
        done.wait.assert_not_called()
        self.assertTrue(self.read('pending', check=True)['deepseek']['lastConnected'])
        done.wait.assert_called_once_with(.8)
        self.manager.client_refreshing = False
        self.manager.client_refresh_error = False
        self.manager.client_snapshot['gatewayRunning'] = False
        self.assertIsNone(self.read('failed')['deepseek']['lastConnected'])

    def test_invalidated_binding_does_not_inherit_the_previous_owners_web_identity(self):
        self.publish(dict(self.dsh, bindingMode='manual', webProfile=True))
        self.manager.config = dict(enabled={'deepseek': True},
                                   deepseekManualBinding={'instanceId': 'private-new-owner'})
        self.manager.client_cache = None
        row = self.read('stale')['deepseek']
        self.assertTrue(row['manual'])
        self.assertFalse(row['webProfile'])
        self.assertIsNone(row['lastConnected'])
        self.publish(self.dsh)
        self.assertIsNone(self.read()['deepseek']['connected'])

    def test_broken_time_or_publication_cannot_authorize_live_status(self):
        self.publish(self.dsh)
        for invalid in [{'private-key': 1}, (99,), (99, None), 'private-corrupt']:
            with self.subTest(invalid=invalid):
                self.manager.client_cache = invalid
                self.assertIsNone(self.read('stale')['deepseek']['lastConnected'])
        self.publish(self.dsh)
        self.manager.client_snapshot['refreshError'] = 'private-error'
        self.assertIsNone(self.read('failed')['deepseek']['connected'])
        for invalid in [dict(gatewayRunning=True, clients='private-data'), ['private-data']]:
            with self.subTest(invalid=invalid):
                self.manager.client_snapshot = invalid
                self.assertIsNone(self.read('failed')['deepseek']['lastConnected'])

    def test_explicit_check_joins_once_without_holding_either_lock(self):
        self.manager.client_refreshing = True
        done = self.manager.client_refresh_done = Mock()
        def completed(timeout):
            self.assertFalse(self.manager.client_snapshot_lock.locked())
            self.assertFalse(self.manager.client_lock.locked())
            self.publish(self.dsh)
            self.manager.client_refreshing = False
        done.wait.side_effect = completed
        self.assertTrue(self.read(check=True)['deepseek']['connected'])
        done.wait.assert_called_once_with(.8)
        self.manager.client_refreshing = True
        done.wait.side_effect = lambda timeout: self.manager.closed.set()
        self.assertEqual({}, self.read('unavailable', check=True))

    def test_busy_locks_avoid_waiting_or_exposing_an_in_progress_configuration(self):
        self.publish(self.dsh)
        with self.manager.client_lock:
            self.assertIsNone(self.read('pending')['deepseek']['connected'])
        with self.manager.client_snapshot_lock:
            self.assertEqual({}, self.read('pending'))
            self.assertEqual({}, self.read('pending', check=True))
        self.assertTrue(self.read()['deepseek']['connected'])
