import unittest
from unittest.mock import patch

from scripts.perf import report


class ColdReport(unittest.TestCase):
    def render(self, trials, retries=()):
        data = {'matepad-wifi/final-cold': trials, 'matepad-wifi/retry-cold': retries}
        with patch.object(report, 'rows', side_effect=lambda name: data.get(name, [])):
            return report.final_cold('demo')

    def trial(self, n, **updates):
        return dict({'iteration': n, 'label': 'demo', 'changed': True, 'disabled': True,
                     'confirmed': True, '候选正文可见': 120+n, '原生身份核验': 800+n}, **updates)

    def test_skip_unverified_and_separate_manual_reconnect(self):
        trials = [self.trial(i) for i in range(19)]
        trials += [self.trial(19, offline=True, 原生身份核验=90871),
                   self.trial(20, changed=None, 候选正文可见=90222)]
        retry = dict(label='demo', iteration=19, upper_ms=6234, recovered=True)
        html = self.render(trials, [retry])
        self.assertIn('首次停在离线页 1 次', html)
        self.assertIn('确认恢复 1 次', html)
        self.assertIn('6,234', html)
        self.assertNotIn('90,871', html)
        self.assertNotIn('90,222', html)
        self.assertIn('候选正文可见</td><td>20</td><td>1</td><td>120</td><td>129.50</td><td>138', html)
        self.assertIn('原生身份核验</td><td>19</td><td>2</td><td>800</td><td>809</td><td>—', html)

    def test_incomplete_recovery_cannot_inflate_count(self):
        retry = dict(label='demo', iteration=0, upper_ms=4000, recovered=True)
        with self.assertRaises(ValueError):
            self.render([self.trial(0)], [retry])
        with self.assertRaises(ValueError):
            self.render([self.trial(0, offline=True)], [retry, retry])
        for index in (False, 1):
            with self.assertRaises(ValueError):
                self.render([self.trial(index)])
        html = self.render([self.trial(0, offline=True, 候选正文可见='sensitive')])
        self.assertNotIn('sensitive', html)
        self.assertIn('未确认', html)

    def test_injected_timeout_requires_ordered_real_verification(self):
        trial = self.trial(0, 节点启动=30, 节点启动超时=1430, 节点重新建立=1433,
                           发现节点就绪=5423, 原生身份核验=5863)
        trial['label'] = 'lab35'
        with patch.object(report, 'root', create=True) as folder, patch.object(report, 'rows', return_value=[trial]):
            folder.__truediv__.return_value.read_text.side_effect = ['a'*64, 'b'*40]*2
            html = report.startup_timeout()
            self.assertIn('4,430', html)
            trial['原生身份核验'] = 1450
            self.assertIn('未核实', report.startup_timeout())

    def test_online_read_only_is_neither_offline_nor_an_editable_resume(self):
        trial = self.trial(0, readonly=True)
        launch = dict(label='demo', idle=False, readonly=True, observed_ms=5800)
        records = {'matepad-wifi/final-cold': [trial], 'matepad-wifi/launch': [launch]}
        with patch.object(report, 'rows', side_effect=lambda key: records.get(key, [])):
            html = report.final_cold('demo')
        self.assertIn('其中核对时在线只读 1 次', html)
        self.assertIn('首次停在离线页 0 次', html)
        self.assertIn('未见编辑器且未分类 0 次', html)
