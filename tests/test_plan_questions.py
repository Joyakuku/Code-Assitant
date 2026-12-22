"""Public plan text is readable independently of any write-capable request."""
import copy
import json
from pathlib import Path
import unittest

from bridge.features.sessions import sync
from bridge.features.sessions.model import normalize_state
from bridge.features.sessions.timeline import Timeline

SAMPLE = json.loads(Path(__file__).with_name('fixtures').joinpath('plan-question.json').read_text())
RAW = SAMPLE['intro'] + '\n\n' + SAMPLE['opening'] + '\n\n' + SAMPLE['body'] + '\n\n:::'


def project(text, *, structured=False, answered=False, phase='final_answer', timeline=None, seq=1):
    item = dict(id='card', type='agentMessage', text=text, phase=phase)
    if structured:
        item['questions'] = SAMPLE['questions']
    items = [item]
    if answered:
        reply = json.dumps([dict(questionItemId='["request_user_input_async","card",0]',
                                 question=SAMPLE['questions'][0]['title'], answer='选第一项')])
        items.append(dict(id='reply', type='userMessage', content=[
            dict(type='text', text='<send_user_message_question_reply>' + reply + '</send_user_message_question_reply>')]))
    source = dict(id='chat', turns=[dict(turnId='t', status='completed', items=items)])
    original = copy.deepcopy(source)
    view = normalize_state(source, process_bodies=False)
    assert original == source
    timeline = timeline or Timeline()
    timeline.update(dict(view, sequence=seq), conversation=True)
    return timeline, view['requests']


class PlanQuestions(unittest.TestCase):
    def test_both_shapes_preserve_all_options_without_extra_requests(self):
        for structured in (True, False):
            for phase in ('final_answer', 'commentary'):
                with self.subTest(structured=structured, phase=phase):
                    tl, requests = project(RAW, structured=structured, phase=phase)
                    [row] = sync.page(tl, 'recent')['rows']
                    self.assertEqual(row['text'], SAMPLE['intro'] + '\n\n' + SAMPLE['body'])
                    self.assertFalse(row['forkable'] or row['editable'])
                    self.assertEqual(row['interaction'], 'question')
                    self.assertEqual(len(requests), int(structured))
                    self.assertEqual(sync.background_tail(tl), ('t', False))

    def test_empty_text_and_answered_history_do_not_depend_on_pending_request(self):
        for initial in ('', SAMPLE['intro'], SAMPLE['questions'][0]['title']):
            tl, requests = project(initial, structured=True)
            self.assertEqual(len(requests), 1)
            row = tl.conversation_rows[0]
            q = SAMPLE['questions'][0]
            for text in [q['title'], *q['options']]:
                self.assertEqual(row['text'].count(text), 1)
            prior = row['key'], row['version']
            tl, requests = project(initial, structured=True, answered=True, timeline=tl, seq=2)
            self.assertFalse(requests)
            self.assertEqual(prior, (tl.conversation_rows[0]['key'], tl.conversation_rows[0]['version']))

    def test_split_marker_replaces_one_row_and_examples_remain_literal(self):
        tl, _ = project(RAW[:RAW.index('question_') + 5])
        key = tl.rows[0]['key']
        tl, _ = project(RAW, timeline=tl, seq=2)
        self.assertEqual(tl.conversation_rows[0]['key'], key)
        self.assertIn(SAMPLE['body'], tl.conversation_rows[0]['text'])
        for example in ('```md\n' + RAW + '\n```', '~~~~\n' + RAW + '\n~~~~', RAW[:-3]):
            tl, requests = project(example)
            self.assertEqual(tl.conversation_rows[0]['text'], example)
            self.assertFalse(requests)
        tl, requests = project(':::question_for_user{}\n\n### 补充说明？\n\n:::')
        self.assertEqual(tl.conversation_rows[0]['text'], '### 补充说明？')
        self.assertFalse(requests)

    def test_message_completion_refreshes_index_even_when_body_and_turn_do_not_change(self):
        def recent(status, **options):
            tl = Timeline()
            message = dict(id='a', role='assistant', kind='agentMessage', phase='final_answer',
                           text='正文没有换行', status=status)
            tl.update(dict(id='chat', sequence=1, turns=[dict(id='t', status='inProgress', messages=[message])]),
                      conversation=True)
            return sync.page(tl, 'recent', **options)

        initial = recent('inProgress')
        row = initial['rows'][0]
        delta = recent('completed', known={row['key']: row['version']}, ifVersion=initial['version'])
        self.assertFalse(delta['notModified'])
        self.assertEqual(delta['unchanged'], [row['key']])
        self.assertEqual(delta['rows'], [])
        self.assertEqual(delta['index'][0]['status'], 'completed')
        self.assertEqual(delta['index'][0]['turnStatus'], 'inProgress')
