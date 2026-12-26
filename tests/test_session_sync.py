import json
import hashlib
import copy
import threading
import time
from collections import OrderedDict
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

import test_bridge
from private_workspace_http import WorkspaceEndpoint
from bridge.clients import desktop_history
from bridge.clients.manager import DesktopSessions
from bridge.features.sessions import sync
from bridge.features.sessions.timeline import Timeline
from relay.protocol import validate


def example_turns():
    return [{
        'id': f'turn-{i}', 'status': 'completed', 'messages': [
            {'id': f'question-{i}', 'role': 'user', 'kind': 'userMessage', 'text': f'question-{i}'},
            {'id': f'tool-{i}', 'role': 'activity', 'kind': 'commandExecution', 'text': f'PRIVATE_OUTPUT-{i}'},
            {'id': f'answer-{i}', 'role': 'assistant', 'kind': 'agentMessage', 'text': f'answer-{i}'},
        ],
    } for i in range(65)]


def projection(turns, sequence=1, **meta):
    timeline = Timeline()
    timeline.update({'sequence': sequence, 'turns': turns, **meta}, conversation=True)
    return timeline


class TimelineSyncTests(unittest.TestCase):
    def test_primary_windows_stop_at_the_quota_without_copying_the_loaded_prefix(self):
        timeline = projection(example_turns())
        class Rows(list):
            def __getitem__(self, key):
                if isinstance(key, slice) and key.start is None:
                    raise AssertionError('sliced the full history prefix')
                return super().__getitem__(key)

        source = timeline.conversation_rows = Rows(timeline.conversation_rows)
        with patch.object(sync, 'primary', wraps=sync.primary) as probe:
            self.assertFalse(sync.needs_older(timeline, 'recent', {'limit': 50}))
            self.assertEqual(probe.call_count, 30)  # 20 primary rows and 10 process groups
            probe.reset_mock()
            options = dict(before=source[-3]['key'], limit=4)
            self.assertFalse(sync.needs_older(timeline, 'older', options))
            self.assertEqual(probe.call_count, 6)
            probe.reset_mock()
            rows, _, _, complete = sync.select_page(timeline, 'range', start=source[0]['key'],
                                                    end=source[-1]['key'], limit=2)
            self.assertEqual(rows, source[0:3])
            self.assertFalse(complete)
            self.assertEqual(probe.call_count, 4)

    def test_coverage_requires_the_initial_user_inside_the_requested_prefix(self):
        turn = example_turns()[0]
        question, tool, answer = turn['messages']
        timeline = projection([{**turn, 'messages': [answer, tool, question]}])
        before = timeline.conversation_rows[-1]['key']
        self.assertTrue(sync.needs_older(timeline, 'older', dict(before=before, limit=1)))
        self.assertFalse(sync.needs_older(timeline, 'older', dict(limit=2)))
        self.assertTrue(sync.needs_older(timeline, 'older', dict(limit=3)))
        self.assertTrue(sync.needs_older(timeline, 'older', dict(before='unknown', limit=1)))
        timeline.meta['syncPartialHead'] = True
        self.assertTrue(sync.needs_older(timeline, 'older', dict(limit=2)))
        self.assertTrue(sync.needs_older(projection([]), 'recent', {}))

    def test_tiny_range_checks_only_known_keys_in_both_positions_indexes(self):
        timeline = projection(example_turns(), syncSourceComplete=True)
        class Positions(dict):
            def keys(self):
                raise AssertionError('copied the entire position index')
        timeline.positions = Positions(timeline.positions)
        timeline.conversation_positions = Positions(timeline.conversation_positions)
        start = timeline.conversation_rows[-3]['key']
        end = timeline.conversation_rows[-1]['key']
        group = timeline.conversation_rows[-2]['key']
        child = timeline.process_groups[group][0]['key']
        known = dict.fromkeys((start, group, child, 'missing'), 'old')
        page = sync.read(timeline, 'range', start=start, end=end, known=known)
        self.assertEqual(page['deleted'], ['missing'])
        missing = sync.read(timeline, 'range', start='missing', end='gone', known=known)
        self.assertEqual(missing['deleted'], ['gone', 'missing'])
        truncated = sync.read(timeline, 'range', start=start, end=end, known=known, limit=1)
        self.assertEqual(truncated['deleted'], [])

    def test_separate_prose_reports_counts_without_tool_bodies_or_paths(self):
        steps = [dict(id=str(i), role='activity', kind=kind, text='hidden-body', status='completed')
                 for i, kind in enumerate(('commandExecution', 'reasoning', 'fileChange', 'fileChange',
                                            'webSearch', 'commandExecution', 'imageView'))]
        for step in steps[2:4]:
            step['activityFiles'] = [dict(path='hidden-name', added=1, removed=0)]
        steps[5]['status'] = 'running'
        timeline = projection([dict(id='t', status='inProgress', messages=steps)])
        view = sync.read(timeline, 'recent', prose=True)
        self.assertNotIn('hidden-', json.dumps(view))
        for name in ('rows', 'index'):
            self.assertEqual(view[name][0]['processStats'],
                             dict(commands=1, running=1, searches=1, files=1, images=1))
        self.assertNotIn('processStats', sync.read(timeline, 'recent')['rows'][0])

    def test_process_summary_includes_unseen_failures_without_revealing_commands(self):
        messages = [dict(id=str(i), kind='commandExecution', status='completed', role='activity',
                         text='SYNTHETIC_LOG') for i in range(24)]
        messages[-1]['status'] = 'failed'
        turns = [dict(id='t', status='completed', messages=messages)]
        page = sync.read(projection(turns), 'recent')
        self.assertEqual(page['rows'][0]['processCount'], 24)
        self.assertEqual(page['index'][0]['processAlert'], 'failed')
        self.assertNotIn('SYNTHETIC_LOG', json.dumps(page))
        for status, expected in [('pendingApproval', 'approval'), ('completed', None)]:
            messages[-1]['status'] = status
            old = page['index'][0]
            page = sync.read(projection(turns), 'recent', known={old['key']: old['version']})
            self.assertEqual(page['rows'][0].get('processAlert'), expected)
            self.assertNotEqual(page['index'][0]['version'], old['version'])

    def test_collapsed_reasoning_count_covers_the_whole_group_without_text(self):
        steps = [dict(id=str(i), role='activity', kind='commandExecution', text='HIDDEN_STEP')
                 for i in range(44)]
        steps += [dict(id='r', role='reasoning', kind='reasoning', text='HIDDEN_REASON'),
                  dict(id='c', role='assistant', kind='agentMessage', phase='commentary', text='HIDDEN_NOTE')]
        page = sync.read(projection([dict(id='t', status='completed', messages=steps)]), 'recent')
        for part in ('index', 'rows'):
            self.assertEqual(page[part][0]['processCount'], 46)
            self.assertEqual(page[part][0]['reasoningCount'], 1)
        self.assertNotIn('HIDDEN_', json.dumps(page))

    def test_prefetch_selects_two_turns_instead_of_two_messages(self):
        turns = example_turns()
        turns[-1]['messages'].extend([
            {'id': 'followup', 'role': 'user', 'kind': 'userMessage', 'text': 'followup'},
            {'id': 'final', 'role': 'assistant', 'kind': 'agentMessage', 'text': 'final'},
        ])
        mode, options = sync.parse_query({'mode': ['recent'], 'turnLimit': ['2']})
        page = sync.page(projection(turns), mode, **options)
        self.assertEqual({row['turnId'] for row in page['rows']}, {'turn-63', 'turn-64'})
        self.assertEqual([row['text'] for row in page['rows'] if row.get('originalQuestion')], ['question-63', 'question-64'])
        self.assertTrue(page['hasMore'])
        self.assertEqual(page['before'], page['rows'][0]['key'])
        self.assertEqual(len({row['turnId'] for row in sync.page(projection(turns), 'recent')['rows']}), 9)
        for query in ({'turnLimit': ['0']}, {'turnLimit': ['26']}, {'mode': ['older'], 'turnLimit': ['2']}):
            with self.assertRaises(ValueError):
                sync.parse_query(query)

    @staticmethod
    def rollout_input_fixture():
        return [
            {'type': 'event_msg', 'payload': {'type': 'task_started', 'turn_id': 't'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'id': 'msg-model-input', 'role': 'user',
                'content': [{'type': 'input_text', 'text': 'original'}]}},
            {'type': 'event_msg', 'payload': {'type': 'item_completed', 'thread_id': 'chat', 'turn_id': 't',
                'item': {'type': 'UserMessage', 'id': 'native-input', 'client_id': 'accepted-request',
                         'content': [{'type': 'text', 'text': 'original', 'text_elements': []}]}}},
            {'type': 'response_item', 'payload': {'type': 'function_call', 'call_id': 'rollout-tool',
                'name': 'exec_command', 'arguments': 'older private command'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'id': 'msg-old-answer', 'role': 'assistant',
                'content': [{'type': 'output_text', 'text': 'obsolete saved answer'}]}},
            {'type': 'event_msg', 'payload': {'type': 'task_complete', 'turn_id': 't'}},
        ]

    @staticmethod
    def rollout_input_session(records):
        from bridge.app.service import LiveSession
        from bridge.features.sessions.store import SessionStore

        session = LiveSession('chat')
        with session.condition:
            session.set_history(SessionStore._decode_history('chat', {'cwd': '/fixture'}, records, True))
            session.state = {'id': 'chat', 'turns': [{'turnId': 't', 'status': 'completed', '_itemsComplete': False,
                'items': [{'type': 'commandExecution', 'id': 'native-tool', 'command': 'current command'},
                          {'type': 'agentMessage', 'id': 'native-answer', 'text': 'current answer'}]}]}
            session.connected = True
            session.changed()
        return session

    def test_rollout_native_input_survives_different_process_identity_without_duplicate_on_full_page(self):
        session = self.rollout_input_session(self.rollout_input_fixture())
        native_before = copy.deepcopy(session.state)
        view = session.timeline_view(True, sync_history=True)
        data = sync.page(projection(view['turns']), 'recent')
        self.assertEqual([r['text'] for r in data['rows'] if sync.primary(r)], ['original', 'current answer'])
        original = next(r for r in data['rows'] if r['role'] == 'user')
        self.assertTrue(original['originalQuestion'])
        self.assertTrue(original['editable'])
        self.assertFalse(view['turns'][0]['itemsComplete'])
        self.assertEqual(session.state, native_before)
        self.assertEqual([m['id'] for m in view['turns'][0]['messages']], ['native-input', 'native-tool', 'native-answer'])
        session.state['turns'][0]['items'].insert(0, {'type': 'userMessage', 'id': 'native-input',
            'content': [{'type': 'text', 'text': 'original'}]})
        session.state['turns'][0].pop('_itemsComplete')
        with session.condition:
            session.changed()
        full = sync.page(projection(session.timeline_view(True, sync_history=True)['turns']), 'recent')
        self.assertEqual([(r['key'], r['text']) for r in full['rows'] if r['role'] == 'user'],
                         [(original['key'], 'original')])

    def test_rollout_input_requires_same_turn_unambiguous_native_content_evidence(self):
        for reason in ('missing', 'other-thread', 'other-turn', 'different-text', 'different-attachment',
                       'no-id', 'ambiguous', 'approval-answer'):
            with self.subTest(reason=reason):
                records = self.rollout_input_fixture()
                event = records[2]['payload']
                if reason == 'missing':
                    records.pop(2)
                elif reason == 'other-thread':
                    event['thread_id'] = 'another-chat'
                elif reason == 'other-turn':
                    event['turn_id'] = 'another-turn'
                elif reason == 'different-text':
                    event['item']['content'][0]['text'] = 'edited input'
                elif reason == 'different-attachment':
                    event['item']['content'].append({'type': 'localImage', 'path': '/different.png'})
                elif reason == 'no-id':
                    event['item'].pop('id')
                elif reason == 'ambiguous':
                    duplicate = copy.deepcopy(records[2])
                    duplicate['payload']['item']['id'] = 'another-native-input'
                    records.insert(3, duplicate)
                else:
                    text = '<send_user_message_question_reply>' + json.dumps([
                        {'questionItemId': 'card', 'question': 'Confirm?', 'answer': 'Done'}
                    ]) + '</send_user_message_question_reply>'
                    records[1]['payload']['content'][0]['text'] = event['item']['content'][0]['text'] = text
                session = self.rollout_input_session(records)
                view = session.timeline_view(True, sync_history=True)
                self.assertFalse(any(m['role'] == 'user' for m in view['turns'][0]['messages']))
                self.assertFalse(view['turns'][0]['itemsComplete'])

    def test_rollout_input_never_replaces_visible_native_input_or_authoritative_empty_turn(self):
        for partial in (False, True):
            for input_text in ('original', 'edited and resent'):
                with self.subTest(partial=partial, input_text=input_text):
                    session = self.rollout_input_session(self.rollout_input_fixture())
                    turn = session.state['turns'][0]
                    turn['_itemsComplete'] = not partial
                    turn['items'].insert(0, {'type': 'userMessage', 'id': 'current-input',
                        'content': [{'type': 'text', 'text': input_text}]})
                    with session.condition:
                        session.changed()
                    view = session.timeline_view(True, sync_history=True)
                    self.assertEqual([(m['id'], m['text']) for m in view['turns'][0]['messages'] if m['role'] == 'user'],
                                     [('current-input', input_text)])
        session = self.rollout_input_session(self.rollout_input_fixture())
        session.state['turns'][0]['_itemsComplete'] = True
        with session.condition:
            session.changed()
        self.assertFalse(any(m['role'] == 'user' for m in session.timeline_view(True, sync_history=True)['turns'][0]['messages']))
        session = self.rollout_input_session(self.rollout_input_fixture())
        session.state['turns'][0]['turnId'] = 'edited-turn'
        with session.condition:
            session.changed()
        self.assertFalse(any(m['role'] == 'user' for m in session.timeline_view(True, sync_history=True)['turns'][0]['messages']))

    def test_rollout_original_precedes_partial_steering_without_changing_native_message_identity(self):
        session = self.rollout_input_session(self.rollout_input_fixture())
        steering = {'type': 'steeringUserMessage', 'id': 'supplement', 'status': 'accepted',
                    'input': [{'type': 'text', 'text': 'one more constraint'}]}
        session.state['turns'][0]['items'].insert(0, steering)
        with session.condition:
            session.changed()
        view = session.timeline_view(True, sync_history=True)
        users = [m for m in view['turns'][0]['messages'] if m['role'] == 'user']
        self.assertEqual([(m['id'], m['_firstUser']) for m in users], [('native-input', True), ('supplement', False)])
        self.assertFalse(view['turns'][0]['itemsComplete'])
        self.assertEqual(session.state['turns'][0]['items'][0], steering)

    def test_command_body_requires_the_original_row_even_after_index_refresh(self):
        turn = example_turns()[0]
        question, tool, answer = turn['messages']
        tool['text'] = 'sample ' + 'a' * 240
        timeline = projection([turn])
        group = next(iter(timeline.process_groups))
        preview = sync.process(timeline, key=group)['rows'][0]
        self.assertTrue(preview['truncated'])
        self.assertTrue(tool['text'].startswith(preview['text']))

        def replace(sequence, *rows):
            timeline.update({'sequence': sequence, 'turns': [dict(turn, messages=list(rows))]},
                            conversation=True)

        def body():
            return sync.body(timeline, key=preview['key'], version=preview['version'])

        # Appending prose can change process groups without invalidating this command.
        reply = dict(answer, id='more', text='another paragraph')
        replace(2, question, tool, answer, reply)
        self.assertEqual(body()['text'], tool['text'])
        replace(3, question, answer, reply)
        with self.assertRaises(sync.SyncCursorChanged):
            body()
        self.assertTrue(sync.read(timeline, 'recent', limit=1, indexOnly=True)['index'])
        with self.assertRaises(sync.SyncCursorChanged):
            body()
        replace(4, question, tool, answer, reply)
        self.assertEqual(body()['version'], preview['version'])
        replace(5, question, dict(tool, text=tool['text'] + 'changed'), answer, reply)
        self.assertNotEqual(body()['version'], preview['version'])

    def test_changed_process_cursors_are_recoverable_without_replaying_a_write(self):
        timeline = projection(example_turns()[:1])
        key = next(iter(timeline.process_groups))
        for options in ({'key': 'process-missing'}, {'key': key, 'after': 'removed'},
                        {'key': key, 'before': 'removed'}):
            with self.assertRaises(sync.SyncCursorChanged) as error:
                sync.process(timeline, **options)
            self.assertEqual(error.exception.code, 'sync_cursor_changed')
        self.assertTrue(sync.process(timeline, key=key)['rows'])

    def test_exact_range_does_not_delete_cached_children_hidden_by_process_groups(self):
        timeline = projection(example_turns()[:2], syncSourceComplete=True)
        recent = sync.read(timeline, 'recent')
        group = next(iter(timeline.process_groups))
        process = sync.process(timeline, key=group)
        child = process['index'][0]
        ranged = sync.read(timeline, 'range', start=recent['range']['start'], end=recent['range']['end'],
                           known={child['key']: child['version']})
        self.assertTrue(ranged['range']['complete'])
        self.assertNotIn(child['key'], {row['key'] for row in ranged['index']})
        self.assertEqual(ranged['deleted'], [])

    def test_failed_turn_exposes_its_recorded_reason_on_cached_reopen(self):
        turn = {'id': 'failed', 'status': 'failed', 'error': {'message': 'Tool permission denied'},
                'messages': [{'id': 'tool', 'role': 'activity', 'kind': 'commandExecution', 'text': 'private output'}]}
        timeline = projection([turn])
        first = sync.read(timeline, 'recent')
        warm = sync.read(timeline, 'recent', ifVersion=first['version'])
        self.assertFalse(warm['rows'])
        self.assertEqual((warm['turns'][0]['status'], warm['turns'][0]['error']), ('failed', 'Tool permission denied'))

    def test_reply_metadata_refreshes_page_and_watch_without_resending_body(self):
        messages = [
            {'id': 'first', 'turnId': 'one', 'role': 'assistant', 'text': 'first body'},
            {'id': 'note', 'turnId': 'one', 'role': 'assistant', 'phase': 'commentary', 'text': 'note body'},
            {'id': 'next', 'turnId': 'two', 'role': 'assistant', 'text': 'another body'},
        ]
        session = {'status': 'idle', 'model': 'current-setting', 'effort': 'high'}
        old = projection(desktop_history.turns(messages, session))
        old_page = sync.page(old, 'recent')
        old_group, = old.process_groups
        old_process = sync.process(old, key=old_group)
        messages[0].update(model='recorded-first', effort='max')
        messages[1].update(model='recorded-note', effort='low', timestamp=1700000000000)
        messages[2].update(model='recorded-next', effort='off')
        current = projection(desktop_history.turns(messages, session))
        known = {row['key']: row['version'] for row in old_page['index']}
        page = sync.page(current, 'recent', known=known, ifVersion=old_page['version'])
        self.assertTrue(all(row.get('kind') == 'processPage' for row in page['rows']))
        self.assertFalse(page['notModified'])
        self.assertEqual([(row['model'], row['effort']) for row in page['index'] if row['role'] == 'assistant'],
                         [('recorded-first', 'max'), ('recorded-next', None)])
        known_process = {row['key']: row['version'] for row in old_process['index']}
        process = sync.process(current, key=old_group, known=known_process)
        self.assertEqual(process['rows'], [])
        self.assertEqual([(row['model'], row['effort']) for row in process['index']], [('recorded-note', 'low')])
        self.assertEqual(process['index'][0]['timestamp'], 1700000000000)
        self.assertNotEqual(current.conversation_rows[1]['version'], old.conversation_rows[1]['version'])
        self.assertNotEqual(sync.watch(current)['version'], sync.watch(old)['version'])
        self.assertEqual(sync.body(current, key=page['index'][0]['key'], ifVersion=page['index'][0]['version'])['notModified'], True)
        messages[1]['timestamp'] += 1000
        clock_update = projection(desktop_history.turns(messages, session))
        self.assertNotEqual(sync.watch(clock_update)['version'], sync.watch(current)['version'])
        self.assertNotEqual(clock_update.conversation_rows[1]['version'], current.conversation_rows[1]['version'])
        updated_process = sync.process(clock_update, key=old_group, known={row['key']: row['version'] for row in process['index']})
        self.assertEqual(updated_process['rows'], [])
        self.assertEqual(updated_process['index'][0]['timestamp'], 1700000001000)

    def test_completed_recent_includes_contiguous_turn_within_reader_budget(self):
        turn = {'id': 'final', 'status': 'completed', 'messages': [
            {'id': 'q', 'kind': 'userMessage', 'role': 'user', 'text': 'start'},
            *({'id': str(i), 'kind': 'agentMessage', 'phase': 'commentary', 'role': 'assistant',
               'text': str(i)} for i in range(25)),
            {'id': 'a', 'kind': 'agentMessage', 'role': 'assistant', 'phase': 'final_answer', 'text': 'done'},
        ]}
        timeline = projection([example_turns()[0], turn])
        page = sync.read(timeline, 'recent', limit=40, prose=True)
        self.assertEqual([r['text'] for r in page['rows']], [m['text'] for m in turn['messages']])
        self.assertEqual(page['before'], page['rows'][0]['key'])
        self.assertTrue(page['rows'][0]['originalQuestion'])
        earlier = sync.read(timeline, 'older', before=page['before'], prose=True)
        self.assertEqual({r['turnId'] for r in earlier['rows']}, {'turn-0'})
        for changes, limit in [({}, 22), ({'status': 'inProgress'}, 40), ({'completionKnown': False}, 40)]:
            partial = sync.read(projection([{**turn, **changes}]), 'recent', limit=limit, prose=True)
            self.assertNotEqual(partial['before'], partial['rows'][0]['key'])

    def test_watch_changes_when_desktop_controls_finish_verifying(self):
        ready = dict(connected=True, connecting=False, activating=False, loadingHistory=False)
        current = sync.watch(projection([], **ready))['version']
        for key in ('activating', 'loadingHistory'):
            self.assertNotEqual(current, sync.watch(projection([], **{**ready, key: True}))['version'])

    def test_recent_counts_primary_and_adds_initial_input_through_long_process(self):
        turn = {'id': 'long', 'status': 'inProgress', 'messages': [
            {'id': 'initial', 'kind': 'userMessage', 'role': 'user', 'text': 'initial'},
            *({'id': f'tool-{i}', 'kind': 'commandExecution', 'role': 'activity', 'text': 'private'} for i in range(1005)),
            *({'id': f'supplement-{i}', 'kind': 'steeringUserMessage', 'role': 'user', 'text': f'supplement-{i}'} for i in range(23)),
            {'id': 'final', 'kind': 'agentMessage', 'role': 'assistant', 'text': 'final'},
        ]}
        timeline = projection([turn])
        response = sync.read(timeline, 'recent')
        texts = [row['text'] for row in response['rows'] if sync.primary(row)]
        self.assertEqual(texts, ['initial', *(f'supplement-{i}' for i in range(4, 23)), 'final'])
        self.assertEqual(len(response['turns'][0]['processes']), 1)
        group = response['turns'][0]['processes'][0]['key']
        self.assertNotIn('private', json.dumps(response))
        latest = sync.read(timeline, 'process', key=group)
        self.assertTrue(latest['hasEarlier'])
        self.assertFalse(latest['hasMore'])
        index_only = sync.read(timeline, 'process', key=group, indexOnly=True)
        self.assertEqual(index_only['index'], latest['index'])
        self.assertEqual(index_only['previous'], latest['previous'])
        self.assertEqual(index_only['rows'], [])
        self.assertEqual(latest['rows'][0]['key'], timeline.process_groups[group][-20]['key'])
        previous = sync.read(timeline, 'process', key=group, before=latest['previous'])
        self.assertTrue(previous['hasMore'])
        self.assertTrue(set(row['key'] for row in latest['rows']).isdisjoint(row['key'] for row in previous['rows']))
        turn['status'] = 'completed'
        restarted = projection([turn], sequence=57)
        first = sync.read(restarted, 'process', key=group)
        self.assertFalse(first['hasEarlier'])
        self.assertTrue(first['hasMore'])
        self.assertEqual(first['rows'][0]['key'], timeline.process_groups[group][0]['key'])
        forward = sync.read(restarted, 'process', key=group, after=first['next'])
        self.assertEqual(forward['rows'][0]['key'], timeline.process_groups[group][20]['key'])

    def test_exact_range_deletion_and_omission_never_overread(self):
        turns = example_turns()[:4]
        timeline = projection(turns, syncSourceComplete=True)
        recent = sync.read(timeline, 'recent')
        options = {'start': recent['range']['start'], 'end': recent['range']['end'],
                   'known': {item['key']: item['version'] for item in recent['index']}}
        edited = example_turns()[:4]
        edited[1]['messages'][0]['text'] = 'changed input'
        removed_key = next(row['key'] for row in recent['rows'] if row['text'] == 'answer-2')
        edited[2]['messages'].pop()
        refreshed = projection(edited, syncSourceComplete=True)
        ranged = sync.read(refreshed, 'range', **options)
        self.assertTrue(ranged['range']['complete'])
        self.assertEqual(ranged['deleted'], [removed_key])
        self.assertEqual([row['text'] for row in ranged['rows']], ['changed input'])
        self.assertEqual(sync.read(refreshed, 'recent', known=options['known'])['deleted'], [])
        omitted = sync.read(refreshed, 'recent', omitTurn={'turn-1'})
        self.assertTrue(all(row['turnId'] != 'turn-1' for row in omitted['rows']))
        self.assertTrue(all(row['id'] != 'turn-1' for row in omitted['turns']))
        directory = sync.read(refreshed, 'recent', indexOnly=True)
        self.assertEqual(directory['rows'], [])
        self.assertTrue(directory['indexOnly'])
        self.assertIn('turn-1', {row['turnId'] for row in directory['index']})
        missing = projection(edited[1:], syncSourceComplete=False)
        self.assertTrue(sync.read(missing, 'range', **options)['reset'])
        self.assertEqual(sync.read(missing, 'range', **options)['deleted'], [])
        complete = projection(edited[1:], syncSourceComplete=True)
        self.assertIn(options['start'], sync.read(complete, 'range', **options)['deleted'])
        self.assertEqual(sync.read(refreshed, 'watch', ifVersion=omitted['sourceVersion'])['notModified'], True)

    def test_authorized_page_can_reuse_identical_legacy_text_without_reusing_metadata(self):
        timeline = projection(example_turns()[:1])
        fingerprint = hashlib.sha256(b'question-0').hexdigest()[:24]
        _, options = sync.parse_query({'heldText': [fingerprint]})
        page = sync.read(timeline, 'recent', **options)
        row = next(item for item in page['rows'] if item['role'] == 'user')
        self.assertEqual(row['textRef'], fingerprint)
        self.assertNotIn('text', row)
        self.assertEqual(next(item for item in page['rows'] if item['role'] == 'assistant')['text'], 'answer-0')
        with self.assertRaises(ValueError):
            sync.parse_query({'mode': ['range'], 'heldText': [fingerprint]})

    def test_process_read_includes_plain_text_and_a_bounded_log_preview(self):
        timeline = projection([{'id': 'turn', 'status': 'completed', 'messages': [
            {'id': 'plain', 'kind': 'step', 'role': 'activity', 'text': 'short step result'},
            {'id': 'log', 'kind': 'commandExecution', 'role': 'activity', 'text': 'output ' * 1000},
        ]}])
        group = sync.read(timeline, 'recent')['turns'][0]['processes'][0]['key']
        page = sync.read(timeline, 'process', key=group)
        self.assertEqual([(row['order'], row['truncated']) for row in page['rows']], [(0, False), (1, True)])
        self.assertEqual(page['rows'][0]['text'], 'short step result')
        self.assertLessEqual(len(page['rows'][1]['text'].encode()), 180)
        self.assertEqual(sync.read(timeline, 'body', key=page['rows'][1]['key'])['text'], 'output ' * 1000)

    def test_lazy_body_version_survives_restart_and_revalidates_chunks(self):
        messages = [{'id': 'tool', 'kind': 'commandExecution', 'role': 'activity', 'text': '',
                     '_detailSource': [{'type': 'commandExecution', 'id': 'tool', 'command': 'echo',
                                        'aggregatedOutput': 'q' * 50500}]}]
        turns = [{'id': 'run', 'status': 'completed', 'messages': messages}]
        left, right = projection(turns, 1), projection(turns, 87)
        key = left.rows[0]['key']
        first = sync.read(left, 'body', key=key)
        self.assertEqual(first['offset'], 0)
        self.assertEqual(first['next'], 16000)
        self.assertEqual(sync.read(right, 'body', key=key, ifVersion=first['version']),
                         {'key': key, 'version': first['version'], 'notModified': True, 'files': [],
                          'reusedBytes': len(first['text'].encode('utf-8'))})
        second = sync.read(right, 'body', key=key, offset=first['next'], version=first['version'])
        self.assertEqual(second['offset'], 16000)
        messages[0]['_detailSource'][0]['aggregatedOutput'] += 'new'
        edited = sync.read(projection(turns), 'body', key=key, offset=16000, version=first['version'])
        self.assertEqual(edited['offset'], 0)
        self.assertNotEqual(edited['version'], first['version'])


