"""Exercise only the isolated Serve listener and passive session adapters."""
import hashlib
import json
from unittest.mock import Mock, patch

import private_workspace_http as private
from bridge.clients.errors import BridgeUnavailable, TemporaryReadFailure

PATH = '/api/session/resume'
SID = '11111111-1111-4111-8111-111111111111'
ACCOUNT = 'b' * 64
KEY = 'a' * 24 + '-1'
VERSION = 'f' * 24


def digest(entry, host, sid):
    key = json.dumps([entry, host, sid], separators=(',', ':'))
    values = [key, ACCOUNT, '/工程', 'owner', 'provider', 'auth', 'desktop']
    return hashlib.sha256(json.dumps(values, ensure_ascii=False, separators=(',', ':')).encode()).hexdigest()


class Resume(private.WorkspaceEndpoint):
    def setUp(self):
        super().setUp()
        self.headers = {**self.login(), 'Content-Type': 'application/json'}
        self.auth = self.request('GET', '/api/auth', headers=self.headers)[2]
        self.assertEqual(self.auth['sessionResume'], 1)
        self.meta = dict(id=SID, cwd='/工程', owner='owner', provider='provider', auth='auth',
                         access={'runtime': 'desktop'}, draftAccountIdentity=ACCOUNT)
        self.row = {'host': 'local', 'id': SID, 'cwd': '/工程'}
        self.target = self.server.bridge
        self.target.hosts = Mock()
        self.target.hosts.hosts.return_value = {}
        self.target.list = Mock(return_value=([self.row], []))
        self.page = {'meta': self.meta, 'rows': [], 'index': [{'key': KEY}], 'unchanged': [KEY]}
        self.target.timeline_read = Mock(return_value=self.page)
        self.target.activate = Mock(side_effect=AssertionError('activation'))
        self.body = dict(entry='codex', host='local', id=SID, limit=50, anchor=KEY,
                         gatewayId=self.auth['sessionSync']['gatewayId'], identity=self.auth['sessionSync']['identity'],
                         binding=digest('codex', 'local', SID), known=[KEY + ':' + VERSION])

    def post(self, **changes):
        status, _, data = self.request('POST', PATH, {**self.body, **changes}, self.headers)
        return status, data

    def test_verified_passive_member_and_delta(self):
        status, data = self.post()
        self.assertEqual(status, 200)
        self.assertEqual(data['status'], 'ready')
        self.assertTrue(data['anchorInPage'])
        self.assertEqual(data['member'], self.row)
        self.assertEqual(data['page']['unchanged'], [KEY])
        self.assertEqual(self.target.list.call_args.kwargs['limit'], 101)
        self.assertEqual(self.target.list.call_args.kwargs['member'], SID)
        self.assertTrue(self.target.list.call_args.kwargs['pin_order'])
        self.target.timeline_read.assert_called_once_with(SID, 'sync', sync_mode='recent', limit=50, known={KEY: VERSION})
        self.target.activate.assert_not_called()
        self.target.hosts.hosts.assert_not_called()

    def test_member_limits_cannot_be_overridden_by_a_fresh_page(self):
        self.row['access'] = {'readOnly': True}
        self.assertTrue(self.post()[1]['member']['readOnly'])
        self.row['cwd'] = '/other'
        status, result = self.post()
        self.assertEqual((status, result['status']), (200, 'missing'))
        self.assertNotIn('page', result)

    def test_origin_cookie_csrf_and_scope(self):
        for headers, expected in [({}, 401), ({'Cookie': self.headers['Cookie']}, 403),
                                  ({**self.headers, 'Origin': 'https://other.test'}, 403)]:
            self.assertEqual(self.request('POST', PATH, self.body, headers)[0], expected)
        for change, expected in [({'identity': 'changed'}, 403), ({'gatewayId': 'changed'}, 403),
                                 ({'entry': 'wsl:' + 'f' * 32}, 400), ({'host': 'other'}, 400),
                                 ({'known': self.body['known'] * 2}, 400), ({'known': [None]}, 400),
                                 ({'entry': 'deepseek:' + 'a'*32}, 403), ({'action': 'activate'}, 400),
                                 ({'limit': 51}, 400), ({'anchor': 'x' * 129}, 400)]:
            self.assertEqual(self.post(**change)[0], expected, change)
        self.assertEqual(self.request('POST', PATH+'?entry=', self.body, self.headers)[0], 400)
        self.target.list.assert_not_called()
        self.target.timeline_read.assert_not_called()

    def test_no_lookup_or_default_outside_directory(self):
        for records in [[], [self.row, self.row], [dict(self.row, sideChat=True)],
                        [dict(self.row, archived=True)], [dict(self.row, readable=False)]]:
            self.target.list.return_value = records, []
            self.assertEqual(self.post()[1]['status'], 'missing')
        self.assertEqual([c.kwargs['limit'] for c in self.target.list.call_args_list[:2]], [101, 10001])
        self.target.timeline_read.assert_not_called()

    def test_binding_rejection_never_returns_body(self):
        for key in ('cwd', 'owner', 'provider', 'auth', 'draftAccountIdentity', 'access', 'id'):
            altered = dict(self.meta)
            altered[key] = {'runtime': 'other'} if key == 'access' else 'changed'
            self.target.timeline_read.return_value = dict(self.page, meta=altered)
            status, data = self.post()
            self.assertEqual((status, data['status']), (200, 'missing'))
            self.assertNotIn('page', data)
        self.target.timeline_read.return_value = dict(self.page, meta=dict(self.meta, loadingHistory=True))
        self.assertEqual(self.post()[1]['status'], 'preparing')

    def test_disabled_during_sync(self):
        manager = self.server.desktop_sessions = Mock()
        manager.navigation_clients.side_effect = [['codex'], []]
        self.assertEqual(self.post()[0], 403)
        manager.clients_status.assert_not_called()

    def test_explicit_deepseek_never_uses_default(self):
        entry = 'deepseek:' + 'a'*32
        manager = self.server.desktop_sessions = Mock()
        manager.navigation_clients.return_value = [entry]
        adapter = manager.resolve_instance.return_value
        adapter.list_with_activity.return_value = {'sessions': [self.row], 'readOnly': True}
        adapter.history_sync.return_value = {'session': self.meta, 'rows': [], 'draftAccountIdentity': ACCOUNT}
        status, data = self.post(entry=entry, binding=digest(entry, 'local', SID), known=[])
        self.assertEqual((status, data['status']), (200, 'ready'))
        self.assertTrue(data['member']['readOnly'])
        manager.resolve_instance.assert_called_once_with('deepseek', entry, require_enabled=True)
        manager.history_sync.assert_not_called()
        manager.clients_status.assert_not_called()
        adapter.history_sync.assert_called_once_with('deepseek', SID, 'recent', {'limit': 50, 'known': {}})
        self.target.timeline_read.assert_not_called()

    def deepseek(self):
        manager = self.server.desktop_sessions = Mock()
        manager.navigation_clients.return_value = ['deepseek']
        manager.list_with_activity.return_value = {'sessions': [self.row]}
        self.body.update(entry='deepseek', binding=digest('deepseek', 'local', SID))
        return manager

    def test_deepseek_resume_has_a_single_native_window_and_rechecks_member(self):
        self.assertEqual(self.auth['sessionResumeScan'], 1)
        self.assertEqual(self.post(scanWindow=1)[0], 400)
        manager = self.deepseek()
        token = 'c' * 32
        for invalid in ({'scan': token}, {'scanWindow': True}, {'scanWindow': 0},
                        {'scanWindow': 1, 'continuity': 1}, {'scanWindow': 1, 'scan': 12},
                        {'scanWindow': 1, 'scan': 'not-valid'}, {'scanWindow': 1, 'scan': token.upper()}):
            self.assertEqual(self.post(**invalid)[0], 400)
        manager.list_with_activity.assert_not_called()
        manager.history_sync.side_effect = [
            {'pending': True, 'scan': token},
            {'session': self.meta, 'rows': [], 'draftAccountIdentity': ACCOUNT}]
        status, data = self.post(scanWindow=1)
        self.assertEqual((status, data), (200, dict(entry='deepseek', host='local', status='preparing',
                                                     reason='scan', scan=token)))
        manager.history_sync.assert_called_once()
        first = manager.history_sync.call_args
        self.assertEqual(first.kwargs['scan_scope'][0], 'resume')
        self.assertEqual(first.kwargs['scan_scope'][2:], ('deepseek', self.body['binding'], KEY))
        self.assertNotIn('scan', first.args[-1])
        self.assertEqual(self.post(scanWindow=1, scan=token)[1]['status'], 'ready')
        second = manager.history_sync.call_args
        self.assertEqual(first.kwargs, second.kwargs)
        self.assertEqual(second.args[-1], {**first.args[-1], 'scan': token})
        self.assertEqual(manager.list_with_activity.call_count, 2)
        self.row['archived'] = True
        self.assertEqual(self.post(scanWindow=1, scan=token)[1]['reason'], 'revoked')
        self.assertEqual(manager.history_sync.call_count, 2)

    def test_unknown_scan_and_legacy_resume_never_loop_or_disclose_a_partial_page(self):
        manager = self.deepseek()
        manager.history_sync.return_value = {'pending': True, 'scanExhausted': True}
        status, result = self.post(scanWindow=1)
        self.assertEqual((status, result['reason']), (200, 'scan_exhausted'))
        self.assertNotIn('scan', result)
        manager.history_sync.return_value = {'pending': True, 'scanReset': True}
        result = self.post(scanWindow=1, scan='e'*32)[1]
        self.assertEqual(result['reason'], 'scan_reset')
        self.assertNotIn('page', result)
        manager.history_sync.return_value = {'pending': True, 'scan': 'c'*32}
        result = self.post()[1]
        self.assertEqual(result['reason'], 'reload')
        self.assertNotIn('scan', result)
        self.assertEqual(manager.history_sync.call_count, 3)

    def test_revoked_during_a_slow_scan_discloses_no_cursor(self):
        manager = self.deepseek()
        def revoked(*args, **kwargs):
            self.server.auth.logout(self.headers['Cookie'].split('=', 1)[1])
            return {'pending': True, 'scan': 'a' * 32}
        manager.history_sync.side_effect = revoked
        status, body = self.post(scanWindow=1)
        self.assertEqual(status, 401)
        self.assertNotIn('scan', body)
        self.assertNotIn('page', body)

    def test_directory_outage_only_prepares_known_transient_reads(self):
        manager = self.deepseek()
        for transient in (TimeoutError(), TemporaryReadFailure('offline'), PermissionError(13, 'PRIVATE')):
            manager.list_with_activity.side_effect = transient
            self.assertEqual(self.post(scanWindow=1), (200, {'entry': 'deepseek', 'host': 'local',
                                                             'status': 'preparing', 'reason': 'unavailable'}))
        manager.list_with_activity.side_effect = PermissionError('disabled')
        status, body = self.post(scanWindow=1)
        self.assertEqual(status, 403)
        self.assertNotIn('code', body)
        manager.list_with_activity.side_effect = BridgeUnavailable('binding mismatch')
        self.assertEqual(self.post(scanWindow=1)[0], 400)
        manager.history_sync.assert_not_called()

    def test_session_denial_is_not_an_identity_or_endpoint_denial(self):
        self.target.timeline_read.side_effect = PermissionError('PRIVATE')
        path = f'/api/sessions/{SID}/sync?host=local&mode=recent'
        for status, body in [self.post(), self.request('GET', path, headers=self.headers)[::2]]:
            self.assertEqual((status, body['code']), (403, 'session_denied'))
            self.assertNotIn('PRIVATE', str(body))
        self.assertNotIn('code', self.post(identity='different')[1])
        self.assertNotIn('code', self.request('POST', PATH, self.body, {**self.headers, 'X-CSRF-Token': 'bad'})[2])
        self.target.timeline_read.side_effect = PermissionError(13, 'PRIVATE')
        status, _, body = self.request('GET', path, headers=self.headers)
        self.assertEqual((status, body['code']), (409, 'desktop_unavailable'))
        self.assertNotIn('PRIVATE', str(body))
        def revoked(*args, **kwargs):
            self.server.auth.logout(self.headers['Cookie'].split('=', 1)[1])
            raise PermissionError('PRIVATE')
        self.target.timeline_read.side_effect = revoked
        self.assertEqual(self.post()[0], 401)

    def test_watch_and_background_distinguish_local_denial_from_disk_errors(self):
        path = f'/api/sessions/{SID}/sync?host=local&mode='
        for exc, expected in ((PermissionError('PRIVATE'), (403, 'session_denied')),
                              (PermissionError(13, 'PRIVATE'), (409, 'desktop_unavailable')),
                              (TemporaryReadFailure('PRIVATE'), (409, 'desktop_unavailable'))):
            self.target.timeline_read.side_effect = exc
            with patch('bridge.api.background._resolve', return_value=(self.target, object(), 1)):
                for mode in ('recent', 'watch', 'recent&background=1', 'watch&background=1'):
                    with self.subTest(mode=mode, error=type(exc).__name__):
                        status, _, body = self.request('GET', path + mode, headers=self.headers)
                        self.assertEqual((status, body.get('code')), expected)
                        self.assertNotIn('PRIVATE', str(body))
            self.target.sync_watch_source = Mock(side_effect=exc)
            status, _, body = self.request('GET', path + 'watch&waitMs=20&ifVersion=' + VERSION,
                                           headers=self.headers)
            self.target.sync_watch_source.assert_called_once()
            self.assertEqual((status, body.get('code')), expected)
        with patch('bridge.api.background._resolve', side_effect=PermissionError('device')):
            status, _, body = self.request('GET', path + 'recent&background=1', headers=self.headers)
            self.assertEqual(status, 403)
            self.assertNotIn('code', body)

    def test_rotating_csrf_during_denied_read_does_not_report_local_denial(self):
        def rotate(*args, **kwargs):
            for row in self.server.auth.sessions.values():
                row['csrf'] = 'different'
            raise PermissionError('PRIVATE')
        self.target.timeline_read.side_effect = rotate
        status, response = self.post()
        self.assertEqual(status, 403)
        self.assertNotIn('code', response)
        self.assertNotIn('PRIVATE', str(response))

    def test_read_fence_is_optional_and_bound_to_stable_passive_source(self):
        self.assertEqual(self.auth['sessionContinuity'], 1)
        self.target.continuity_stamp = Mock(return_value=('instance', 3, 'file'))
        self.assertNotIn('continuity', self.post()[1]['page'])
        data = self.post(continuity=1)[1]
        self.assertRegex(data['page']['continuity'], '^[a-f0-9]{32}$')
        self.target.continuity_stamp.side_effect = [('instance', 3), ('instance', 4)]
        self.assertNotIn('continuity', self.post(continuity=1)[1]['page'])
        self.assertEqual(self.post(continuity=True)[0], 400)

    def test_recent_sync_checkpoint_is_opt_in_and_never_disclosed_after_logout(self):
        path = f'/api/sessions/{SID}/sync?host=local&mode=recent&limit=50'
        self.target.continuity_stamp = Mock(return_value=('session', 1))
        self.assertNotIn('continuity', self.request('GET', path, headers=self.headers)[2])
        self.target.continuity_stamp.assert_not_called()
        requested = path + '&continuity=1'
        status, _, data = self.request('GET', requested, headers=self.headers)
        self.assertEqual(status, 200)
        self.assertRegex(data['continuity'], '^[a-f0-9]{32}$')
        for altered in (requested + '&continuity=1', requested.replace('recent', 'watch'),
                        requested.replace('continuity=1', 'continuity=0')):
            self.assertEqual(self.request('GET', altered, headers=self.headers)[0], 400)

        def revoke(*args, **kwargs):
            self.server.auth.logout(self.headers['Cookie'].split('=', 1)[1])
            return self.page

        self.target.timeline_read.side_effect = revoke
        status, _, data = self.request('GET', requested, headers=self.headers)
        self.assertEqual(status, 401)
        self.assertNotIn('continuity', data)
        self.assertNotIn('meta', data)
        self.target.activate.assert_not_called()

    def test_change_between_read_and_subscribe_and_process_restart(self):
        from bridge.features.network.updates import UpdateBroker
        from bridge.api.updates import parse_specs
        from unittest.mock import patch
        broker = UpdateBroker()
        spec = dict(kind='session', provider='codex', host='local', entry='', id=SID)
        for scenario in ('same', 'change', 'restarted', 'owner', 'target', 'expired', 'absent'):
            with patch('bridge.features.network.updates.time.monotonic', return_value=1):
                ticket = broker.remember('owner', spec, (1, 2))
            self.assertEqual(parse_specs({'specs': [dict(spec, continuity=ticket)]})[0]['continuity'], ticket)
            other = UpdateBroker() if scenario == 'restarted' else broker
            with patch('bridge.features.network.updates.time.monotonic', return_value=40 if scenario == 'expired' else 2):
                valid = other.consume(ticket, 'guest' if scenario == 'owner' else 'owner',
                    dict(spec, id='other') if scenario == 'target' else spec,
                    None if scenario == 'absent' else (1, 3 if scenario == 'change' else 2))
                self.assertEqual(valid, scenario == 'same', scenario)
                self.assertFalse(other.consume(ticket, 'owner', spec, (1, 2)))
        with self.assertRaises(ValueError):
            parse_specs({'specs': [dict(spec, continuity='invalid')]})

    def test_transient_history_is_not_authoritative_absence(self):
        self.target.timeline_read.side_effect = KeyError('racing history')
        self.assertEqual(self.post()[1], dict(entry='codex', host='local', status='preparing', reason='unavailable'))
        self.target.timeline_read.side_effect = None
        for patch, expected in [({'reset': True}, ('preparing', 'reload')),
                                ({'readable': False}, ('missing', 'revoked')),
                                ({'meta': dict(self.meta, owner='changed')}, ('missing', 'conflict'))]:
            self.target.timeline_read.return_value = dict(self.page, **patch)
            data = self.post()[1]
            self.assertEqual((data['status'], data['reason']), expected)
            self.assertNotIn('page', data)

    def test_desktop_detach_requires_a_full_passive_reload(self):
        detached = dict(self.meta, connected=False, access=dict(source='desktop'))
        self.target.timeline_read.return_value = dict(self.page, meta=detached)
        data = self.post()[1]
        self.assertEqual((data['status'], data['reason']), ('preparing', 'reload'))
        self.assertNotIn('page', data)
        self.assertNotIn('member', data)
        self.target.timeline_read.return_value['meta']['auth'] = 'wrong'
        self.assertEqual(self.post()[1]['reason'], 'conflict')
        self.target.timeline_read.side_effect = PermissionError('revoked')
        self.assertEqual(self.post()[0], 403)

    def test_quota_requires_the_enabled_entry_and_strips_account_material(self):
        from contextlib import nullcontext
        import time
        self.assertEqual(self.auth['accountQuota'], 1)
        route = '/api/account/quota?client=codex'
        self.assertEqual(self.request('GET', route)[0], 401)
        self.assertEqual(self.request('GET', route+'&client=codex', headers=self.headers)[0], 400)
        self.assertEqual(self.request('GET', route+':unknown', headers=self.headers)[0], 403)
        account = self.target.account = Mock()
        account.lock, account.rpc.return_value = nullcontext(), nullcontext()
        identity = dict(loginType='chatgpt', _routeCacheKey='private-route', email='hidden')
        account.context.return_value = identity
        account.limits.return_value = dict(updatedAt=time.time(), limits=[
            dict(name='Codex', windows=[dict(remainingPercent=35)])])
        status, _, result = self.request('GET', route, headers=self.headers)
        self.assertEqual((status, result['status']), (200, 'ok'))
        self.assertNotIn('hidden', str(result))
        self.assertNotIn('private-route', str(result))
        self.assertTrue(0 < result['validFor'] <= 300)
        account.limits.assert_called_once_with(None, identity, refresh=False)
        status, _, fresh = self.request('GET', route+'&wallet=1&refresh=1', headers=self.headers)
        self.assertEqual((status, fresh['binding']), (200, result['binding']))
        account.limits.assert_called_with(None, identity, refresh=True)
        account.context.side_effect = [identity, dict(identity, _routeCacheKey='changed')]
        result = self.request('GET', route, headers=self.headers)[2]
        self.assertEqual((result['status'], result['windows']), ('unavailable', []))
