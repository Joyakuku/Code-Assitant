"""Public descriptions are projections, never gateway error strings or private records."""
from dataclasses import replace
import unittest

from bridge.app import desktop_health as health
from bridge.app.console import Status


class DesktopHealth(unittest.TestCase):
    def setUp(self):
        self.s = Status('网关运行中', '', 'test', registered=True, desktop='已连接')
        self.row = {'id': 'claude', 'installed': True, 'enabled': True, 'target': 'fixture',
                    'connected': False, 'running': True}

    def application(self, app='claude', **attributes):
        return health.application(app, dict(self.row, **attributes), {'state': 'fresh'}, True)

    def test_only_verified_leftover_has_reclaim(self):
        for state in ('active', 'starting', 'draining', 'unknown', 'children', 'unverified', 'incomplete'):
            card = health.codex(self.s, dict(state=state, confirmation='opaque'), self.row)
            self.assertNotEqual(card.primary, 'reclaim', state)
        self.assertFalse(health.codex(self.s, dict(state='orphan'), self.row).primary)
        orphan = health.codex(self.s, dict(state='orphan', confirmation='opaque'), self.row)
        self.assertEqual((orphan.primary, orphan.code, orphan.disable), ('reclaim', 'CDX-ORPHAN', False))
        self.assertNotIn('opaque', repr(orphan))

    def test_connected_does_not_claim_registered(self):
        card = health.codex(replace(self.s, registered=False), {}, self.row)
        self.assertEqual((card.label, card.tone, card.primary, card.disable), ('已连接', 'ok', 'register', True))
        self.assertIn(('启动入口', '未登记'), card.facts)
        pending = health.codex(self.s, dict(state='active', adapter='pending'), self.row)
        self.assertEqual(pending.tone, 'ok')
        self.assertIn('正常退出', pending.detail)

    def test_migration_waits_for_active_desktop_without_a_second_registration(self):
        state = replace(self.s, desktop='等待迁移', registered=None)
        card = health.codex(state, dict(state='active', adapter='pending'), self.row)
        self.assertEqual(card.label, '等待退出')
        self.assertFalse(card.primary or card.disable)
        self.assertIn(('桌面通道', '暂不可用'), card.facts)
        self.assertIn('等待启动', card.detail)
        idle = health.codex(state, dict(state='empty', adapter='pending'), self.row)
        self.assertEqual(idle.label, '正在迁移')

    def test_current_session_access_is_not_a_request_for_permission(self):
        card = self.application('zcode', setupStatus='session-access')
        self.assertEqual(card.label, '会话可用')
        self.assertFalse(card.code or card.primary)
        self.assertIn('原生会话', card.detail)

    def test_retry_is_narrow_and_requires_current_installation(self):
        for app in ('deepseek', 'claude'):
            for setup in ('failed', 'timeout', 'needs-retry'):
                self.assertEqual(self.application(app, setupStatus=setup).primary, 'connect')
                for attr in (dict(target=''), dict(installed=None), dict(connected=None), dict(enabled=None),
                             dict(connectionState='starting'), dict(connectionState='needs-initialization')):
                    self.assertFalse(self.application(app, setupStatus=setup, **attr).primary)
            for setup in ('needs-permission', 'needs-trust', 'needs-unlock', 'needs-developer-mode',
                          'unsupported', 'recovery-required', 'restart-required', 'needs-initialization'):
                self.assertFalse(self.application(app, setupStatus=setup).primary)
        for app in ('antigravity', 'zcode'):
            self.assertFalse(self.application(app, setupStatus='timeout').primary)

    def test_manual_never_offers_gateway_launch(self):
        for attrs in ({'manual': True}, {'webProfile': True}):
            card = self.application('deepseek', setupStatus='timeout', **attrs)
            self.assertFalse(card.primary)
            self.assertEqual(card.facts[0][1], '手动绑定')
            self.assertEqual(card.name, 'DSH Web' if 'webProfile' in attrs else 'DSH')

    def test_past_connection_does_not_grant_current_status(self):
        for state in ('failed', 'pending', 'stale'):
            row = dict(self.row, connected=None, lastConnected=True)
            card = health.application('claude', row, dict(state=state, ageSeconds=87), True)
            self.assertNotEqual(card.tone, 'ok')
            self.assertIn(('应用通道', '上次已连接'), card.facts)
            self.assertFalse(card.primary)
        offline = health.cards(replace(self.s, instance=''), {})
        self.assertTrue(all(not (card.primary or card.disable) for card in offline))

    def test_diagnostics_allowlist_omits_unknown_details(self):
        private = 'sensitive-example-data'
        cards = health.cards(self.s, dict(runtime={'state': private, 'path': private},
            inventory={'state': 'fresh', 'rows': [dict(self.row, setupStatus=private, note=private),
                                                    {'id': private, 'error': private}]}))
        self.assertEqual([c.key for c in cards], ['codex', 'deepseek', 'claude'])
        self.assertNotIn(private, repr(cards))
        for detail, code in ((private, 'NET-SERVE'), ('443' + private, 'NET-443'),
                             ('未登录' + private, 'NET-LOGIN'), ('核验过期' + private, 'NET-STALE')):
            actual, note = health.network_issue(replace(self.s, detail=detail))
            self.assertEqual(actual, code)
            self.assertNotIn(private, note)

    def test_journal_limits_deduplicates_and_preserves_explicit_replies(self):
        log = health.Journal()
        for _ in range(4):
            log.record('Codex', 'CDX-ORPHAN', '需要回收', '确认后处理')
        self.assertEqual(len(log.events), 1)
        log.record('Codex', 'CDX-ORPHAN', '需要回收', '确认后处理', repeat=True)
        self.assertEqual(len(log.events), 2)
        for i in range(37):
            log.record('DSH', 'DSH-TEST', str(i), '')
        self.assertEqual(len(log.events), 30)
        self.assertEqual(log.events[0][3], '36')
        self.assertNotIn('CDX-ORPHAN', log.summary())