class DesktopProviderSyncTests(unittest.TestCase):
    def manager(self, provider, messages):
        def detail(family, action, sid, options):
            self.assertEqual((family, action, sid), (provider, 'detail', 'chat'))
            limit = options['historyLimit']
            self.assertLessEqual(limit, 100)
            end = int(options.get('historyBefore', len(messages)))
            start = max(0, end - limit)
            return {'connected': True, 'session': {'id': 'chat', 'status': 'idle'}, 'messages': copy.deepcopy(messages[start:end]),
                    'history': {'before': str(start) if start else None, 'hasMore': start > 0}}
        return SimpleNamespace(read_lock=threading.Lock(), binding_epochs={provider: 1}, history_scans=OrderedDict(),
                               call=Mock(side_effect=detail), require_enabled=Mock())

    def resume(self, manager, provider, mode, **options):
        result = DesktopSessions.history_sync(manager, provider, 'chat', mode, options)
        while result.get('scan'):
            before = manager.call.call_count
            result = DesktopSessions.history_sync(manager, provider, 'chat', mode, {**options, 'scan': result['scan']})
            self.assertLessEqual(manager.call.call_count - before, 6)
        return result

    def test_recent_and_older_conditional_transfer_across_provider_instances(self):
        turns = example_turns()
        messages = [dict(row, turnId=turn['id'], turnStatus=turn['status'])
                    for turn in turns for row in turn['messages']]
        for provider in ('claude', 'deepseek', 'zcode', 'antigravity'):
            with self.subTest(provider=provider):
                manager = self.manager(provider, messages)
                read = lambda mode, **options: DesktopSessions.history_sync(manager, provider, 'chat', mode, options)
                recent = read('recent')
                self.assertEqual(sum(sync.primary(row) for row in recent['rows']), 20)
                self.assertTrue(recent['connected'])
                self.assertNotIn('PRIVATE_OUTPUT', json.dumps(recent))
                older = read('older', before=recent['before'], limit=100)
                self.assertEqual(sum(sync.primary(row) for row in older['rows']), 100)
                self.assertLess(max(row['order'] for row in older['rows']), min(row['order'] for row in recent['rows']))
                self.assertIsNotNone(older['before'])
                self.assertTrue(set(row['key'] for row in older['rows']).isdisjoint(row['key'] for row in recent['rows']))
                manager = self.manager(provider, messages)
                repeated = read('older', before=recent['before'], limit=100, ifVersion=older['version'])
                self.assertTrue(repeated['notModified'])
                self.assertEqual(repeated['rows'], [])
                known = {item['key']: item['version'] for item in recent['index']}
                self.assertEqual(read('recent', known=known)['rows'], [])
                self.assertTrue(read('watch', ifVersion=recent['sourceVersion'])['notModified'])
                key = recent['turns'][-1]['processes'][0]['key']
                process = read('process', key=key)
                self.assertEqual(len(process['rows']), 1)
                self.assertTrue(read('body', key=process['rows'][0]['detailCursor'])['text'].startswith('PRIVATE_OUTPUT-'))
                manager.require_enabled.assert_called()

    def test_initial_input_is_recovered_from_paged_native_long_turn(self):
        records = [{'id': 'initial', 'role': 'user', 'text': 'first'},
                   *({'id': f'activity-{i}', 'role': 'activity', 'text': 'operation'} for i in range(1050)),
                   *({'id': f'supplement-{i}', 'role': 'user', 'text': str(i)} for i in range(21)),
                   {'id': 'answer', 'role': 'assistant', 'text': 'last'}]
        messages = [dict(row, turnId='long', turnStatus='completed') for row in records]
        manager = self.manager('deepseek', messages)
        initial = DesktopSessions.history_sync(manager, 'deepseek', 'chat', 'recent', {})
        self.assertTrue(initial['pending'])
        self.assertNotIn('deleted', initial)
        restarted = self.manager('deepseek', messages)
        self.assertEqual(DesktopSessions.history_sync(restarted, 'deepseek', 'chat', 'recent', {'scan': initial['scan']}),
                         {'pending': True, 'scanReset': True})
        result = self.resume(restarted, 'deepseek', 'recent')
        recovered = self.resume(manager, 'deepseek', 'recent', scan=initial['scan'])
        self.assertEqual(recovered['index'], result['index'])
        self.assertEqual(recovered['sourceVersion'], result['sourceVersion'])
        self.assertEqual([row['text'] for row in result['rows'] if sync.primary(row)],
                         ['first', *(str(i) for i in range(2, 21)), 'last'])
        self.assertGreater(manager.call.call_count, 1)
        manager.call.reset_mock()
        watch = DesktopSessions.history_sync(manager, 'deepseek', 'chat', 'watch', {'ifVersion': result['sourceVersion']})
        self.assertTrue(watch['notModified'])
        manager.call.assert_called_once()
        self.assertNotIn('operation', json.dumps(result))

    def test_body_locator_beyond_previous_source_ceiling_is_bounded_and_survives_restart(self):
        messages = [{'id': str(i), 'turnId': f'native-{i}', 'turnStatus': 'completed',
                     'role': 'user' if i % 2 == 0 else 'assistant', 'text': f'entry-{i}'} for i in range(3350)]
        source = projection(desktop_history.turns(messages, {'status': 'idle'}))
        key, version = source.rows[0]['key'], source.rows[0]['version']
        manager = self.manager('claude', messages)
        result = self.resume(manager, 'claude', 'body', key=key)
        self.assertGreater(manager.call.call_count, 32)
        self.assertEqual((result['key'], result['version'], result['text']), (key, version, 'entry-0'))
        restarted = self.manager('claude', messages)
        repeated = self.resume(restarted, 'claude', 'body', key=key, ifVersion=version)
        self.assertTrue(repeated['notModified'])
        self.assertNotIn('text', repeated)

    def test_scan_token_scope_and_source_drift_never_produce_deletion(self):
        messages = [{'id': str(i), 'turnId': f'turn-{i}', 'role': 'user', 'text': str(i)} for i in range(650)]
        manager = self.manager('claude', messages)
        options = {'key': projection(desktop_history.turns(messages, {})).rows[0]['key']}
        initial = DesktopSessions.history_sync(manager, 'claude', 'chat', 'body', options)
        self.assertTrue(initial['pending'])
        wrong = DesktopSessions.history_sync(manager, 'claude', 'other', 'body', {**options, 'scan': initial['scan']})
        self.assertEqual(wrong, {'pending': True, 'scanReset': True})
        messages[-1]['text'] = 'native change during scan'
        changed = DesktopSessions.history_sync(manager, 'claude', 'chat', 'body', {**options, 'scan': initial['scan']})
        self.assertEqual(changed, {'pending': True, 'scanReset': True})
        self.assertFalse(manager.history_scans)

    def test_no_older_claim_when_native_window_cannot_supply_one(self):
        turns = example_turns()[:3]
        messages = [dict(row, turnId=turn['id'], turnStatus=turn['status'])
                    for turn in turns for row in turn['messages']]
        manager = self.manager('zcode', messages)
        manager.call.side_effect = None
        manager.call.return_value = {'messages': messages, 'history': {'hasMore': False, 'complete': False}}
        response = DesktopSessions.history_sync(manager, 'zcode', 'chat', 'recent', {})
        self.assertFalse(response['hasMore'])
        self.assertIsNone(response['before'])
        self.assertEqual(response['deleted'], [])


