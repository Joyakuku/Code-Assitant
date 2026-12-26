"""Regression checks for the shared settings and terminal boundaries."""
from contextlib import contextmanager
from types import SimpleNamespace
import threading
import unittest
from unittest.mock import Mock, patch
import uuid

from bridge.api import validation as api
from bridge.app.service import Bridge
from bridge.clients.codex.remote import RemoteStore
from bridge.clients.errors import BridgeUnavailable
from bridge.clients.manager import DesktopWorkspace
from bridge.features import validation
from bridge.features.terminals.operations import dispatch


class SharedFieldErrors(unittest.TestCase):
    def test_compatibility_and_connection_field(self):
        self.assertIs(api.FieldError, validation.FieldError)
        self.assertIs(api.at_field, validation.at_field)
        self.assertEqual(api.FieldError('bad', 'name', 'row').validation,
                         {'field': 'name', 'connectionId': 'row'})
        problem = ValueError('invalid')
        with self.assertRaises(api.FieldError) as raised:
            validation.at_field('theme', Mock(side_effect=problem))
        self.assertIs(raised.exception.__cause__, problem)
        self.assertEqual(raised.exception.validation, {'field': 'theme', 'connectionId': None})
        with self.assertRaises(OSError):
            api.at_field('theme', Mock(side_effect=OSError('read failed')))
        self.assertEqual(api.at_field('theme', str, 3), '3')


class SharedTerminalDispatch(unittest.TestCase):
    def setUp(self):
        self.sid = str(uuid.uuid4())
        self.params = {'id': str(uuid.uuid4())}
        self.terminals = Mock()
        self.store = RemoteStore('test-alias')
        self.store.get = Mock(return_value={'cwd': '/project'})
        self.bridge = SimpleNamespace(store=self.store, terminals=self.terminals, host='ssh:test-alias', local=False)

    def test_remote_open_keeps_the_alias_and_resolves_the_directory_only_when_needed(self):
        self.terminals.open_session.return_value = {'id': self.params['id']}
        with patch('bridge.app.service.ssh_read', return_value={'cwd': '/home/fixture'}) as read:
            Bridge.terminal(self.bridge, self.sid, 'phone', 'open', dict(self.params, directory='home'))
            args = self.terminals.open_session.call_args.args
            self.assertEqual(args[:3], ('phone', self.sid, self.params['id']))
            self.assertEqual(args[-1], 'test-alias')
            self.store.get.assert_not_called()
            read.assert_not_called()
            self.assertEqual(args[3](), '/home/fixture')
            self.assertEqual(read.call_args.args[0], 'test-alias')
            Bridge.terminal(self.bridge, self.sid, 'phone', 'start', dict(self.params, command='fixture'))
            self.terminals.start.assert_called_once_with(
                'phone', self.sid, self.params['id'], '/project', 'fixture', 'test-alias')
            self.assertEqual(read.call_count, 1)

    def test_failed_remote_binding_cannot_dispatch_to_a_local_process(self):
        for alias, reader in [(None, None), ('', Mock()), ('target', None), (None, Mock())]:
            for action in ('info', 'open', 'start'):
                with self.subTest(alias=alias, action=action), self.assertRaises(ValueError):
                    dispatch(self.store, self.terminals, 'other', False, self.sid, 'phone', action,
                             self.params, remote_alias=alias, reader=reader)
        self.assertEqual(self.terminals.mock_calls, [])
        self.store.get.assert_not_called()

    def test_bridge_entry_closes_before_routing_to_a_store(self):
        visits = []
        @contextmanager
        def host(identifier):
            visits.append(identifier)
            yield
        self.bridge.entry_gate = SimpleNamespace(host=host)
        self.bridge.closed = threading.Event()
        self.bridge.closed.set()
        with self.assertRaisesRegex(ValueError, '入口已关闭'):
            Bridge.terminal(self.bridge, self.sid, 'phone', 'open', self.params)
        self.assertEqual(visits, ['ssh:test-alias'])
        self.assertEqual(self.terminals.mock_calls, [])

    def test_desktop_workspace_uses_verified_identifier_and_rechecks_binding_under_lock(self):
        lock = threading.Lock()
        def enabled(provider):
            self.assertEqual(provider, 'deepseek')
            self.assertTrue(lock.locked())
        manager = SimpleNamespace(locks={'deepseek': lock}, client_lock=threading.Lock(),
                                  terminals=self.terminals, require_enabled=enabled,
                                  binding_epochs={'deepseek': 3}, binding_changes={'deepseek': False})
        workspace = DesktopWorkspace(manager, 'deepseek', 'session', 'fixture-root', epoch=3)
        self.terminals.open_session.return_value = {}
        workspace.terminal(None, 'phone', 'open', self.params)
        args = self.terminals.open_session.call_args.args
        self.assertEqual(args[:3], ('phone', workspace.identifier, self.params['id']))
        self.assertIsNone(args[-1])
        for epoch, changing in [(4, False), (3, True)]:
            manager.binding_epochs['deepseek'] = epoch
            manager.binding_changes['deepseek'] = changing
            with self.assertRaises(BridgeUnavailable):
                workspace.terminal(None, 'phone', 'open', self.params)
        self.assertEqual(self.terminals.open_session.call_count, 1)
