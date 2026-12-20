"""Projection-level controls for the mobile reading-window replays."""
import json
from pathlib import Path
import unittest

from bridge.features.sessions import sync
from bridge.features.sessions.timeline import Timeline, encoded

CASES = json.loads((Path(__file__).parent / 'fixtures/mobile-timeline.json').read_text(encoding='utf-8'))


def item(key, role='user', text=None):
    return dict(id=key, kind='userMessage' if role == 'user' else 'agentMessage',
                role=role, text=key if text is None else text)


def project(timeline, records, sequence, **meta):
    timeline.update(dict(id='synthetic', sequence=sequence, turns=records, **meta), conversation=True)


def index(page):
    return {row['key']: row['version'] for row in page['index']}


class MobileTimelineTests(unittest.TestCase):
    def test_control_and_process_changes_do_not_retransmit_previous_answer(self):
        timeline = Timeline()
        answer = dict(item('reply', 'assistant', 'reading' * 1500), phase='final_answer')
        command = dict(id='step', kind='commandExecution', role='activity', text='task', output='0')
        turns = [dict(id='read', status='completed', messages=[item('q'), answer]),
                 dict(id='live', status='inProgress', messages=[item('go'), command])]
        project(timeline, turns, 1, connected=True)
        first = sync.read(timeline, 'recent')
        project(timeline, turns, 2, connected=False)
        control = sync.read(timeline, 'recent', known=index(first))
        self.assertNotEqual(first['sourceVersion'], control['sourceVersion'])
        self.assertEqual(control['rows'], [])
        self.assertEqual(first['version'], control['version'])
        total = delta = 0
        previous = control
        for seq in range(CASES['command']['updates']):
            command['output'] = str(seq + 1)
            project(timeline, turns, seq + 3, connected=False)
            page = sync.read(timeline, 'recent', known=index(previous))
            full = sync.read(timeline, 'recent')
            self.assertEqual(page['index'], full['index'])
            self.assertEqual([row['kind'] for row in page['rows']], ['processPage'])
            self.assertEqual(page['rows'][0]['processCount'], 1)
            self.assertNotEqual(page['sourceVersion'], previous['sourceVersion'])
            self.assertEqual(page['deleted'], [])
            total += len(encoded(full))
            delta += len(encoded(page))
            previous = page
        self.assertLess(delta, total)
        print(f'mobile synthetic output: full={total} known={delta} bytes')

    def test_disjoint_recent_is_not_a_deletion_proof_across_restart(self):
        def turns(keys):
            return [dict(id=k, status='completed', messages=[item(k)]) for k in keys]
        old = CASES['initial']
        records = turns(old)
        timeline = Timeline()
        project(timeline, records, 1)
        held = sync.read(timeline, 'recent')
        keys = list(index(held))
        records += turns([f'new{i}' for i in range(65)])
        timeline = Timeline()
        project(timeline, records, 1)
        tail = sync.read(timeline, 'recent', limit=50, known=index(held))
        self.assertFalse(index(held).keys() & index(tail).keys())
        self.assertEqual(tail['deleted'], [])
        self.assertEqual(len(tail['index']), 20)
        missing = sync.read(timeline, 'older', before=tail['before'], limit=50)
        self.assertEqual([r['text'] for r in missing['rows'] + tail['rows']],
                         [t['id'] for t in records])
        del records[1]
        project(timeline, records, 2)
        partial = sync.read(timeline, 'range', start=keys[0], end=keys[-1], limit=1, known=index(held))
        self.assertFalse(partial['range']['complete'])
        self.assertEqual(partial['deleted'], [])
        checked = sync.read(timeline, 'range', start=keys[0], end=keys[-1], known=index(held))
        self.assertTrue(checked['range']['complete'])
        self.assertEqual(checked['deleted'], [keys[1]])

    def test_range_revision_tracks_source_even_when_tail_is_unchanged(self):
        timeline = Timeline()
        records = [dict(id=str(i), status='completed', messages=[item(str(i))]) for i in range(40)]
        project(timeline, records, 1, syncSourceRevision='before')
        key = timeline.conversation_rows[0]['key']
        old = sync.read(timeline, 'recent')
        before = sync.read(timeline, 'range', start=key, end=key, limit=1)
        self.assertEqual(before['sourceVersion'], old['sourceVersion'])
        records[0]['messages'][0]['text'] = 'edited'
        project(timeline, records, 2, syncSourceRevision='after')
        fresh = sync.read(timeline, 'recent')
        checked = sync.read(timeline, 'range', start=key, end=key, limit=1)
        self.assertEqual(fresh['version'], old['version'])
        self.assertNotEqual(checked['sourceVersion'], old['sourceVersion'])
        self.assertEqual(checked['sourceVersion'], fresh['sourceVersion'])
        self.assertEqual(checked['rows'][0]['text'], 'edited')
        project(timeline, records[1:], 3)
        self.assertEqual(sync.read(timeline, 'range', start=key, end=key)['deleted'], [])
        timeline.meta['syncSourceComplete'] = True
        removed = sync.read(timeline, 'range', start=key, end=key)
        self.assertTrue(removed['reset'])
        self.assertEqual(removed['deleted'], [key])