def raw_example():
    return [{'turnId': turn['id'], 'status': 'completed', 'items': [
        {'id': user['id'], 'type': 'userMessage', 'content': [{'type': 'text', 'text': user['text']}]},
        {'id': tool['id'], 'type': 'commandExecution', 'command': 'echo', 'aggregatedOutput': tool['text']},
        {'id': assistant['id'], 'type': 'agentMessage', 'text': assistant['text']},
    ]} for turn in example_turns() for user, tool, assistant in [turn['messages']]]


class WslProviderSyncTests(unittest.TestCase):
    def test_wsl_passive_follow_and_remote_revision_do_not_activate_a_writer(self):
        from bridge.features.endpoints.wsl import Session, WslEntry
        session = Session(test_bridge.THREAD)
        read_store = Mock()
        read_store.history_revision.return_value = [7, 8, 9]
        read_store.history.return_value = {'id': test_bridge.THREAD, 'turns': raw_example()}
        endpoint = SimpleNamespace(store=read_store, session=Mock(return_value=session),
                                   view=lambda sid, **opts: session.view(process_bodies=opts['process_bodies']),
                                   _refresh=Mock())
        endpoint._sync_saved_history = lambda current, **opts: WslEntry._sync_saved_history(endpoint, current, **opts)
        read = lambda mode, **opts: WslEntry.timeline_read(endpoint, test_bridge.THREAD, 'sync', sync_mode=mode, **opts)
        recent = read('recent')
        older = read('older', before=recent['before'], limit=100)
        self.assertEqual(sum(sync.primary(row) for row in recent['rows']), 20)
        self.assertEqual(sum(sync.primary(row) for row in older['rows']), 100)
        self.assertTrue(read('older', before=recent['before'], limit=100, ifVersion=older['version'])['notModified'])
        self.assertTrue(read('watch', ifVersion=recent['sourceVersion'])['notModified'])
        self.assertEqual(read_store.history.call_count, 1)
        endpoint._refresh.assert_not_called()
        endpoint.session.assert_called_with(test_bridge.THREAD, attach=False)

    def test_cached_wsl_detail_after_gateway_restart_reaches_older_than_eight_windows(self):
        from bridge.features.endpoints.wsl import Session, WslEntry
        session = Session(test_bridge.THREAD)
        turns = [{'turnId': f't-{i}', 'status': 'completed', 'items': [
            {'id': f'a-{i}', 'type': 'agentMessage', 'text': f'answer {i}'}]} for i in range(901)]
        store = Mock()
        store.history_revision.return_value = [1, 2, 3]
        store.history.side_effect = lambda sid, turn_limit: {
            'id': sid, 'turns': turns[-turn_limit:],
            'turnsPagination': {'hasLoadedOldest': turn_limit >= len(turns)}}
        endpoint = SimpleNamespace(store=store, session=Mock(return_value=session),
                                   view=lambda sid, **opts: session.view(process_bodies=opts['process_bodies']),
                                   _refresh=Mock())
        endpoint._sync_saved_history = lambda current, **opts: WslEntry._sync_saved_history(endpoint, current, **opts)
        key = projection([{'id': 't-0', 'messages': [
            {'id': 'a-0', 'role': 'assistant', 'kind': 'agentMessage', 'text': 'answer 0'}]}]).rows[0]['key']
        result = WslEntry.timeline_read(endpoint, test_bridge.THREAD, 'sync', sync_mode='body', key=key)
        self.assertEqual(result['text'], 'answer 0')
        self.assertLess(store.history.call_count, 9)
        endpoint._refresh.assert_not_called()


