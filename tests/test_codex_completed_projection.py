"""Desktop completion events and native history must agree before filling display gaps."""
import copy
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from contextlib import closing
from unittest.mock import Mock, patch

from bridge.app.service import Bridge, LiveSession
from bridge.clients.codex.cli_session import CliSessions
from bridge.features.sessions import sync
from bridge.features.sessions.model import normalize_state, restore_indexed_process
from bridge.features.sessions.store import SessionStore
from bridge.features.sessions.timeline import Timeline


def fixture():
    source = ('<codex_delegation>\n  <source_thread_id>abc12345-1234-1234-1234-123456789abc</source_thread_id>\n'
              '  <input>原始任务\n保留格式</input>\n</codex_delegation>')
    reply = '<send_user_message_question_reply>' + json.dumps([{
        'questionItemId': '["request_user_input_async","card",0]', 'question': '继续？', 'answer': '继续'
    }]) + '</send_user_message_question_reply>'
    items = [
        {'id': 'open', 'type': 'functionCallOutput', 'namespace': 'codex_app',
         'name': 'create_thread', 'output': source},
        {'id': 'comment', 'type': 'agentMessage', 'phase': 'commentary', 'text': '说明'},
        {'id': 'tool', 'type': 'commandExecution', 'command': 'echo fixture', 'aggregatedOutput': 'fixture'},
        {'id': 'card', 'type': 'agentMessage', 'phase': 'final_answer', 'text': 'card text',
         'questions': [{'title': '继续？', 'options': ['继续']}]},
        {'id': 'reply', 'type': 'userMessage', 'content': [{'type': 'text', 'text': reply}]},
        {'id': 'final', 'type': 'agentMessage', 'phase': 'final_answer', 'text': '完成'}]
    return {'id': 'chat', 'cwd': '/fixture', 'modelProvider': 'provider', 'turns': [
        {'turnId': 'turn', 'status': 'completed', 'turnStartedAtMs': 1000, 'items': items}]}


def view(state):
    return normalize_state(state, process_bodies=False)


def timeline(state):
    result = Timeline()
    result.update(dict(state, sequence=1), conversation=True)
    return result


