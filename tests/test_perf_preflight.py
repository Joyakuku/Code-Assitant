import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts.perf import report


class PreflightReport(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        (root / 'matepad-wifi').mkdir()
        (root / 'hap-lab34').write_text('b' * 64)
        (root / 'revision-lab34').write_text('f' * 40)
        self.file = root / 'matepad-wifi/preflight.jsonl'
        context = patch.object(report, 'root', root, create=True)
        context.start()
        self.addCleanup(context.stop)

    def render(self, checks):
        self.file.write_text(json.dumps(dict(label='lab34', phase='S1', samples=checks)))
        matrix = {}
        html = report.device_preflight(matrix)
        return matrix['S1']['发送前只读核验'], html

    @staticmethod
    def trial(pair, arm, ms):
        return ['check', pair, arm, 1, ms, 50, 80, 4, 1, 1 if arm else 3, 10, 11, 12, 13, 1]

    def test_matched_order_and_missing(self):
        fail = self.trial(2, 0, 100)
        fail[3] = -1
        stats, html = self.render([self.trial(0, 0, 180), self.trial(0, 1, 110),
                                   self.trial(1, 1, 100), self.trial(1, 0, 200), fail])
        self.assertEqual(stats[:3], ['2 对', '190.00 / —', '105.00 / —'])
        self.assertEqual(stats[-2:], ['1 / 0', '缺 8 对'])
        self.assertIn('85.00', html)

    def test_incomplete_or_disordered_success_cannot_count(self):
        for index, value in [(1, 5), (2, 1), (6, 201), (7, 3), (8, 2), (10, 0), (12, 'fixture'), (14, 0)]:
            row = self.trial(0, 0, 200)
            row[index] = value
            with self.subTest(index=index), self.assertRaises(ValueError):
                self.render([row, self.trial(0, 1, 150)])