class CodexProviderSyncTests(unittest.TestCase):
    setUp = test_bridge.IntegrationTests.setUp
    tearDown = test_bridge.IntegrationTests.tearDown

    def test_connected_recent_reads_latest_recorded_usage_without_loading_history(self):
        from bridge.app.service import LiveSession

        thread = test_bridge.THREAD
        session = LiveSession(thread)
        session.state = {'id': thread, 'turns': []}
        session.connected = True
        rollout = self.root / 'sessions/fixture.jsonl'

        def record(amount):
            with rollout.open('a') as stream:
                stream.write(json.dumps({'type': 'event_msg', 'payload': {'type': 'token_count', 'info': {
                    'last_token_usage': {'total_tokens': amount}, 'model_context_window': 100}}}) + '\n')

        def read(mode, **options):
            return self.bridge.timeline_read(thread, 'sync', sync_mode=mode, **options)

        with patch.object(self.bridge, 'session', return_value=session), patch.object(self.bridge, '_refresh_async'), \
                patch.object(self.bridge.store, 'history', side_effect=AssertionError('complete live history')):
            record(20)
            recent = read('recent')
            self.assertEqual(recent['meta']['contextUsage'], {'usedTokens': 20, 'contextWindow': 100, 'cached': True})
            self.assertTrue(read('watch', ifVersion=recent['sourceVersion'])['notModified'])
            with patch('bridge.features.sessions.store._rollout_metadata_tail', side_effect=AssertionError('unchanged rollout')):
                self.assertEqual(read('recent')['meta']['contextUsage']['usedTokens'], 20)
            with session.condition:
                session.state.update(latestTokenUsageInfo={'last': {'totalTokens': 20}, 'modelContextWindow': 100},
                                     tokenUsageFromHistory=True)
                session.changed()
            record(35)
            self.assertFalse(read('watch', ifVersion=recent['sourceVersion'])['notModified'])
            self.assertEqual(read('recent')['meta']['contextUsage']['usedTokens'], 35)
            with session.condition:
                session.state['latestTokenUsageInfo'] = {'last': {'totalTokens': 12}, 'modelContextWindow': 100}
                session.state.pop('tokenUsageFromHistory')
                session.changed()
            record(41)
            self.assertEqual(read('recent')['meta']['contextUsage'], {'usedTokens': 12, 'contextWindow': 100, 'cached': False})

    def test_saved_codex_sync_has_large_pages_and_existing_owner_is_passive(self):
        read = lambda mode, **options: self.bridge.timeline_read(test_bridge.THREAD, 'sync', sync_mode=mode, **options)
        with patch.object(self.bridge, '_attach') as attach, patch.object(self.bridge.store, 'history',
                return_value={'id': test_bridge.THREAD, 'cwd': '/workspace', 'turns': raw_example()}):
            recent = read('recent')
            earlier = read('older', before=recent['before'], limit=100)
            self.assertEqual(sum(sync.primary(row) for row in recent['rows']), 20)
            self.assertEqual(sum(sync.primary(row) for row in earlier['rows']), 100)
            self.assertFalse(recent['meta']['connected'])
            self.assertEqual(read('older', before=recent['before'], limit=100, ifVersion=earlier['version'])['rows'], [])
            attach.assert_not_called()

    def test_native_index_reaches_question_beyond_twelve_windows_and_reuses_completed_pages(self):
        import sqlite3
        from contextlib import closing

        thread = test_bridge.THREAD
        total = 1601
        rollout = self.root / 'sessions/fixture.jsonl'
        rollout.write_text(json.dumps({'type': 'event_msg', 'payload': {'type': 'token_count', 'info': {
            'last_token_usage': {'total_tokens': 425}, 'model_context_window': 2000}}}) + '\n')
        with closing(sqlite3.connect(self.root / 'thread_history_1.sqlite')) as db, db:
            db.executescript("""
                CREATE TABLE thread_items(thread_id,turn_id,rollout_ordinal,item_json);
                CREATE TABLE thread_turns(thread_id,turn_id,status,error_json,started_at,first_user_item_id);
                CREATE TABLE thread_history_projection_state(thread_id,next_rollout_byte_offset);
            """)
            db.execute('INSERT INTO thread_history_projection_state VALUES(?,?)', (thread, rollout.stat().st_size))
            db.execute('INSERT INTO thread_turns VALUES(?,?,?,?,?,?)', (thread, 't', 'completed', None, 1, 'q'))
            items = [{'id': 'q', 'type': 'userMessage', 'content': [{'type': 'text', 'text': 'original'}]},
                     *({'id': str(i), 'type': 'commandExecution', 'command': str(i)} for i in range(total)),
                     {'id': 'a', 'type': 'agentMessage', 'text': 'answer'}]
            db.executemany('INSERT INTO thread_items VALUES(?,?,?,?)',
                           ((thread, 't', i, json.dumps(item)) for i, item in enumerate(items)))
        read = lambda mode, **kw: self.bridge.timeline_read(thread, 'sync', sync_mode=mode, **kw)
        recent = read('recent')
        self.assertEqual([r['text'] for r in recent['rows'] if sync.primary(r)], ['original', 'answer'])
        self.assertEqual(recent['meta']['contextUsage'], {'usedTokens': 425, 'contextWindow': 2000, 'cached': True})
        group = recent['turns'][0]['processes'][0]['key']
        orders = []
        page = {}
        with patch.object(self.bridge.store, 'history', side_effect=AssertionError('unnecessary source reread')):
            while not orders or page.get('next'):
                page = read('process', key=group, limit=100, **({'after': page['next']} if orders else {}))
                orders.extend(row['order'] for row in page['rows'])
        self.assertEqual(orders, list(range(total)))

    def test_partial_owner_turn_joins_saved_prefix_without_restoring_an_obsolete_answer(self):
        from bridge.app.service import LiveSession

        thread = test_bridge.THREAD
        session = LiveSession(thread)
        tool = {'id': 'tool', 'type': 'commandExecution', 'command': 'visible boundary'}
        saved = {'id': thread, 'turns': [{'turnId': 't', 'status': 'completed', 'items': [
            {'type': 'userMessage', 'id': 'q', 'content': [{'type': 'text', 'text': 'original'}]},
            tool, {'type': 'agentMessage', 'id': 'old', 'text': 'superseded'}]}]}
        native = {'turnId': 't', 'status': 'inProgress', 'itemsPagination': {'hasLoadedOldest': False},
                  'items': [tool, {'type': 'agentMessage', 'id': 'live', 'text': 'current'}]}
        with session.condition:
            session.state = {'id': thread, 'turns': [native]}
            session.connected = True
            session.changed()
        with patch.object(self.bridge, 'session', return_value=session), \
                patch.object(self.bridge.store, 'history', return_value=saved):
            data = self.bridge.timeline_read(thread, 'sync', sync_mode='recent')
        self.assertEqual([r['text'] for r in data['rows'] if sync.primary(r)], ['original', 'current'])
        self.assertEqual([r['id'] for r in native['items']], ['tool', 'live'])
        self.assertEqual(data['turns'][0]['status'], 'inProgress')

    def test_watch_updates_from_saved_revision_without_resending_upstream_bodies(self):
        read = lambda mode, **options: self.bridge.timeline_read(test_bridge.THREAD, 'sync', sync_mode=mode, **options)
        saved = {'id': test_bridge.THREAD, 'turns': raw_example()}
        with patch.object(self.bridge, '_refresh_async') as attach, patch.object(self.bridge.store, 'history', return_value=saved) as history, \
                patch.object(self.bridge.store, 'history_revision', return_value=[1, 2, 3]) as revision:
            recent = read('recent')
            history.assert_called_once()
            self.assertTrue(read('watch', ifVersion=recent['sourceVersion'])['notModified'])
            revision.return_value = [1, 2, 4]
            self.assertFalse(read('watch', ifVersion=recent['sourceVersion'])['notModified'])
            history.assert_called_once()
            read('recent')
            self.assertEqual(history.call_count, 2)
            self.assertEqual(attach.call_count, 2)


