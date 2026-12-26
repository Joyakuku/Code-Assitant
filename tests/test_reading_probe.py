import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts.perf import reading_probe as probe


class ReadingProbeTests(unittest.TestCase):
    def assert_private_report(self, path):
        if os.name != 'nt':
            self.assertEqual(path.stat().st_mode & 0o077, 0)
            return
        # Windows reports synthetic POSIX bits. Check the actual file ACL,
        # including access inherited from the report directory created with
        # mode 0700. The only additional principals are OWNER RIGHTS, SYSTEM
        # and the local Administrators group. Do not print user identifiers.
        powershell = Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe'
        check = """
$ErrorActionPreference = 'Stop'
$acl = [IO.File]::GetAccessControl($env:READING_PROBE_TEST_REPORT)
$sid = [Security.Principal.SecurityIdentifier]
$user = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
if ($acl.GetOwner($sid).Value -ne $user) { exit 2 }
$ownerRead = $false
foreach ($rule in $acl.GetAccessRules($true, $true, $sid)) {
    if ($rule.AccessControlType -ne 'Allow') { continue }
    $principal = $rule.IdentityReference.Value
    if ($principal -in @($user, 'S-1-3-4')) {
        if ($rule.FileSystemRights -band [Security.AccessControl.FileSystemRights]::ReadData) { $ownerRead = $true }
    } elseif ($principal -notin @('S-1-5-18', 'S-1-5-32-544')) { exit 3 }
}
if (-not $ownerRead) { exit 4 }
"""
        result = subprocess.run([powershell, '-NoProfile', '-NonInteractive', '-Command', check],
                                env={**os.environ, 'READING_PROBE_TEST_REPORT': str(path)},
                                timeout=10, capture_output=True)
        self.assertEqual(result.returncode, 0, 'reading report requires a private Windows ACL')

    def test_fixed_fields_reset_and_private_report(self):
        rows = probe.parse([
            'ReadingProbe RL1,90,0,5,1,0,0,0',
            'ReadingProbe RL1,100,0,1,0,0,0,0',
            'ReadingProbe RL1,101,1,2,0,0,0,0',
            'Other RL1,101,0,6,0,0,0,0',
            'ReadingProbe RL1,102,1,99,1,2,3,4',
            'ReadingProbe RL1,103,1,7,9,2,3,4 secret',
            'ReadingProbe RL1,104,1,12,4,-9,120,488',
            'ReadingProbe RL1,105,1,13,8,0,4,0',
            'ReadingProbe RL1,106,1,23,8,200,200,0',
            'ReadingProbe RL1,107,1,6,1,0,0,0',
        ])
        self.assertEqual([r[2] for r in rows], [1, 2, 12, 13, 23, 6])
        report = probe.summarize(rows)
        self.assertEqual(report['opens'], [{'visibleMs': 4}])
        self.assertEqual((report['mounts'], report['unmounts'], report['process']), (0, 1, 1))
        html = probe.render(rows)
        self.assertIn("default-src 'none'", html)
        self.assertIn('顶部 -9', html)
        for value in ('secret', 'http:', 'https:', '<script', 'RL1,'):
            self.assertNotIn(value, html)

    def test_overlap_preserves_same_ms_events_and_limits_report(self):
        a, b = (90, 1, 12, 3, 4, 5, 6), (90, 1, 5, 0, 0, 0, 0)
        self.assertEqual(probe.merge([a, a], [a, a, a, b]), [a, a, a, b])
        reset = (100, 0, 1, 0, 0, 0, 0)
        self.assertEqual(probe.merge([a], [reset]), [reset])
        self.assertEqual(len(probe.merge([], [a] * 4400)), 4000)

    @patch.object(probe.subprocess, 'check_output')
    def test_hdc_reads_only_one_app_pid_and_tag_and_rejects_a_restart(self, run):
        bundle = json.loads((probe.ROOT/'mobile/harmony/AppScope/app.json5').read_text())['app']['bundleName']
        ps = f'123 {bundle}'.encode()
        run.side_effect = [ps, b'ReadingProbe RL1,103,1,7,9,2,3,4', ps]
        self.assertEqual(len(probe.collect('device')), 1)
        self.assertEqual(run.call_args_list[1].args[0], [
            'hdc', '-t', 'device', 'shell', 'hilog', '-t', 'app', '-P', '123', '-T', 'ReadingProbe', '-x'])
        run.side_effect = [ps, b'', f'456 {bundle}'.encode()]
        with self.assertRaises(ValueError):
            probe.collect('device')
        for target, seconds in [('', 0), ('a b', 0), ('device', 181), ('device', -1)]:
            with self.assertRaises(ValueError):
                probe.collect(target, seconds)
        self.assertEqual(run.call_count, 6)

    def test_diagnose_separates_initial_load_key_churn_and_nested_readers(self):
        rows = [
            (100, 0, 5, 1, 0, 0, 0), (101, 0, 7, 0, 40, 40, -1),
            (110, 1, 2, 0, 0, 0, 0), (120, 1, 18, 27, 0, 1, 0),
            (121, 1, 7, 40, 39, 27, 1), (122, 1, 23, 30, 200, 400, 0),
            (123, 1, 9, 41, 48, 204, 1), (130, 1, 9, 41, 204, 48, 1),
            (138, 1, 9, 42, 48, 369, 1), (140, 1, 6, 39, 0, 0, 0),
            (141, 1, 5, 0, 1, 0, 0), (142, 1, 9, 42, 369, 48, 0),
            (149, 1, 7, 39, 40, 40, -1), (150, 1, 17, 42, 1, 0, 12),
            (170, 2, 2, 0, 0, 0, 0), (171, 2, 18, 1, 0, 1, 0),
        ]
        cold, first, other = probe.diagnose(rows)
        self.assertEqual((cold['run'], cold['resets'], cold['peakChanged']), (0, 0, None))
        self.assertEqual(first['peakNewKeys'], {'atMs': 20, 'count': 27})
        self.assertEqual(first['peakChanged'], {'atMs': 21, 'count': 27})
        self.assertEqual(first['heightReturns'], [{'atMs': 30, 'cell': 41, 'from': 48, 'via': 204}])
        self.assertEqual((first['process'], first['detailRequests'], first['resets']), (1, 1, 1))
        self.assertEqual(other['peakNewKeys'], {'atMs': 71, 'count': 1})
        self.assertIsNone(other['peakChanged'])
        self.assertEqual(probe.diagnose([]), [])

    def test_anchors_frames_and_manual_toggles_do_not_count_as_network_or_automatic_resize(self):
        rows = probe.parse([
            'ReadingProbe RL1,100,1,9,33,48,384,1',
            'ReadingProbe RL1,101,1,28,33,0,1,1',
            'ReadingProbe RL1,102,1,9,33,384,48,1',
            'ReadingProbe RL1,110,1,12,50,-10,96,4018',
            'ReadingProbe RL1,111,1,29,33,1,0,1',
            'ReadingProbe RL1,112,1,19,50,49,33,1',
            'ReadingProbe RL1,126,1,12,50,87,48,4018',
            'ReadingProbe RL1,127,1,29,34,1,0,0',
            'ReadingProbe RL1,300,1,12,50,-10,96,4018',
            'ReadingProbe RL1,320,1,12,50,10,48,4030',
        ])
        diag, = probe.diagnose(rows)
        self.assertEqual(diag['frameChanges'], [dict(atMs=26, index=50, offset=4018,
                                                     before=[-10, 96], after=[87, 48])])
        self.assertEqual(diag['toggles'], [dict(atMs=1, cell=33, opened=0, subgroup=1, following=1)])
        self.assertEqual(diag['anchorShifts'], [dict(atMs=12, oldIndex=50, newIndex=49, cell=33, following=1)])
        self.assertEqual(diag['heightReturns'], [])
        self.assertEqual(probe.summarize(rows)['reads'], 0)
        self.assertIn('帧归属', probe.render(rows))
        self.assertNotIn('<tr class="net">', probe.render(rows))

    def test_pair_visible_geometry_across_index_shifts_without_mistaking_a_new_slot_for_the_old_cell(self):
        rows = [
            (100,1,12,33,-42,60,2249), (100,1,29,34,1,0,0),
            (500,1,19,33,32,34,1), (501,1,7,44,43,0,1),
            (503,1,12,33,18,68,2249), (503,1,29,35,1,0,0),  # stale index
            (510,1,12,32,-42,60,2234), (511,1,29,34,1,0,0),
            (700,1,19,32,-1,34,1), (701,1,7,43,43,1,1),
            (702,1,12,32,0,0,2234), (702,1,29,50,1,0,0),   # before measurement
            (714,1,12,32,-30,48,2223), (714,1,29,50,1,0,0),
        ]
        summary, = probe.diagnose(rows)
        moved, replaced = summary['anchorSamples']
        self.assertEqual((moved['sameCell'], moved['topDelta'], moved['edgeDelta'], moved['gapMs']), (True, 0, 0, 410))
        self.assertEqual((replaced['sameCell'], replaced['topDelta'], replaced['edgeDelta']), (False, 12, 0))
        # Missing frame ownership, another update, navigation, a gesture,
        # keyboard, or a question transition all preclude this comparison.
        for breaker in [(505,1,7,43,43,0,0), (505,1,6,0,0,0,0), (505,1,11,757,712,0,0),
                        (505,1,29,34,1,1,0), (505,1,28,34,0,1,1)]:
            with self.subTest(breaker=breaker):
                result, = probe.diagnose(rows[:6]+[breaker]+rows[6:8])
                self.assertEqual(result['anchorSamples'], [])
        for pair in [rows[:1]+rows[2:8], rows[:7]+[(511,1,29,34,1,0,1)], rows[:7]+[(511,1,29,34,0,0,0)]]:
            result, = probe.diagnose(pair)
            self.assertEqual(result['anchorSamples'], [])

    def test_older_padding_can_displace_an_anchor_without_a_reload_or_a_height_change(self):
        rows = probe.parse([
            'ReadingProbe RL1,110,1,31,40,13,0,1',
            'ReadingProbe RL1,112,1,18,29,0,1,0',
            'ReadingProbe RL1,113,1,19,28,-1,31,1',
            'ReadingProbe RL1,114,1,7,40,40,29,0',
            'ReadingProbe RL1,130,1,31,40,13,29,1',
            'ReadingProbe RL1,132,1,7,40,40,0,0',
            'ReadingProbe RL1,133,1,31,40,13,turn-id,1',
        ])
        diag, = probe.diagnose(rows)
        self.assertEqual(diag['resets'], 0)
        self.assertEqual(diag['anchorShifts'][0]['newIndex'], -1)
        self.assertEqual([p['skipped'] for p in diag['partialWindows']], [0, 29])
        self.assertIn('活动轮缺口', probe.render(rows))
        self.assertNotIn('turn-id', probe.render(rows))

    def test_reconnection_can_resize_the_viewport_without_replacing_any_row(self):
        rows = probe.parse([
            'ReadingProbe RL1,100,1,30,3,39,1,0',
            'ReadingProbe RL1,101,1,11,757,712,0,0',
            'ReadingProbe RL1,200,1,30,3,39,1,0',
            'ReadingProbe RL1,320,1,7,39,39,0,2',
            'ReadingProbe RL1,340,1,11,712,757,0,0',
            'ReadingProbe RL1,350,1,6,39,0,0,0',
            'ReadingProbe RL1,351,1,11,757,712,0,0',
        ])
        diag, = probe.diagnose(rows)
        self.assertEqual([v['result'] for v in diag['validations']], [3, 3])
        self.assertEqual(diag['viewportReturns'], [dict(atMs=240, startMs=1, height=757, via=712)])
        self.assertEqual(probe.summarize(rows)['reads'], 0)
        self.assertEqual(diag['heightReturns'], [])

    def test_cli_diagnostics_are_opt_in_and_share_the_private_timeline(self):
        rows = [(350, 2, 2, 0, 0, 0, 0), (362, 2, 18, 4, 0, 0, 0)]
        with tempfile.TemporaryDirectory() as root, patch.object(probe, 'ROOT', Path(root)), \
                patch.object(probe, 'collect', return_value=rows) as read:
            for flags in ([], ['--diagnose']):
                args = ['reading_probe.py', '--target', 'private-device', *flags]
                with patch('sys.argv', args), patch('sys.stdout', new_callable=io.StringIO) as output:
                    probe.main()
                read.assert_called_with('private-device', 0)
                summary, filename = output.getvalue().splitlines()
                report = json.loads(summary)
                if flags:
                    self.assertEqual(report.pop('diagnostics')[0]['peakNewKeys'], {'atMs': 12, 'count': 4})
                self.assertEqual(report, probe.summarize(rows))
                html = Path(filename).read_text(encoding='utf-8')
                self.assertIn('+12</td>', html)
                self.assertNotIn('private-device', summary + html)
                self.assert_private_report(Path(filename))