class CompletedProjectionTests(unittest.TestCase):
    def test_only_valid_complete_opening_is_a_read_only_question(self):
        for name, structured in [('create_thread', False), ('send_message_to_thread', True)]:
            state = fixture()
            first = state['turns'][0]['items'][0]
            first['name'] = name
            if structured:
                first['output'] = {'text': first['output'], 'truncated': False}
            raw = copy.deepcopy(state)
            result = sync.page(timeline(view(state)), 'recent')
            row = result['rows'][0]
            self.assertEqual((row['kind'], row['role'], row['text'], row['originalQuestion']),
                             ('functionCallOutput', 'user', '原始任务\n保留格式', True))
            self.assertFalse(row['editable'] or row['forkable'])
            self.assertTrue({'requestId', 'editMessageId', 'forkMessageId', 'revertMessageId'}.isdisjoint(row))
            self.assertEqual(state, raw)
            self.assertEqual(normalize_state(state)['turns'][0]['messages'][0]['role'], 'activity')

    def test_reject_other_tools_partial_head_and_ambiguous_delegation(self):
        for reason in ('namespace', 'name', 'type', 'id', 'truncated', 'unknown-truncation', 'partial',
                       'later', 'duplicate', 'source', 'trailing', 'empty'):
            with self.subTest(reason=reason):
                state = fixture()
                turn = state['turns'][0]
                first = turn['items'][0]
                if reason in ('namespace', 'name', 'type', 'id'):
                    first[reason] = ''
                elif reason in ('truncated', 'unknown-truncation'):
                    first['output'] = {'text': first['output'], 'truncated': True if reason == 'truncated' else None}
                elif reason == 'partial':
                    turn['_itemsComplete'] = False
                elif reason == 'later':
                    turn['items'].insert(0, {'type': 'sleep', 'id': 'wait'})
                elif reason == 'duplicate':
                    first['output'] = first['output'].replace('</input>', '</input><input>duplicate</input>')
                elif reason == 'source':
                    first['output'] = first['output'].replace('abc12345', 'invalid')
                elif reason == 'trailing':
                    first['output'] += ' untrusted'
                else:
                    first['output'] = first['output'].replace('原始任务\n保留格式', ' ')
                self.assertFalse(any(m['role'] == 'user' and m['kind'] == 'functionCallOutput'
                                     for m in view(state)['turns'][0]['messages']))

    def test_structured_question_is_not_a_final_answer_or_process_step(self):
        state = fixture()
        result = timeline(view(state))
        self.assertEqual([r['kind'] for r in result.conversation_rows],
                         ['functionCallOutput', 'processPage', 'agentMessage', 'processPage', 'agentMessage'])
        self.assertEqual([r['text'] for r in result.rows if r['role'] == 'assistant'], ['说明', 'card text\n\n### 继续？\n\n1. 继续', '完成'])
        self.assertEqual([r['kind'] for r in [item for group in result.process_groups.values() for item in group]],
                         ['agentMessage', 'commandExecution', 'userMessage'])
        self.assertEqual(view(state)['requests'], [])
        del state['turns'][0]['items'][-2:]
        self.assertEqual(view(state)['requests'][0]['id'], 'async:turn:card')
        question = timeline(view(state)).conversation_rows[-1]
        self.assertEqual(question['interaction'], 'question')
        self.assertIsNone(question['phase'])
        self.assertFalse(question['forkable'])
        state['turns'][0]['items'][-1]['questions'] = []
        self.assertEqual(timeline(view(state)).conversation_rows[-1]['text'], 'card text')

    def test_reject_replaced_or_obsolete_turns_and_nonunique_evidence(self):
        for reason in ('id', 'cwd', 'modelProvider', 'turnId', 'turnStartedAtMs', 'incomplete', 'status',
                       'wrong-answer', 'wrong-id', 'removed-input', 'ambiguous', 'duplicate-turn', 'old-final',
                       'new-process', 'rolled-back', 'synthetic'):
            with self.subTest(reason=reason):
                saved = fixture()
                live = copy.deepcopy(saved)
                current = live['turns'][0]
                current['items'] = current['items'][-2:]
                prior = saved['turns'][0]
                if reason in ('id', 'cwd', 'modelProvider'):
                    saved[reason] = 'changed'
                elif reason in ('turnId', 'turnStartedAtMs'):
                    prior[reason] = 999
                elif reason == 'incomplete':
                    prior['_itemsComplete'] = False
                elif reason == 'status':
                    prior['status'] = 'interrupted'
                elif reason == 'wrong-answer':
                    prior['items'][-1]['text'] = 'stale'
                elif reason == 'wrong-id':
                    prior['items'][-1]['id'] = 'other'
                elif reason == 'removed-input':
                    prior['items'].insert(0, {'id': 'old', 'type': 'userMessage', 'content': []})
                elif reason == 'ambiguous':
                    prior['items'][1]['id'] = 'tool'
                elif reason == 'duplicate-turn':
                    saved['turns'].append(copy.deepcopy(prior))
                elif reason == 'old-final':
                    prior['items'][1]['phase'] = 'final_answer'
                elif reason == 'new-process':
                    current['items'].insert(0, {'id': 'current', 'type': 'sleep'})
                elif reason == 'rolled-back':
                    live['turns'] = []
                else:
                    prior['items'][1]['_syntheticId'] = True
                result = view(live)
                expected = copy.deepcopy(result)
                restore_indexed_process(result, view(saved))
                self.assertEqual(result, expected)