class HttpSyncAuthorizationTests(WorkspaceEndpoint):
    def test_sync_requires_login_before_disclosing_a_version(self):
        path = f'/api/sessions/{test_bridge.THREAD}/sync?mode=watch&ifVersion={"0" * 24}'
        target = self.server.bridge.timeline_read = Mock(return_value={'version': 'secret'})
        self.assertEqual(self.request('GET', path)[0], 401)
        target.assert_not_called()
        response = self.request('GET', path, headers=self.login())
        self.assertEqual(response[0], 200)
        self.assertEqual(response[2], {'version': 'secret', 'waitSupported': True})
        target.assert_called_once_with(test_bridge.THREAD, 'sync', sync_mode='watch', ifVersion='0' * 24)

    def test_watch_wakes_on_source_change_and_does_not_reuse_revoked_auth(self):
        seen = threading.Event()
        condition = threading.Condition()
        marker = [0]

        def wait(previous, delay):
            with condition:
                condition.wait_for(lambda: marker[0] != previous, delay)

        def version(*args, **kwargs):
            seen.set()
            return {'version': str(marker[0]) * 24, 'notModified': marker[0] == 0}

        self.server.bridge.timeline_read = Mock(side_effect=version)
        self.server.bridge.sync_watch_source = Mock(return_value=(lambda: marker[0], wait, 2))
        path = f'/api/sessions/{test_bridge.THREAD}/sync?mode=watch&ifVersion={"0" * 24}&waitMs=4000'
        for revoked in (False, True):
            with self.subTest(revoked=revoked):
                marker[0] = 0
                seen.clear()
                headers = self.login()
                response = []
                poller = threading.Thread(target=lambda: response.append(self.request('GET', path, headers=headers)))
                poller.start()
                self.assertTrue(seen.wait(2))
                if revoked:
                    self.server.auth.logout(headers['Cookie'].split('=', 1)[1])
                start = time.monotonic()
                with condition:
                    marker[0] = 1
                    condition.notify_all()
                poller.join(2)
                self.assertFalse(poller.is_alive())
                self.assertLess(time.monotonic() - start, 1)
                self.assertEqual(response[0][0], 401 if revoked else 200)
                if revoked:
                    self.assertNotIn('version', response[0][2])
                else:
                    self.assertEqual(response[0][2], {'version': '1' * 24, 'notModified': False, 'waitSupported': True})

    def test_desktop_enabled_guard_precedes_version_only_reads(self):
        path = '/api/desktop-sessions/claude/sync?sessionId=chat&mode=watch'
        headers = self.login()
        manager = self.server.desktop_sessions = Mock()
        manager.require_enabled.side_effect = ValueError('disabled')
        self.assertEqual(self.request('GET', path)[0], 401)
        manager.require_enabled.assert_not_called()
        response = self.request('GET', path, headers=headers)
        self.assertEqual(response[0], 400)
        manager.require_enabled.assert_called_once_with('claude')
        manager.history_sync.assert_not_called()


