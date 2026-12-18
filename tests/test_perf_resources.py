import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts.perf import gateway_resources as resources


class GatewayObservation(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.proc = Path(directory.name)
        (self.proc/'fd').mkdir()
        (self.proc/'fd/1').symlink_to('private-file')
        (self.proc/'fd/4').symlink_to('socket:[123456]')
        (self.proc/'status').write_text('Name: private-name\nThreads:\t8\nVmRSS: 1234 kB\n')
        fields = ['S'] + ['0'] * 19
        fields[11], fields[12], fields[19] = '43', '27', '100'
        (self.proc/'stat').write_text('100 (name ) with space) ' + ' '.join(fields))

    def test_counts_without_names_or_identifiers(self):
        self.assertEqual(resources.stats(self.proc), (100, 70))
        with patch.object(resources.os, 'sysconf', return_value=100):
            record = resources.snapshot(self.proc, 100)
        self.assertEqual(record, dict(threads=8, sockets=1, fds=2, rss_kib=1234, cpu_ms=700))
        self.assertNotIn('private', json.dumps(record))

    def test_exit_or_pid_reuse_is_not_a_resource_drop(self):
        with self.assertRaises(ValueError):
            resources.snapshot(self.proc, 108)
        with patch.object(resources, 'stats', side_effect=[(100, 50), (101, 0)]):
            with self.assertRaises(ValueError):
                resources.snapshot(self.proc, 100)

    def test_inconsistent_or_incomplete_window(self):
        from scripts.perf import report
        row = dict(elapsed_ms=1, cpu_ms=0, threads=7, rss_kib=100, fds=10, sockets=3)
        with patch.object(report, 'root', self.proc, create=True), patch.object(report, 'rows', return_value=[row]):
            self.assertIn('未确认结束', report.gateway_resources('test'))
            (self.proc/'gateway-resources-test.rc').write_text('0')
            self.assertIn('正常结束', report.gateway_resources('test'))
            row['sockets'] = 12
            with self.assertRaises(ValueError):
                report.gateway_resources('test')

    def test_read_only_resume_does_not_claim_editing_or_duplicate_phases(self):
        from scripts.perf import report
        data = {'matepad-wifi/resources': [dict(label='demo', same=True, iteration=0, elapsed_ms=0)],
                'matepad-wifi/smartperf': [dict(label='demo', phase='resume-0', samples=[dict(pss=100)])],
                'matepad-wifi/read-resume': [dict(label='demo', same=True, readonly=True, ticks=[[300, True, True]]),
                                              dict(label='demo', same=False, readonly=True, ticks=[[400, True, True]])]}
        with patch.object(report, 'rows', side_effect=lambda name: data.get(name, [])):
            html = report.device_resources('demo')
            self.assertIn('只读入口</td><td>1</td><td>300', html)
            self.assertNotIn('400', html)
            data['matepad-wifi/smartperf'] *= 2
            with self.assertRaises(ValueError):
                report.device_resources('demo')

    def test_journal_does_not_count_older_resumes_twice(self):
        from scripts.perf import report
        stages = [{'回前台': 0, '恢复核验通过': time} for time in range(101,109)]
        data = {'matepad-wifi/resources': [dict(label='demo', iteration=0, same=True, elapsed_ms=0)],
                'matepad-wifi/stages': [dict(label='demo', phase='resource-warm', stages=stages[:4]),
                                        dict(label='demo', phase='resource-warm', stages=stages)]}
        with patch.object(report, 'rows', side_effect=lambda name: data.get(name, [])):
            html = report.device_resources('demo')
        self.assertIn('恢复核验通过</td><td>8</td><td>101</td><td>104.50', html)
