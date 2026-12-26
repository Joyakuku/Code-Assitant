"""No user configuration, account or external HTTP request is used here."""
import contextlib
import io
import json
import os
from pathlib import Path
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import ANY, Mock, patch

import private_workspace_http as private
from bridge.app import wallet as command
from bridge.clients.codex import wegoo
from bridge.features.accounts import mobile_quota, wallet
from bridge.features.accounts.account import Account
from bridge.features.endpoints.registry import load_toml


FIXTURE = json.loads((Path(__file__).parent / 'fixtures/wegoo-wallet.json').read_text())
TOKEN = 'nap_synthetic_wallet_1'
KEY = 'sk-synthetic-wegoo'
RELAY = 'https://api-us.wegoo.site/v1'
CONFIG = '''model_provider = "bridge_api"
[model_providers.bridge_api]
base_url = "https://ai.wegoo.site/v1"
requires_openai_auth = true
'''


class Source(unittest.TestCase):
    def setUp(self):
        self.requests = []
        self.hosts = []
        self.responses = []
        self.http = patch.object(wegoo.http.client, 'HTTPSConnection', side_effect=self.connect)
        self.http.start()
        self.addCleanup(self.http.stop)

    def connect(self, host, *, timeout, context):
        self.assertTrue(context.check_hostname)
        self.assertEqual(timeout, 5)
        self.hosts.append(host)
        self.assertIn(host, ('ai.wegoo.site', 'api-us.wegoo.site'))
        connection = Mock()
        connection.request.side_effect = lambda method, path, headers: self.requests.append((method, path, headers))
        response = connection.getresponse.return_value
        response.status, value = self.responses.pop(0)
        if isinstance(value, Exception):
            response.read.side_effect = value
        else:
            response.read.return_value = json.dumps(value).encode()
        return connection

    def test_key_billing_stays_on_the_model_origin_and_uses_display_currency(self):
        meter = dict(success=True, data=dict(FIXTURE['meter']['data'], usd_exchange_rate=7.25))
        for limit, usage, amount in [(50, 125.25, '48.7475'), (10, 1000, '0.00'), (0, 1, '-0.01')]:
            self.responses = [(200, {'hard_limit_usd': limit}), (200, meter), (200, {'total_usage': usage})]
            result = wegoo.key_quota(RELAY + '/', KEY, permitted=lambda: True)
            self.assertEqual((result['amount'], result['currency']), (amount, 'CNY'))
            self.assertEqual(self.hosts[-3:], ['api-us.wegoo.site', 'ai.wegoo.site', 'api-us.wegoo.site'])
            headers = {'Accept': 'application/json', 'Authorization': 'Bearer ' + KEY}
            self.assertEqual(self.requests[-3:], [
                ('GET', '/v1/dashboard/billing/subscription', headers),
                ('GET', '/api/status', {'Accept': 'application/json'}),
                ('GET', '/v1/dashboard/billing/usage', headers)])

    def test_unlimited_is_never_a_monetary_balance(self):
        self.responses = [(200, {'hard_limit_usd': 100000000})]
        self.assertEqual(wegoo.key_quota(RELAY, KEY, permitted=lambda: True), {'unlimited': True})
        self.assertEqual(len(self.requests), 1)

    def test_key_quota_denies_unknown_origin_bad_key_revocation_and_upstream_errors(self):
        for endpoint, key in [(RELAY, TOKEN), (RELAY, KEY + '\r\n'), (RELAY + '?x', KEY)]:
            with self.assertRaises(wegoo.WalletError):
                wegoo.key_quota(endpoint, key, permitted=lambda: True)
        self.assertFalse(self.requests)
        self.responses = [(200, {'hard_limit_usd': 2}), (200, FIXTURE['meter'])]
        with self.assertRaisesRegex(wegoo.WalletError, 'unbound'):
            wegoo.key_quota(RELAY, KEY, permitted=iter([True, False]).__next__)
        self.assertEqual(len(self.requests), 2)
        for status, body in [(200, {'error': {'message': KEY}, 'hard_limit_usd': 1}),
                             (200, {'hard_limit_usd': True}), (200, {'hard_limit_usd': -1}),
                             (302, {}), (401, {}), (200, {'hard_limit_usd': '100000000'})]:
            self.responses = [(status, body)]
            with self.assertRaises(wegoo.WalletError) as error:
                wegoo.key_quota(RELAY, KEY, permitted=lambda: True)
            self.assertNotIn(KEY, str(error.exception))
        self.responses = [(200, {'hard_limit_usd': 2}), (200, FIXTURE['meter']),
                          (200, {'total_usage': 0, 'error': {'message': KEY}})]
        with self.assertRaisesRegex(wegoo.WalletError, 'unavailable'):
            wegoo.key_quota(RELAY, KEY, permitted=lambda: True)

    def test_only_profile_and_unsigned_public_status(self):
        self.responses = [(200, FIXTURE['meter']), (200, FIXTURE['profile'])]
        result = wegoo.balance(TOKEN)
        self.assertEqual(self.hosts, ['ai.wegoo.site', 'ai.wegoo.site'])
        self.assertEqual(result, dict(amount='-0.0625', currency='CNY', precision=4))
        self.assertEqual(self.requests, [
            ('GET', '/api/status', {'Accept': 'application/json'}),
            ('GET', '/api/user/self', {'Accept': 'application/json', 'Authorization': 'Bearer ' + TOKEN})])

    def test_zero_and_exchange_rate_are_not_model_limit_or_usage(self):
        for kind, rate, amount, expected in [('CNY', 7.25, 1000000, '14.50'), ('USD', None, 1000000, '2.00'),
                                              ('USD', None, 0, '0.00'), ('CNY', 1, -1, '-0.000002')]:
            meter = dict(FIXTURE['meter']['data'], quota_display_type=kind, usd_exchange_rate=rate)
            self.responses = [(200, dict(success=True, data=meter)), (200, dict(success=True, data={'quota': amount}))]
            self.assertEqual(wegoo.balance(TOKEN)['amount'], expected)

    def test_reject_unauthorized_redirect_timeout_invalid_and_oversize(self):
        for status, answer, expected in [
                (401, {}, 'unauthorized'), (403, {}, 'unauthorized'), (302, {}, 'unavailable'),
                (200, TimeoutError('never report request details'), 'unavailable'),
                (200, {'success': True, 'data': {'quota': False}}, 'unavailable'),
                (200, {'success': True, 'data': {'used_quota': 0}}, 'unavailable'),
                (200, {'success': False, 'data': {'quota': 0}}, 'unavailable'),
                (200, 'X' * wegoo.MAX_BYTES, 'unavailable')]:
            self.responses = [(200, FIXTURE['meter']), (status, answer)]
            with self.assertRaisesRegex(wegoo.WalletError, expected):
                wegoo.balance(TOKEN)

    def test_revocation_during_meter_read_never_sends_token(self):
        self.responses = [(200, FIXTURE['meter'])]
        with self.assertRaisesRegex(wegoo.WalletError, 'unbound'):
            wegoo.balance(TOKEN, permitted=lambda: False)
        self.assertEqual(self.requests, [('GET', '/api/status', {'Accept': 'application/json'})])

    def test_never_send_account_token_when_unit_cannot_be_proven(self):
        for field, bad in [('quota_display_type', 'TOKENS'), ('quota_display_type', 'CUSTOM'),
                           ('display_in_currency', False), ('usd_exchange_rate', None), ('quota_per_unit', 0),
                           ('usd_exchange_rate', -1), ('quota_per_unit', '500000')]:
            self.responses = [(200, dict(success=True, data={**FIXTURE['meter']['data'], field: bad}))]
            with self.assertRaisesRegex(wegoo.WalletError, 'unitUnknown'):
                wegoo.balance(TOKEN)
        for token in ['sk_model', 'nap_fake\r\nheader123', '']:
            with self.assertRaisesRegex(wegoo.WalletError, 'unauthorized'):
                wegoo.balance(token)
        self.assertTrue(all('Authorization' not in item[-1] for item in self.requests))