class SyncAuthorizationTests(unittest.TestCase):
    def test_relay_only_allows_read_operations_for_supported_routes(self):
        urls = [f'/api/sessions/{test_bridge.THREAD}/sync',
                *(f'/api/desktop-sessions/{provider}/sync?sessionId=chat' for provider in ('claude', 'deepseek', 'zcode', 'antigravity'))]
        for url in urls:
            validate('GET', url)
            with self.assertRaises(PermissionError):
                validate('POST', url)
        with self.assertRaises(PermissionError):
            validate('GET', '/api/desktop-sessions/unknown/sync')

    def test_unchanged_watch_holds_a_bound_without_rebuilding_projection(self):
        marker = [1]
        initial = Mock(return_value={'version': '0' * 24, 'notModified': True})
        start = time.monotonic()
        value = sync.wait_for_watch(initial, 80, (lambda: marker[0], lambda old, seconds: time.sleep(seconds), .01))
        self.assertGreaterEqual(time.monotonic() - start, .075)
        self.assertLess(time.monotonic() - start, 1)
        self.assertEqual(initial.call_count, 1)
        self.assertEqual(value, {'version': '0' * 24, 'notModified': True, 'waitSupported': True})

    def test_watch_wait_parameter_is_bounded_and_watch_only(self):
        self.assertEqual(sync.parse_query({'mode': ['watch'], 'waitMs': ['8000']}),
                         ('watch', {'waitMs': 8000}))
        for query in ({'mode': ['watch'], 'waitMs': ['8001']}, {'mode': ['recent'], 'waitMs': ['1']},
                      {'mode': ['watch'], 'waitMs': ['-1']}):
            with self.subTest(query=query), self.assertRaises(ValueError):
                sync.parse_query(query)

    def test_parse_page_limits_and_reject_excessive_conditional_indexes(self):
        key, version = '0' * 24 + '-0', '1' * 24
        self.assertEqual(sync.parse_query({'known': [key + ':' + version], 'omitTurn': ['turna']}),
                         ('recent', {'known': {key: version}, 'omitTurn': frozenset({'turna'})}))
        for query in ({'limit': ['101']}, {'known': [key + ':' + version] * 101}, {'mode': ['process']},
                      {'omitTurn': ['turn'] * 101}, {'mode': ['recent', 'watch']}):
            with self.subTest(query=query), self.assertRaises(ValueError):
                sync.parse_query(query)


