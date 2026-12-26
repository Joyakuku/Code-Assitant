import json
import threading
from collections import OrderedDict
import unittest
from types import SimpleNamespace
from unittest.mock import Mock

from bridge.clients.manager import DesktopSessions


class DesktopConversationProjectionTests(unittest.TestCase):
    def manager(self):
        value = {'session': {'id': 'chat', 'cwd': '/project', 'status': 'active', 'requests': [{'id': 'current'}]},
                 'messages': [{'id': 'input', 'role': 'user', 'text': 'Task input'},
                              {'id': 'operation', 'role': 'activity', 'kind': 'commandExecution', 'title': 'Run command', 'text': 'log ' * 400 + 'DETAIL_ONLY' + 'more' * 12000},
                              {'id': 'supplement', 'role': 'user', 'kind': 'steeringUserMessage', 'text': 'Ordinary supplement'},
                              {'id': 'output', 'role': 'assistant', 'text': 'Task output'}],
                 'requests': [{'id': 'current'}], 'history': {'revision': 'v1', 'hasMore': False}}
        manager = SimpleNamespace(read_lock=threading.Lock(), binding_epochs={'claude': 1}, history_scans=OrderedDict(),
                                  call=Mock(return_value=value), require_enabled=Mock())
        return manager, value

    def read(self, manager, mode='recent', **options):
        return DesktopSessions.history_sync(manager, 'claude', 'chat', mode, options)

    def test_sync_projection_retains_controls_and_defers_command_output(self):
        manager, _ = self.manager()
        page = self.read(manager)
        self.assertNotIn('DETAIL_ONLY', json.dumps(page))
        self.assertEqual(page['requests'], [{'id': 'current'}])
        self.assertEqual(page['session']['requests'], [{'id': 'current'}])
        key = page['turns'][0]['processes'][0]['key']
        steps = self.read(manager, 'process', key=key)
        self.assertNotIn('DETAIL_ONLY', json.dumps(steps))
        row, = steps['rows']
        body = self.read(manager, 'body', key=row['key'], version=row['version'])
        self.assertIn('DETAIL_ONLY', body['text'])
        self.assertGreater(body['bodyLength'], len(body['text']))
        self.assertEqual(manager.call.call_count, 3)

    def test_eviction_reprojects_only_the_current_native_source(self):
        manager, value = self.manager()
        page = self.read(manager)
        key = page['turns'][0]['processes'][0]['key']
        manager.history_views.clear()
        self.assertEqual(len(self.read(manager, 'process', key=key)['rows']), 1)
        manager.binding_epochs['claude'] += 1
        value['messages'][0]['text'] = 'new input'
        rows = self.read(manager)['rows']
        self.assertEqual(rows[0]['text'], 'new input')
        self.assertNotIn('Task input', json.dumps(rows))

    def test_disabled_read_cannot_use_retained_projection(self):
        manager, _ = self.manager()
        self.read(manager)
        manager.require_enabled.side_effect = ValueError('disabled')
        with self.assertRaisesRegex(ValueError, 'disabled'):
            self.read(manager)
        manager.call.assert_called_once()

    def test_display_row_keys_preserve_native_edit_and_branch_action_identities(self):
        manager, value = self.manager()
        value['messages'] = [{'id': 'display-user', 'role': 'user', 'text': 'Question', 'editMessageId': 'native-edit-token'},
                             {'id': 'display-answer', 'role': 'assistant', 'text': 'Answer', 'forkMessageId': 'native-fork-token'}]
        value['capabilities'] = {'editMessage': True, 'fork': True}
        page = self.read(manager)
        self.assertNotEqual(page['rows'][0]['id'], 'native-edit-token')
        self.assertEqual(page['rows'][0]['editMessageId'], 'native-edit-token')
        self.assertEqual(page['rows'][1]['forkMessageId'], 'native-fork-token')
        self.assertEqual(page['capabilities'], {'editMessage': True, 'fork': True})


if __name__ == '__main__':
    unittest.main()