class IndexedCompletionTests(unittest.TestCase):
    def setUp(self):
        scratch = Path(__file__).resolve().parents[1] / '.tmp'
        scratch.mkdir(exist_ok=True)
        temp = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        (self.root / 'sessions').mkdir()
        self.rollout = self.root / 'sessions' / 'fixture.jsonl'
        self.rollout.write_text('{}\n')
        self.saved = fixture()
        self.db = self.root / 'thread_history_1.sqlite'
        with closing(sqlite3.connect(self.db)) as db, db:
            db.executescript("""
                CREATE TABLE thread_items(thread_id,turn_id,rollout_ordinal,item_json);
                CREATE TABLE thread_turns(thread_id,turn_id,status,error_json,started_at,first_user_item_id);
                CREATE TABLE thread_history_projection_state(thread_id,next_rollout_byte_offset);
            """)
            db.execute("INSERT INTO thread_history_projection_state VALUES('chat',?)", (self.rollout.stat().st_size,))
            db.execute("INSERT INTO thread_turns VALUES('chat','turn','completed',NULL,1,'reply')")
            db.executemany("INSERT INTO thread_items VALUES('chat','turn',?,?)",
                           [(i, json.dumps(item)) for i, item in enumerate(self.saved['turns'][0]['items'])])
        self.bridge = Bridge.__new__(Bridge)
        self.bridge.store = SessionStore(self.root)
        self.bridge.store.get = Mock(return_value={'rollout_path': str(self.rollout), 'cwd': '/fixture',
                                                   'model_provider': 'provider'})
        self.session = LiveSession('chat')
        self.session.connected = True
        self.session.owner = 'desktop'
        self.session.state = copy.deepcopy(self.saved)
        self.session.state['turns'][0]['items'] = self.session.state['turns'][0]['items'][-2:]

    def read(self):
        self.bridge._sync_history_source(self.session, 'recent', {})
        return self.session.timeline_view(True, sync_history=True)

    def test_real_completion_event_and_repeated_read_only_restore_the_display(self):
        def receive(_, state):
            with self.session.condition:
                self.session.state = state
                self.session.changed()
        client = CliSessions(self.root, receive, lambda *_: None)
        process = client.client.process = object()
        client.joined['chat'] = process
        client.states['chat'] = copy.deepcopy(self.saved)
        client.metadata['chat'] = {'cwd': '/fixture', 'modelProvider': 'provider', 'model': 'test'}
        final = self.saved['turns'][0]['items'][-1]
        client._event({'method': 'turn/completed', 'params': {'threadId': 'chat', 'turn': {
            'id': 'turn', 'status': 'completed', 'items': [final]}}})
        raw = copy.deepcopy(self.session.state)
        self.assertEqual(len(raw['turns'][0]['items']), 2)
        result = self.read()
        self.assertEqual(self.session.state, raw)
        self.assertEqual(self.session.view()['requests'], [])
        self.assertEqual(len(self.session.view()['turns'][0]['messages']), 2)
        self.assertEqual([m['id'] for m in result['turns'][0]['messages']],
                         ['open', 'comment', 'tool', 'card', 'reply', 'final'])
        self.assertEqual([r['processCount'] for r in timeline(result).conversation_rows if r['kind'] == 'processPage'], [2, 1])
        client.client.request = Mock(return_value={'thread': {
            'id': 'chat', 'cwd': '/fixture', 'modelProvider': 'provider', 'status': {'type': 'idle'},
            'turns': [{'id': 'turn', 'startedAt': 1, 'status': 'completed', 'items': raw['turns'][0]['items']}]}})
        client.refresh('chat')
        with patch.object(self.bridge.store, 'indexed_process_tail', side_effect=AssertionError('reread')):
            self.assertEqual(len(self.read()['turns'][0]['messages']), 6)
        self.assertEqual(client.client.request.call_args.args[0], 'thread/read')
        self.assertEqual(client.client.request.call_count, 1)
        self.rollout.write_text('{}\n{}\n')
        self.assertEqual(len(self.read()['turns'][0]['messages']), 2)

    def test_truncated_or_missing_index_does_not_fall_back_to_unbounded_history(self):
        with closing(sqlite3.connect(self.db)) as db, db:
            db.executemany("INSERT INTO thread_items VALUES('chat','turn',?,?)",
                           [(-i, json.dumps({'id': str(i), 'type': 'sleep'})) for i in range(1, 102)])
        with patch.object(self.bridge.store, '_history', side_effect=AssertionError('rollout fallback')):
            self.assertEqual(len(self.read()['turns'][0]['messages']), 2)
            self.db.unlink()
            self.session.connection_epoch += 1
            self.assertEqual(len(self.read()['turns'][0]['messages']), 2)

    def test_bare_final_recovers_only_delegated_response_without_its_request_identity(self):
        self.session.state['turns'][0]['items'] = self.session.state['turns'][0]['items'][-1:]
        recovered = self.read()
        self.assertEqual([m['id'] for m in recovered['turns'][0]['messages']],
                         ['open', 'comment', 'tool', 'card', 'reply', 'final'])
        self.assertFalse(any(r['editable'] for r in timeline(recovered).rows))
        self.assertEqual(recovered['requests'], [])
        self.assertEqual(len(self.session.view()['turns'][0]['messages']), 1)

    def test_byte_budget_rejects_oversize_process_without_dropping_owner_reply(self):
        with patch('bridge.features.sessions.store.PROCESS_TAIL_BYTES', 512):
            self.assertEqual(len(self.read()['turns'][0]['messages']), 2)

    def test_removed_evidence_is_invalidated_before_detail_even_without_another_recent_page(self):
        self.assertEqual(len(self.read()['turns'][0]['messages']), 6)
        self.rollout.write_text('{}\n{}\n')
        self.bridge._sync_history_source(self.session, 'body', {'key': 'tool'})
        current = self.session.timeline_view(True, sync_history=True)
        self.assertEqual([m['id'] for m in current['turns'][0]['messages']], ['reply', 'final'])

    def test_reconnect_cannot_inherit_evidence_when_index_unavailable(self):
        self.assertEqual(len(self.read()['turns'][0]['messages']), 6)
        with self.session.condition:
            self.session.owner = 'new-owner'
            self.session.connection_epoch += 1
            self.session.changed()
        self.db.unlink()
        self.assertEqual(len(self.read()['turns'][0]['messages']), 2)


