"""Synthetic journals only. No live gateway or local environment needed."""
from pathlib import Path
import runpy
import unittest


trace = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'scripts/perf/trace.py'))
analyze = trace['analyze']
attribute_windows = trace['attribute_windows']
OP = 'a' * 16


def sample(n, start=100, duration=20, gateway=1105000):
    return (f'GET body 200 12 B {duration} ms id={n:016x} at={start} op={OP} conn={"b"*16},{n}'
            f' rcp_ms=-1,0,0,1,20 gw_us={gateway},1000,1000 B=20,12')


class NetworkJournalTests(unittest.TestCase):
    def test_overlap_and_clock_bounds_are_per_operation(self):
        data = analyze(['网络诊断 · 详细', f'OP main begin op={OP} at=95', sample(1), sample(2, 110, 10, 1114000),
                        f'OP main unknown op={OP} at=135', 'GET body 503 0 B 1 ms id=ffffffffffffffff at=123'])
        op = data['operations'][OP]
        self.assertEqual(data['handler_connections'], 1)
        self.assertEqual(data['repeated_handler_samples'], 1)
        self.assertEqual(op['request_union_ms'], 20)
        self.assertEqual(op['received_bytes'], 24)
        self.assertEqual(op['offset_us'], [995000, 1005000])
        self.assertEqual(op['relative_ms'][-1], ['unknown', 40])
        self.assertEqual(data['operations']['unassigned']['missing_gateway_samples'], 1)

    def test_no_clock_fit_for_incompatible_or_long_windows(self):
        for extra, expected in [(sample(2, 100, 20, 1150000), 'inconsistent'),
                                (sample(2, 100, 11000), 'split-long-window')]:
            op = analyze([sample(1), extra])['operations'][OP]
            self.assertEqual(op['clock'], expected)
            self.assertNotIn('offset_us', op)
        with self.assertRaises(ValueError):
            analyze([sample(1, duration=1).replace(',1000,1000', ',5000,5000')])

    def test_never_echo_paths_or_unknown_fields_and_reject_duplicate_ids(self):
        data = analyze([sample(1), sample(2) + ' secret', 'GET /secret', f'OP main secret op={OP} at=1'])
        self.assertEqual(data['ignored_lines'], 3)
        self.assertNotIn('secret', str(data))
        for lines in [[sample(1)]*2, [sample(1)]*98, [f'OP main begin op={OP} at=1']*2]:
            with self.assertRaises(ValueError):
                analyze(lines)

    def test_receive_peaks_include_open_events_and_count_completed_requests_only_once(self):
        first, live = '0'*15+'1', 'b'*16
        data = analyze([sample(1), 'RX1 4', f'RX 50 body:{first}=12 updates:{live}=999988',
                        f'RX 1050 updates:{live}=1500000', 'RX 2050', f'RX 3050 updates:{live}=1400000'])
        stats = data['rcp_receive']
        self.assertEqual(stats['peak_Bps'], 1500000)
        self.assertEqual(stats['peak_start_ms'], [1050])
        self.assertEqual(stats['longest_at_least_1_MBps_s'], 2)
        self.assertEqual(stats['received_bytes'], 3900000)
        self.assertEqual(stats['by_route'], {'body': 12, 'updates': 3899988})
        parts = stats['windows'][0]['sources']
        self.assertEqual(parts[0]['operation'], OP)
        self.assertNotIn('operation', parts[1])
        self.assertEqual(data['operations'][OP]['received_bytes'], 12)
        overflow = 'RX 0' + ''.join(f' auth:{n:016x}=1' for n in range(8)) + ' overflow=15'
        self.assertEqual(analyze(['RX1 1', overflow])['rcp_receive']['received_bytes'], 23)

    def test_reject_incomplete_inconsistent_and_unbounded_receive_exports(self):
        token = '0'*15+'1'
        for lines in [['RX1 1'], ['RX1 2', 'RX 0', 'RX 2000'], ['RX1 1', 'RX 0 overflow=3'],
                      ['RX1 1', 'RX 0 /private=1'], ['RX1 1', f'RX 0 body:{token}=13'],
                      ['RX1 1', f'RX 0 asset:{token}=5'], ['RX1 1', f'RX 250 body:{token}=1'],
                      ['RX1 1', f'RX 0 body:{token}=1 body:{token}=2'], ['网络诊断 · 详细']]:
            with self.assertRaises(ValueError):
                analyze([sample(1), *lines])

    def test_peak_attribution_requires_unique_window_without_double_counting(self):
        full = ''.join(f' auth:{n:016x}=1' for n in range(10,18))
        direct = ' body:0000000000000001=5'
        run = analyze([sample(1, 980, 40), 'RX1 2', 'RX 0'+direct, 'RX 1000'+full+' overflow=9'])
        left, right = attribute_windows(run)
        self.assertEqual(left['routes'], {'body':5})
        self.assertEqual(right['routes'], {'body':7,'auth':8})
        self.assertEqual((right['classified'],right['unknown']), (7,2))
        self.assertEqual(run['rcp_receive']['by_route']['overflow'],9)
        for start, duration in [(980,40),(0,2000)]:
            run = analyze([sample(1,start,duration),'RX1 2','RX 0'+full+' overflow=13','RX 1000'+full+' overflow=14'])
            self.assertEqual([r['unknown'] for r in attribute_windows(run)], [13,14])
        run = analyze([sample(1,100,20),'RX1 1','RX 0'+full+' overflow=11'])
        with self.assertRaises(ValueError):
            attribute_windows(run)
