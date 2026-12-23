"""Validate recovery evidence without a connected device."""
import unittest
from unittest.mock import patch
import run


class Samples(unittest.TestCase):
    def cycle(self, after, live=False, pids=None):
        before = ['state 0 1 0', 'link 1 identity 144' if live else 'ready']
        with (patch.object(run, 'verify'), patch.object(run, 'read', return_value=before),
              patch.object(run, 'wait_for', return_value=after),
              patch.object(run, 'shell', side_effect=['isfrozen', '', 'false', 'true', 'true']),
              patch.object(run, 'pid', side_effect=pids or ['23'] * 5),
              patch.object(run, 'top', side_effect=[True, False, False, False, True]),
              patch.object(run, 'start'), patch.object(run.time, 'sleep')):
            return run.cycle(180, live)

    def test_mixed_samples(self):
        result = self.cycle(['state 1 2 179600', 'ready', 'frame 1 3456 1 1', 'checked 1 121 1'])
        self.assertEqual(result['samples'], [[3,'false'],[90,'true'],[180,'true']])

    def test_lost_draft(self):
        with self.assertRaisesRegex(SystemExit, 'draft'):
            self.cycle(['state 1 2 179600', 'ready', 'frame 1 3456 1 0', 'checked 1 121 1'])

    def test_interrupted(self):
        with self.assertRaisesRegex(SystemExit, 'recycled'):
            self.cycle([], pids=['23', '92'])

    def test_extra_background(self):
        with self.assertRaisesRegex(SystemExit, 'Lifecycle'):
            self.cycle(['state 2 3 179600', 'ready', 'frame 1 3456 1 1', 'checked 1 121 1'])

    def test_no_park(self):
        with self.assertRaisesRegex(SystemExit, 'park'):
            self.cycle(['state 1 2 179600', 'link 1 identity 144', 'link 3 identity 234'], True)

    def test_rebuilt_connection(self):
        result = self.cycle(['state 1 2 179600', 'link 1 identity 144', 'park 2',
                             'link 3 begin 0', 'link 3 wake 1', 'link 3 rebuild 20',
                             'link 3 https 203', 'link 3 identity 234'], True)
        self.assertIn('link 3 rebuild 20', result['events'])


class TrialEvidence(unittest.TestCase):
    def setUp(self):
        self.rows = ['handoff 2 retain', 'granted 2', 'tasks 2', 'stream 2 20 1 174000 179800',
                     'link 5 begin 0', 'link 5 grantedReturn 2', 'link 5 probe 3',
                     'link 5 retained 42', 'link 5 https 43', 'link 5 identity 81']

    def test_retained(self):
        run.trial_evidence(self.rows, 2, 'retain', 180)

    def test_fallback(self):
        self.rows[7:8] = ['link 5 fallback 100', 'link 5 park 101', 'link 5 wake 104']
        run.trial_evidence(self.rows, 2, 'retain', 180)

    def test_stale(self):
        self.rows[3] = 'stream 2 4 1 20000 179800'
        with self.assertRaisesRegex(SystemExit, 'Stale'):
            run.trial_evidence(self.rows, 2, 'retain', 180)

    def test_grant(self):
        self.rows[5] = 'link 5 lostReturn 2'
        with self.assertRaisesRegex(SystemExit, 'handoff'):
            run.trial_evidence(self.rows, 2, 'retain', 180)

    def test_no_background_read(self):
        self.rows.remove('tasks 2')
        with self.assertRaisesRegex(SystemExit, 'task'):
            run.trial_evidence(self.rows, 2, 'retain', 180)

    def test_control(self):
        self.rows[0] = 'handoff 2 park'
        self.rows[6:8] = ['link 5 park 5', 'link 5 wake 6', 'link 5 reuse 40']
        run.trial_evidence(self.rows, 2, 'park', 180)


if __name__ == '__main__':
    unittest.main()