class AccountFixture:
    def account_setup(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        if os.name == 'nt':
            # Use the same current-user owner and protected ACL as the gateway.
            from bridge.platforms.windows import local_service
            self.home = local_service.directory(self.home / 'private', create=True)
        self.config = self.home / 'config.toml'
        self.config.write_text(CONFIG)
        self.auth = self.home / 'auth.json'
        self.change_model('synthetic-model-a')
        environment = patch.dict(os.environ, {'OPENAI_API_KEY': ''})
        environment.start()
        del os.environ['OPENAI_API_KEY']
        self.addCleanup(environment.stop)
        account = Account(self.home, self.home, executable='fixture-no-launch')
        account.rpc = lambda: contextlib.nullcontext(self)
        self.server.bridge.data_dir = self.home
        self.server.bridge.account = account
        manager = Mock()
        manager.navigation_clients.return_value = ['codex']
        old = self.server.desktop_sessions
        self.addCleanup(setattr, self.server, 'desktop_sessions', old)
        self.server.desktop_sessions = manager
        self.path = wallet.path_for(self.home, 'codex')
        self.scope = wallet.local_scope(self.server, {'action': 'walletScope', 'entry': 'codex'})['scope']
        self.result = dict(amount='17.20', currency='CNY', precision=2)
        mock = patch.object(wegoo, 'balance', return_value=self.result)
        self.fetch = mock.start()
        self.addCleanup(mock.stop)

    def change_model(self, key):
        self.auth.write_text(json.dumps(dict(auth_mode='apikey', OPENAI_API_KEY=key)))

    def request_config(self, method, params):
        self.assertEqual((method, params), ('config/read', {'includeLayers': False}))
        return dict(config=load_toml(self.config.read_text()))


class Gateway(AccountFixture, unittest.TestCase):
    def setUp(self):
        self.server = SimpleNamespace(bridge=SimpleNamespace(), auth=SimpleNamespace(draft_identity='gateway'),
                                      desktop_sessions=None)
        self.account_setup()

    request = AccountFixture.request_config

    def query(self, refresh=False):
        return mobile_quota.read(self.server, 'codex', money=True, refresh=refresh)

    def test_legacy_unbound_cache_replacement_manual_refresh_and_unlink(self):
        self.assertEqual(self.query()['status'], 'unbound')
        wallet.save(self.path, self.scope, TOKEN)
        self.assertEqual(mobile_quota.read(self.server, 'codex')['status'], 'unsupported')
        self.fetch.assert_not_called()
        first = self.query()
        self.assertEqual((first['amount'], first['currency']), ('17.20', 'CNY'))
        for private_value in (TOKEN, 'synthetic-model-a', self.scope, str(self.home)):
            self.assertNotIn(private_value, str(first))
        self.assertEqual(self.query()['binding'], first['binding'])
        self.fetch.assert_called_once_with(TOKEN, permitted=ANY)
        self.query(True)
        self.assertEqual(self.fetch.call_count, 2)
        wallet.save(self.path, self.scope, TOKEN)
        self.assertNotEqual(self.query()['binding'], first['binding'])
        self.assertEqual(self.fetch.call_count, 3)
        self.path.unlink()
        self.assertEqual(self.query()['status'], 'unbound')
        self.assertEqual(self.fetch.call_count, 3)

    def test_binding_change_and_expiry_cannot_restore_a_stale_value(self):
        wallet.save(self.path, self.scope, TOKEN)
        self.query()
        cache = self.server.bridge.account.wallet_cache
        binding, at, value = cache.cached
        cache.cached = binding, at - 301, value
        self.fetch.side_effect = wegoo.WalletError('unavailable')
        self.assertNotIn('amount', self.query())
        self.assertIsNone(cache.cached)
        self.assertEqual(self.fetch.call_count, 2)

    def test_cmd_dispatch_rejects_a_command_line_token_without_logging_it(self):
        import manage
        with self.assertRaises(ValueError) as error:
            manage.run(['--config', str(self.home / 'config.json'), 'wallet', 'bind', 'codex', TOKEN])
        self.assertNotIn(TOKEN, str(error.exception))
        self.assertFalse(self.path.exists())
        self.fetch.assert_not_called()

    @unittest.skipIf(os.name == 'nt', 'Uses POSIX file permissions')
    def test_insecure_file_or_symlink_is_not_a_wallet(self):
        wallet.save(self.path, self.scope, TOKEN)
        self.path.chmod(0o644)
        self.assertNotIn('amount', self.query())
        original = self.path.rename(self.path.with_suffix('.original'))
        original.chmod(0o600)
        self.path.symlink_to(original)
        self.assertNotIn('amount', self.query())
        self.fetch.assert_not_called()

    def test_gateway_entry_provider_and_model_account_are_independent(self):
        wallet.save(self.path, self.scope, TOKEN)
        self.server.auth.draft_identity = 'new-gateway'
        self.assertEqual(self.query()['status'], 'unbound')
        self.server.auth.draft_identity = 'gateway'
        self.assertNotEqual(wallet.scope(self.server, 'codex:' + '0'*32, self.server.bridge.account, self), self.scope)
        self.config.write_text('profile = "second"\n' + CONFIG)
        self.assertEqual(self.query()['status'], 'unbound')
        self.config.write_text(CONFIG)
        self.change_model('synthetic-model-b')
        self.assertEqual(self.query()['status'], 'unbound')
        self.config.write_text(CONFIG.replace('ai.wegoo.site', 'ai.wegoo.site.attacker.invalid'))
        self.assertEqual(self.query()['status'], 'unsupported')
        self.fetch.assert_not_called()

    def test_revoke_or_replace_while_request_in_flight(self):
        for operation in (lambda: self.path.unlink(), lambda: wallet.save(self.path, self.scope, TOKEN),
                          lambda: self.change_model('synthetic-model-b')):
            wallet.save(self.path, self.scope, TOKEN)
            self.fetch.side_effect = lambda token, **_: (operation(), self.result)[1]
            answer = self.query(True)
            self.assertNotIn('amount', answer)
            self.assertEqual(answer['status'], 'unbound')
            self.assertIsNone(self.server.bridge.account.wallet_cache.cached)

    def test_coalescing_and_timeout_do_not_block_login_or_keep_stale_amount(self):
        wallet.save(self.path, self.scope, TOKEN)
        started, finish = threading.Event(), threading.Event()
        def fetch(token, **_):
            started.set()
            self.assertTrue(finish.wait(3))
            return self.result
        self.fetch.side_effect = fetch
        results = []
        worker = threading.Thread(target=lambda: results.append(self.query()))
        worker.start()
        self.assertTrue(started.wait(2))
        self.assertFalse(self.server.bridge.account.lock.locked())
        try:
            cache = self.server.bridge.account.wallet_cache
            pending = next(iter(cache.pending.values()))
            original = pending.result
            with patch.object(pending, 'result', side_effect=lambda **kwargs: (finish.set(), original(**kwargs))[1]):
                results.append(self.query())
        finally:
            finish.set()
            worker.join(3)
        self.assertEqual(len(results), 2)
        self.assertEqual(results[0]['binding'], results[1]['binding'])
        self.fetch.assert_called_once_with(TOKEN, permitted=ANY)
        self.fetch.side_effect = wegoo.WalletError('unauthorized')
        self.assertEqual(self.query(True)['status'], 'unauthorized')
        self.assertNotIn('amount', self.query())

    def test_terminal_only_and_no_credentials_on_the_local_control_channel(self):
        record = {'instanceId': 'instance', 'accountsManagement': True}
        manager = SimpleNamespace(directory=self.home, record=self.home / 'control', inspect=lambda: {'instance': 'instance'})
        manager.record.write_text(json.dumps(record))
        output = io.StringIO()
        confirm = Mock()
        with contextlib.redirect_stdout(output), patch.object(command, 'request_pairing', return_value={'scope': self.scope}) as rpc, \
                patch.object(command.getpass, 'getpass', return_value=TOKEN) as prompt, patch.object(command.sys.stdin, 'isatty') as tty:
            tty.return_value = False
            with self.assertRaises(ValueError):
                command.command(manager, ['bind', 'codex'], confirm)
            prompt.assert_not_called()
            tty.return_value = True
            command.command(manager, ['bind', 'codex'], confirm)
            command.command(manager, ['status', 'codex'], confirm)
            self.assertEqual(wallet.load(self.path, self.scope)['token'], TOKEN)
            if os.name != 'nt':
                self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
            self.assertNotIn(TOKEN, str(rpc.call_args_list) + output.getvalue())
            rpc.side_effect = [{'scope': self.scope}, {'scope': '1'*64}]
            with self.assertRaisesRegex(ValueError, '变化'):
                command.command(manager, ['bind', 'codex'], confirm)
            command.command(manager, ['unbind', 'codex'], confirm)
            self.assertFalse(self.path.exists())
        self.fetch.assert_not_called()


class PrivateAPI(AccountFixture, private.WorkspaceEndpoint):
    def setUp(self):
        super().setUp()
        self.headers = self.login()
        self.account_setup()
        wallet.save(self.path, self.scope, TOKEN)

    def request(self, method, path, *args, **kwargs):
        if method == 'config/read':
            return self.request_config(method, path)
        return super().request(method, path, *args, **kwargs)

    def test_key_quota_without_wallet_uses_current_route_and_discards_late_replies(self):
        self.path.unlink()
        config = CONFIG.replace('https://ai.wegoo.site/v1', RELAY).replace(
            'requires_openai_auth = true', f'experimental_bearer_token = "{KEY}"')
        self.config.write_text(config)
        auth = self.request('GET', '/api/auth', headers=self.headers)[2]
        self.assertEqual(auth['keyQuota'], 1)
        route = '/api/account/quota?client=codex&wallet=1'
        def query(suffix='&keyQuota=1'):
            status, _, body = self.request('GET', route + suffix, headers=self.headers)
            self.assertEqual(status, 200)
            return body

        with patch.object(wegoo, 'key_quota', return_value=self.result) as fetch:
            self.assertEqual(query('')['status'], 'unbound')
            fetch.assert_not_called()
            first = query()
            self.assertEqual((first['kind'], first['amount'], first['entry']), ('keyQuota', '17.20', 'codex'))
            self.assertNotIn(KEY, str(first))
            self.assertFalse(self.path.exists())
            self.assertEqual(query()['binding'], first['binding'])
            fetch.assert_called_once_with(RELAY, KEY, permitted=ANY)
            def replace_key(endpoint, key, *, permitted):
                self.assertTrue(permitted())
                self.config.write_text(config.replace(KEY, KEY + 'changed'))
                self.assertFalse(permitted())
                return self.result
            fetch.side_effect = replace_key
            stale = query('&keyQuota=1&refresh=1')
            self.assertEqual(stale['status'], 'unbound')
            self.assertNotIn('amount', stale)
            self.assertIsNone(self.server.bridge.account.wallet_cache.cached)
        self.fetch.assert_not_called()

    def test_bound_wallet_still_has_priority_over_key_quota(self):
        with patch.object(wegoo, 'key_quota') as fetch:
            result = self.request('GET', '/api/account/quota?client=codex&wallet=1&keyQuota=1',
                                  headers=self.headers)[2]
            self.assertEqual(result['kind'], 'wallet')
            fetch.assert_not_called()

    def test_relay_routes_use_the_existing_quota_contract_and_separate_bindings(self):
        route = '/api/account/quota?client=codex&wallet=1'
        def query(suffix=''):
            code, _, body = self.request('GET', route + suffix, headers=self.headers)
            self.assertEqual(code, 200)
            return body

        config = CONFIG.replace('requires_openai_auth = true',
                                'requires_openai_auth = false\nexperimental_bearer_token = "synthetic-model"')
        for index, host in enumerate(('api-us.wegoo.site', 'api-us.wegoo.ai', 'api-cn.wegoo.ai', 'api-cf.wegoo.ai')):
            with self.subTest(host=host):
                base = f'https://{host}/v1' + ('/' if index % 2 else '')
                self.config.write_text(config.replace('https://ai.wegoo.site/v1', base))
                before = self.fetch.call_count
                missing = query()
                self.assertEqual((missing['source'], missing['status']), ('Wegoo', 'unbound'))
                self.assertNotIn('amount', missing)
                self.assertEqual(self.fetch.call_count, before)
                identity = wallet.local_scope(self.server, {'action': 'walletScope', 'entry': 'codex'})['scope']
                wallet.save(self.path, identity, TOKEN)
                result = query()
                self.assertEqual((result['kind'], result['source'], result['amount'], result['currency']),
                                 ('wallet', 'Wegoo', '17.20', 'CNY'))
                self.assertEqual(query()['binding'], result['binding'])
                self.assertEqual(self.fetch.call_count, before + 1)
                self.assertEqual(query('&refresh=1')['status'], 'ok')
                self.assertEqual(self.fetch.call_count, before + 2)
                self.fetch.assert_called_with(TOKEN, permitted=ANY)
                for secret in (TOKEN, 'synthetic-model', identity, host):
                    self.assertNotIn(secret, str(result))
        self.config.write_text(self.config.read_text().replace('synthetic-model', 'changed-model'))
        self.assertEqual(query()['status'], 'unbound')

    def test_relay_requires_a_reviewed_https_base_with_no_overrides(self):
        for endpoint in ('http://api-us.wegoo.site/v1', 'https://api-us.wegoo.site.attacker.invalid/v1',
                         'https://other.wegoo.ai/v1', 'https://api-cf.wegoo.ai/v1?other=1',
                         'https://api-cn.wegoo.ai/v1/extra', 'https://api-us.wegoo.ai:8443/v1',
                         'https://api-us.wegoo.ai@attacker.invalid/v1'):
            with self.subTest(endpoint=endpoint):
                config = CONFIG.replace('https://ai.wegoo.site/v1', endpoint)
                self.assertIsNone(wallet._route(load_toml(config)))
        config = CONFIG.replace('ai.wegoo.site', 'api-us.wegoo.site')
        self.assertIsNone(wallet._route(load_toml(config + 'http_headers = { "X-Route" = "other" }')))
        self.fetch.assert_not_called()

    def test_negotiation_and_only_fixed_read_parameters(self):
        auth = self.request('GET', '/api/auth', headers=self.headers)[2]
        self.assertEqual((auth['accountQuota'], auth['walletQuota']), (1, 1))
        route = '/api/account/quota?client=codex'
        for suffix in ['&keyQuota=1', '&wallet=1&keyQuota=2', '&wallet=1&keyQuota=1&keyQuota=1',
                       '&wallet=2', '&wallet=1&wallet=1', '&refresh=1', '&wallet=1&url=other', '&token=ignored']:
            self.assertEqual(self.request('GET', route + suffix, headers=self.headers)[0], 400)
        self.assertEqual(self.request('GET', route, headers=self.headers)[2]['status'], 'unsupported')
        self.fetch.assert_not_called()
        result = self.request('GET', route + '&wallet=1', headers=self.headers)[2]
        self.assertEqual(result['amount'], '17.20')
        self.assertNotIn(TOKEN, str(result))
        self.fetch.assert_called_once_with(TOKEN, permitted=ANY)
