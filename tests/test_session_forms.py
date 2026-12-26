"""One elicitation schema contract for the desktop, WSL and side chats."""

import threading
from types import SimpleNamespace
import unittest
from unittest.mock import Mock

from bridge.app import service
from bridge.features.endpoints import wsl
from bridge.features.sessions import model, side_chat


class SessionFormTests(unittest.TestCase):
    def test_shared_validator_retains_exact_field_types_and_bounds(self):
        for caller in (service, wsl, side_chat):
            self.assertIs(caller.validate_form, model.validate_form)
        schema = {'type': 'object', 'required': ['count'], 'properties': {
            'count': {'type': 'integer', 'minimum': 1, 'maximum': 3},
            'ratio': {'type': 'number', 'minimum': 0, 'maximum': 1},
            'flag': {'type': 'boolean'}, 'choice': {'enum': ['yes', 'no']},
            'name': {'type': 'string', 'minLength': 1, 'maxLength': 2}}}
        valid = {'count': 1.0, 'ratio': .5, 'flag': False, 'choice': 'yes', 'name': '🍵茶'}
        model.validate_form(valid, schema)
        model.validate_form({'count': 3}, schema)
        for change in ({'count': True}, {'count': 1.5}, {'count': 0}, {'count': 4},
                       {'ratio': True}, {'ratio': 1.1}, {'flag': 1}, {'choice': 'other'},
                       {'name': ''}, {'name': 'abc'}, {'extra': 1}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                model.validate_form({**valid, **change}, schema)
        for missing in (None, [], {}):
            with self.subTest(missing=missing), self.assertRaises(ValueError):
                model.validate_form(missing, schema)
        with self.assertRaises(ValueError):
            model.validate_form({}, {'type': 'object', 'properties': {'item': {'type': 'array'}}})

    def test_invalid_accept_never_writes_and_other_actions_discard_content(self):
        schema = {'type': 'object', 'required': ['n'], 'properties': {'n': {'type': 'integer'}}}
        pending = {'id': 'form', '_generation': 'current', 'method': 'mcpServer/elicitation/request',
                   'params': {'requestedSchema': schema}}
        invalid = {'action': 'accept', 'content': {'n': True}}
        for action in ('accept', 'decline', 'cancel'):
            reply = {'action': action, 'content': {'n': 1}}
            expected = {'action': action, 'content': reply['content'] if action == 'accept' else None}
            with self.subTest(action=action, route='desktop'):
                with self.assertRaises(ValueError):
                    service.Bridge._response_payload(pending, invalid)
                _, payload = service.Bridge._response_payload(pending, reply)
                self.assertEqual(payload, {'requestId': 'form', 'response': expected})
            with self.subTest(action=action, route='side'):
                chat = SimpleNamespace(actions=threading.Lock(), lock=threading.Lock(), state={'requests': [pending]},
                                       response_attempts={}, approval_epochs={}, runtime=Mock(), view=Mock(),
                                       queue_event=threading.Event())
                with self.assertRaises(ValueError):
                    side_chat.SideChat.respond(chat, 'form', invalid)
                chat.runtime.write.assert_not_called()
                side_chat.SideChat.respond(chat, 'form', reply)
                chat.runtime.write.assert_called_once_with({'id': 'form', 'result': expected})
            with self.subTest(action=action, route='wsl'):
                session = SimpleNamespace(action_lock=threading.Lock(), condition=threading.Condition(),
                                          state={'requests': [pending]})
                runtime = SimpleNamespace(closed=False, write=Mock(side_effect=lambda _: session.state['requests'].clear()))
                entry = SimpleNamespace(write_lock=threading.Lock(), _require_open=Mock(), generation='current',
                                        session=Mock(return_value=session), _target=Mock(return_value=(runtime, None)),
                                        _mutation=Mock(side_effect=lambda *args: args[-1]()))
                with self.assertRaises(ValueError):
                    wsl.WslEntry.respond(entry, 'thread', 'form', invalid)
                entry._mutation.assert_not_called()
                runtime.write.assert_not_called()
                self.assertEqual(wsl.WslEntry.respond(entry, 'thread', 'form', reply), {'status': 'submitted'})
                runtime.write.assert_called_once_with({'id': 'form', 'result': expected})