class ReadingProseTests(WorkspaceEndpoint):
    def setUp(self):
        super().setUp()
        self.headers = self.login()
        self.path = f'/api/sessions/{test_bridge.THREAD}/sync?host=local&mode='
        self.rows = [
            dict(id='question', role='user', kind='userMessage', text='Question'),
            dict(id='before', role='activity', kind='commandExecution', text='hidden-command'),
            dict(id='note', role='assistant', kind='agentMessage', phase='commentary',
                 status='completed', text='Public paragraph'),
            dict(id='reason', role='reasoning', kind='reasoning', text='hidden-reasoning'),
            dict(id='after', role='activity', kind='commandExecution', text='hidden-output'),
        ]
        self.tl = projection([dict(id='turn', status='inProgress', messages=self.rows)],
                             id=test_bridge.THREAD, host='local')
        self.server.bridge.host = 'local'
        self.server.bridge.timeline_read = Mock(side_effect=lambda sid, op, sync_mode, **kw:
                                                 sync.read(self.tl, sync_mode, **kw))

    def test_only_prose_recent_declares_an_incomplete_active_tail_even_after_older_turns(self):
        turns = example_turns()[:12] + [dict(id='live', status='inProgress', itemsComplete=False, messages=self.rows)]
        timeline = projection(turns)
        result = sync.read(timeline, 'recent', prose=True)
        self.assertEqual(result.get('partialTurn'), 'live')
        self.assertGreater(len(result['turns']), 1)
        self.assertNotIn('partialTurn', result['meta'])
        self.assertFalse(result['range']['complete'])
        self.assertFalse(result['deleted'])
        known = {r['key']: r['version'] for r in result['index']}
        lean = sync.read(timeline, 'recent', known=known, prose=True, indexOnly=True)
        self.assertEqual((lean['partialTurn'], lean['before'], lean['rows']), ('live', result['before'], []))
        self.assertEqual(result['index'], lean['index'])
        self.assertNotIn('partialTurn', sync.read(timeline, 'recent'))
        self.assertNotIn('partialTurn', sync.read(timeline, 'older', prose=True, before=result['before']))
        self.assertNotIn('partialTurn', sync.read(timeline, 'range', prose=True,
                         start=result['index'][-2]['key'], end=result['index'][-1]['key']))
        turns[-1]['itemsComplete'] = True
        full = sync.read(projection(turns), 'recent', prose=True, ifVersion=result['version'])
        self.assertNotIn('partialTurn', full)
        self.assertFalse(full['notModified'])
        self.assertEqual(result['index'], full['index'])
        turns[-1].update(status='completed', itemsComplete=False)
        self.assertNotIn('partialTurn', sync.read(projection(turns), 'recent', prose=True))
        turns.append(dict(id='next', status='inProgress', itemsComplete=False, messages=[]))
        self.assertNotIn('partialTurn', sync.read(projection(turns), 'recent', prose=True))

    def test_public_paragraph_is_visible_without_discovering_tools(self):
        auth = self.request('GET', '/api/auth', headers=self.headers)[2]
        self.assertEqual(auth['sessionProse'], 1)
        path = self.path + 'recent&prose=1'
        self.assertEqual(self.request('GET', path)[0], 401)
        self.server.bridge.timeline_read.assert_not_called()
        status, _, view = self.request('GET', path, headers=self.headers)
        self.assertEqual(status, 200)
        self.assertEqual(view['separateProse'], 1)
        self.assertNotIn('hidden-', json.dumps(view))
        q, left, note, right = view['rows']
        self.assertEqual((note['text'], note['status']), ('Public paragraph', 'completed'))
        self.assertFalse(note['forkable'])
        self.assertEqual([left['processCount'], right['processCount']], [1, 2])
        self.assertEqual(sync.watch(self.tl)['version'], view['sourceVersion'])
        legacy = sync.read(self.tl, 'recent')
        self.assertEqual(len(legacy['rows']), 2)
        self.assertNotIn('Public paragraph', json.dumps(legacy))
        self.assertNotEqual(legacy['rows'][1]['key'], left['key'])
        for group in (left, right):
            key = group['key']
            self.assertFalse(sync.needs_older(self.tl, 'process', dict(key=key, prose=True)))
            self.assertTrue(sync.needs_older(self.tl, 'process', dict(key=key)))
            steps = self.request('GET', self.path + 'process&prose=1&key=' + key, headers=self.headers)[2]
            self.assertEqual(len(steps['rows']), group['processCount'])
            self.assertNotIn('Public paragraph', json.dumps(steps))
        self.rows.append(dict(id='extra', role='activity', kind='commandExecution', text='hidden-extra'))
        self.tl.update(dict(sequence=2, turns=[dict(id='turn', status='inProgress', messages=self.rows)]),
                       conversation=True)
        delta = sync.read(self.tl, 'recent', prose=True, known={r['key']: r['version'] for r in view['rows']})
        self.assertEqual([r['key'] for r in delta['rows']], [right['key']])
        self.assertEqual(delta['unchanged'], [q['key'], left['key'], note['key']])
        self.assertEqual(delta['rows'][0]['processCount'], 3)
        self.assertNotIn('hidden-', json.dumps(delta))
        older = sync.read(self.tl, 'older', prose=True, before=right['key'])
        self.assertEqual(older['rows'][-1]['key'], note['key'])
        scoped = sync.read(self.tl, 'range', prose=True, start=left['key'], end=right['key'])
        self.assertEqual(scoped['rows'][1]['key'], note['key'])

    def test_projection_cannot_be_selected_for_other_routes(self):
        for query in ('watch&prose=1', 'recent&prose=0', 'recent&prose=1&prose=1'):
            self.assertEqual(self.request('GET', self.path + query, headers=self.headers)[0], 400)
        self.server.bridge.timeline_read.assert_not_called()

    def test_task_shelf_stamp_skips_commands_and_follows_only_plan_input(self):
        def current(seq):
            self.tl.update(dict(sequence=seq, turns=[dict(id='turn', status='inProgress', messages=self.rows)]),
                           conversation=True)
            page = sync.read(self.tl, 'recent', prose=True)
            self.assertEqual(page['rows'][-1]['planRevision'], page['index'][-1]['planRevision'])
            self.assertNotIn('hidden-', json.dumps(page))
            self.assertNotIn('planRevision', json.dumps(sync.read(self.tl, 'recent')))
            return page['index'][-1]['planRevision']

        self.assertEqual(current(2), '')
        self.rows.append(dict(id='plan', role='activity', kind='dynamicToolCall', toolName='update_plan',
                              status='completed', text='hidden-plan'))
        plan = current(3)
        self.assertRegex(plan, r'^[0-9a-f]{24}$')
        self.rows.append(dict(id='run', role='activity', kind='commandExecution', text='hidden-command'))
        self.assertEqual(current(4), plan)
        self.rows[-2]['text'] = 'hidden-new-plan'
        self.assertNotEqual(current(5), plan)
        self.rows[-2]['toolName'] = 'not_update_plan'
        self.assertEqual(current(6), '')

    def test_rolling_native_window_keeps_public_prefix_across_tool_eviction(self):
        from bridge.app.service import LiveSession
        source = dict(id='chat', cwd='/fixture', modelProvider='provider')
        session = LiveSession('chat')
        session.connected = True
        def note(i):
            return dict(type='agentMessage', phase='commentary', id=f'msg-{i}', text=f'paragraph {i}')
        history = [dict(type='userMessage', id='q', content=[dict(type='text', text='start')])]
        for i in range(27):
            history.extend((dict(type='function_call', call_id=f'saved-{i}', name='exec_command',
                                 arguments='hidden-command'), note(i)))
        def view(rows, saved=history, identity=source):
            native = dict(source, turns=[dict(turnId='t', status='inProgress', turnStartedAtMs=1000,
                                               _itemsComplete=False, items=rows)])
            with session.condition:
                session.state = copy.deepcopy(native)
                session.set_history(dict(identity, turns=[dict(turnId='t', status='inProgress',
                    startedAt='1970-01-01T00:00:01.109Z', items=saved)]))
                result = session.timeline_view(True, sync_history=True)
            self.assertEqual(session.state, native)
            self.assertFalse(result['requests'])
            return sync.read(projection(result['turns']), 'recent', prose=True)

        tools = [dict(type='commandExecution', id=f'native-{i}', command='hidden-live') for i in range(99)]
        previous = None
        for start in range(100):
            page = view(tools[start:]+[note(26)])
            keys = [r['key'] for r in page['index'] if r['role'] == 'assistant']
            self.assertEqual(len(keys), 20)
            self.assertEqual(keys, previous or keys)
            self.assertNotIn('hidden-', json.dumps(page))
            previous = keys
        for page in (view(tools + [note(26)], identity=dict(source, cwd='/other')),
                     view(tools + [note(26)], identity=dict(source, modelProvider='changed')),
                     view(tools + [note(26)], history + [note(26)]),
                     view(tools + [dict(note(26), text='edited')]),
                     view(tools + [dict(note(26), id='different')])):
            self.assertEqual(sum(r['role'] == 'assistant' for r in page['rows']), 1)

    def test_command_only_window_retains_verified_preceding_commentary_across_eviction(self):
        from bridge.app.service import LiveSession
        source = dict(id='chat', cwd='/fixture', modelProvider='provider')
        session = LiveSession('chat')
        session.connected = True
        session.owner = 'desktop'
        note = dict(type='agentMessage', phase='commentary', id='witness', text='anchor')
        older = dict(note, id='older', text='prior')
        saved = [older, note]
        tools = [dict(type='commandExecution', id=f'native-{i}', command='hidden') for i in range(110)]
        def view(rows, history=saved):
            native = dict(source, turns=[dict(turnId='t', status='inProgress', _itemsComplete=False, items=rows)])
            with session.condition:
                session.state = copy.deepcopy(native)
                session.set_history(dict(source, turns=[dict(turnId='t', status='inProgress', _itemsComplete=False, items=history)]))
                result = session.timeline_view(True, sync_history=True)
                self.assertEqual(session.state, native)
                self.assertFalse(result['requests'])
                self.assertFalse(result['turns'][0]['itemsComplete'])
                self.assertEqual(len(session.view()['turns'][0]['messages']), len(rows))
                return [r['id'] for r in result['turns'][0]['messages'] if r['role']=='assistant']
        warm = [note, *tools[:99]]
        self.assertEqual(view(warm), ['older', 'witness'])
        for offset in range(10):
            self.assertEqual(view(tools[offset:offset+100]), ['older', 'witness'])
        self.assertEqual(view(tools[10:], [older, dict(note, text='edited')]), [])
        for change in ('epoch', 'owner', 'auth', 'ambiguous', 'reordered', 'foreign', 'deleted', 'duplicate', 'rollback'):
            self.assertEqual(view(warm), ['older', 'witness'])
            fresh = tools[:100]
            history = saved
            if change == 'epoch':
                session.connection_epoch += 1
            if change == 'owner':
                session.owner += '2'
            if change == 'auth':
                source['auth'] = {'kind': 'different'}
            if change == 'rollback':
                fresh = fresh[:-3]
            if change == 'ambiguous':
                fresh[2] = fresh[1]
            if change == 'reordered':
                fresh[1], fresh[2] = fresh[2], fresh[1]
            if change == 'foreign':
                fresh = [dict(row, id='other-'+row['id']) for row in fresh]
            if change == 'deleted':
                history = [older]
            if change == 'duplicate':
                history = [older, note, note]
            self.assertEqual(view(fresh, history), [], change)

    def test_first_native_steering_item_does_not_drop_a_prior_complete_tool_group(self):
        from bridge.features.sessions.model import prepend_saved_process
        older = dict(id='older', kind='agentMessage', phase='commentary', role='assistant', text='earlier')
        note = dict(older, id='anchor', text='ready')
        steer = dict(id='live', kind='steeringUserMessage', role='user', text='current input')
        tool = dict(id='stored-tool', role='activity', kind='commandExecution')
        saved = [older, tool, dict(steer, id='storage', kind='userMessage'), note]
        for before in ([dict(tool, id='live-tool')], []):
            live = dict(id='turn', status='inProgress', itemsComplete=False, messages=[*before, steer, note])
            prepend_saved_process([live], [dict(id='turn', messages=saved)], rolling=True)
            self.assertFalse(live['itemsComplete'])
            self.assertEqual([item['id'] for item in live['messages']],
                             ['older', 'live-tool' if before else 'stored-tool', 'live', 'anchor'])

    def test_partial_window_aligned_steering_stays_native_and_unverified_gaps_stay_empty(self):
        from bridge.features.sessions.model import prepend_saved_process
        earlier = dict(id='older', kind='agentMessage', phase='commentary', role='assistant', text='earlier')
        note = dict(earlier, id='witness', text='public')
        steer = dict(id='live', kind='steeringUserMessage', role='user', text='corrected')
        tool = dict(id='active', role='activity', kind='commandExecution')
        saved = [earlier, dict(steer, id='saved', kind='userMessage'), dict(tool, id='other'), note]
        for name, changed in [('ok', {}), ('edited', {'text': 'altered'}), ('file', {'attachments': [{}]})]:
            with self.subTest(name=name):
                live = dict(id='turn', status='inProgress', itemsComplete=False,
                            messages=[dict(steer, **changed), tool, note])
                prepend_saved_process([live], [dict(id='turn', messages=saved)], rolling=True)
                self.assertEqual([r['id'] for r in live['messages']],
                                 (['older'] if name == 'ok' else []) + ['live', 'active', 'witness'])
                self.assertFalse(live['itemsComplete'])


if __name__ == '__main__':
    unittest.main()