class ContextProjection(unittest.TestCase):
    def test_context_is_not_an_opening_question_or_a_delegation_boundary(self):
        agents = '# AGENTS.md instructions for /work\n\n<INSTRUCTIONS>\n项目规范\n</INSTRUCTIONS>'
        env = '<environment_context>\n  <cwd>/work</cwd>\n</environment_context>'
        blocks = [{'type': 'input_text', 'text': t} for t in (agents, env)]
        injected = {'type': 'userMessage', 'id': 'meta', 'content': blocks}
        turn = {'turnId': 'turn', 'params': {'input': blocks}, 'items': [injected], 'status': 'completed'}
        def messages():
            return normalize_state({'turns': [turn]}, process_bodies=False)['turns'][0]['messages']
        self.assertEqual(messages(), [])
        turn['items'].append({'id': 'real', 'type': 'userMessage',
                              'content': blocks + [{'type': 'input_text', 'text': '解释 AGENTS.md'}]})
        self.assertEqual([m['text'] for m in messages()], ['解释 AGENTS.md'])
        self.assertTrue(messages()[0]['_firstUser'])
        self.assertEqual(len(injected['content']), 2)
        turn['items'] = [injected]
        turn['_nativeUserMessages'] = [dict(injected, id='accepted')]
        self.assertIn(agents, messages()[0]['text'])
        del turn['_nativeUserMessages']
        turn['items'] = [dict(injected, clientId='posted')]
        self.assertIn(agents, messages()[0]['text'])
        turn['items'] = [dict(injected, content=[{'type': 'text', 'text': agents + '\n请解释这一段'}])]
        self.assertTrue(messages()[0]['text'].endswith('请解释这一段'))
        turn['items'] = [injected, {'id': 'delegated', 'type': 'functionCallOutput', 'namespace': 'codex_app',
            'name': 'create_thread', 'output': '<codex_delegation>\n  <source_thread_id>abc12345-1234-1234-1234-123456789abc</source_thread_id>\n  <input>真实任务</input>\n</codex_delegation>'}]
        self.assertEqual(messages()[0]['text'], '真实任务')

    def test_stored_context_checks_the_real_suffix_and_preserves_mixed_attachments(self):
        from bridge.clients.codex.ipc_json import _store_text
        prefix = '# AGENTS.md instructions for /work\n\n<INSTRUCTIONS>\n' + '规范' * 1600
        context = _store_text([prefix, '\n</INSTRUCTIONS>'])
        question = _store_text([prefix, '\n</INSTRUCTIONS>\n请解释这一段'])
        self.assertEqual(str(context), str(question))
        attachment = {'type': 'localImage', 'path': '/work/picture.png'}
        supplied = [{'type': 'input_text', 'text': context}, attachment, {'type': 'input_text', 'text': '解释图片'}]
        state = {'turns': [{'turnId': 'recorded', 'status': 'completed', 'items': [
            {'id': 'context', 'type': 'userMessage', 'content': [{'type': 'input_text', 'text': context}]},
            {'id': 'actual', 'type': 'userMessage', 'content': supplied}]}]}
        rows = normalize_state(state, item_limit=1)['turns'][0]['messages']
        self.assertEqual([row['text'] for row in rows], ['解释图片'])
        self.assertEqual(rows[0]['attachments'][0]['path'], attachment['path'])
        self.assertTrue(rows[0]['_firstUser'])
        self.assertEqual(len(supplied), 3)
        state['turns'][0]['items'] = [{'id': 'pasted', 'type': 'userMessage',
                                       'content': [{'type': 'input_text', 'text': question}]}]
        row, = normalize_state(state)['turns'][0]['messages']
        self.assertEqual(row['text'].chars, question.chars)
