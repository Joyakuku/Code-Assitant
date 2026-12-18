"""Host-only isolation, malformed samples and conservative reporting."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from stage import HERE, ROOT, overlay
sys.path.insert(0,str(ROOT))
from contracts import exercise
from media import analyze, quantiles, cadence
from results import compare, render
from tablet import parse_caps
from signed import jobs_for, parse_frames, collect
from endurance import battery, Segments, workload
from unittest.mock import patch


class StreamTest(unittest.TestCase):
    def test_probe_cadence_separates_late_input_from_decoder_queue(self):
        samples = [[0, 1000, 1000, 100], [1, 2000, 19000, 110], [3, 3000, 53000, 100]]
        result = cadence(samples, 120)
        self.assertEqual(result['pairs'], 1)
        self.assertEqual(result['inputGapMs'], [17]*3)
        self.assertEqual(result['outputGapMs'], [18]*3)
        self.assertEqual(result['lastInputOffsetMs'], 25)
        self.assertEqual(result['lastOutputOffsetMs'], 28)
        self.assertIsNone(cadence([], 120))
        with self.assertRaises(ValueError):
            cadence(samples + samples[-1:], 120)

    def test_no_real_project(self):
        with self.assertRaises(ValueError):
            overlay(ROOT/'mobile/harmony')

    def test_host_contracts(self):
        with tempfile.TemporaryDirectory() as d:
            result=exercise(d)
        self.assertEqual(len(set(result['denied'])),15)
        self.assertGreater(result['pngBytes'],1000)

    def test_caps(self):
        data='\n'.join(f'C,{codec},{size},1,1,7' for codec in range(3) for size in range(4))
        self.assertEqual(parse_caps(data)[0]['rates'],[30,60,90])
        for sample in [data+'\nC,0,1,1,1,1',data[:-1]+'16',data.replace('1,1,7','0,1,7'),'',data+'\nextra']:
            with self.assertRaises(ValueError):
                parse_caps(sample)

    def test_frame_loss_not_hidden(self):
        raw=dict(Warm=1,Times=[99999,1000,0,0,0],Stats=[0]*6,Recovered=0,Elapsed=1000000,Errors=0)
        summary=analyze(raw,4,1)
        self.assertEqual(summary['missed'],3)
        self.assertEqual(summary['ms'],[1,1,1])
        self.assertEqual(summary['stalls'],1)
        self.assertEqual(quantiles([]),[None,None,None])
        with self.assertRaises(ValueError):
            analyze(raw,5,1)

    def test_incomplete_or_mismatched(self):
        samples=[dict(level=2,source='src',bytes=1100,rate=0,protocol=p,profile=3,seq=i,seconds=60,warm=10,
                      summary=dict(errors=0,ms=[10,100 if p=='https' else 60,160],stalls=0,missed=0))
                 for i in range(3) for p in ['udp','https']]
        self.assertEqual(compare(samples)[0][2:4],[40,None])
        self.assertFalse(compare(samples[:-1]))
        for key,value in [('source','another'),('seconds',2),('warm',0),('failure','TimeoutExpired'),('bytes',900)]:
            self.assertFalse(compare([dict(samples[0],**{key:value})]+samples[1:]))
        samples[1]['summary']['errors']=1
        self.assertFalse(compare(samples))

    def test_report_no_device_claim(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            render(root,dict(status='no-single-hdc-target'))
            doc=json.loads((root/'state.json').read_text())
            self.assertEqual(len(doc['coverage']),32)
            self.assertEqual(doc['coverage']['E17'],'未验证')
            self.assertEqual(doc['comparison'],[])

    def test_signed_samples(self):
        jobs=jobs_for([2])
        self.assertEqual(len(jobs),4)
        raw=''.join(f'F,{i},2400,{i*33333+2400},650;' for i in range(30))+'R,0'
        result=parse_frames(raw,jobs[1],1,'src')
        self.assertTrue(result['complete'])
        self.assertEqual(result['submitMs'],[0.65]*3)
        self.assertEqual(result['ms'],[2.4]*3)
        self.assertFalse(parse_frames(raw.replace('F,1,','F,0,'),jobs[1],1,'src')['complete'])
        self.assertFalse(parse_frames('R,17',jobs[1],1,'src')['complete'])
        for sample in ['R,999','F,0,21,1,0;R,0','F,30,1,21,1;R,0','unexpected']:
            with self.assertRaises(ValueError):
                parse_frames(sample,jobs[1],1,'src')

    def test_interrupt_before_session_creation(self):
        import budget
        with patch.object(budget,'deadline',None), patch('budget.os.fork',return_value=81), \
             patch('budget.time.monotonic',return_value=100), \
             patch('budget.os.killpg',side_effect=ProcessLookupError), \
             patch('budget.os.kill') as terminate, patch('budget.os.waitpid') as reap:
            self.assertEqual(budget.supervise(lambda: self.fail('unexpected work'),100),124)
            terminate.assert_called_once_with(81,budget.signal.SIGKILL)
            reap.assert_called_once_with(81,0)

    def test_deadline(self):
        import budget
        from types import SimpleNamespace
        args=SimpleNamespace(full=False, mode='host', profile=None, sweep=True)
        self.assertGreater(budget.estimate(args),180)
        args.mode='tablet'
        args.level=7
        args.signed_hap=True
        args.seconds=30
        self.assertGreater(budget.estimate(args)+budget.RESERVE,180)
        with patch.object(budget,'deadline',180), patch('budget.time.monotonic',return_value=100):
            self.assertEqual(budget.device_end(lambda *_:'1000.20 0',5),'1054200')
            with self.assertRaises(RuntimeError): budget.require(55)
        self.assertEqual(jobs_for([7])[0][2:4],[2,120])

    @patch('budget.deadline',float('inf'))
    @patch('signed.time.sleep')
    def test_signed_collector(self,_sleep):
        class Fake:
            def hdc(self,*args):
                return '\n'.join('M/synthetic/'+line for line in self.lines)
        fake=Fake()
        caps=';'.join(f'C,{c},{s},1,1,7' for c in range(3) for s in range(4))
        fake.lines=['caps/'+caps,'canvas/15','row/0/1/2/,17','row/0/0/2/R','done']
        with tempfile.TemporaryDirectory() as d:
            def run():
                state=dict(runs=[],skipped=[])
                collect(fake,Path(d),state,jobs_for([2])[:1],'synthetic',1,{'clip20.bin':{'sha256':'src'}})
                return state
            state=run()
            self.assertTrue(state['png'])
            self.assertEqual(state['runs'][0]['result'],17)
            fake.lines.pop(2)
            with self.assertRaises(RuntimeError):
                run()
            fake.lines.append('row/0/0/2/F')
            with self.assertRaises(ValueError):
                run()

    def test_endurance(self):
        jobs=workload([3],1800)
        self.assertEqual(jobs[-1],[3,1,1,60,1,1800])
        self.assertEqual([(j[0],j[1]) for j in jobs[:-1]],[(level,c) for level in (4,5,6) for c in (0,1)])
        self.assertTrue(all(j[4:]==[1,5] for j in jobs[:-1]))
        self.assertEqual(workload([3],30),jobs_for([3]))
        with tempfile.TemporaryDirectory() as d:
            capture=Segments(Path(d),jobs)
            self.assertTrue(capture.feed('live/6/F,0,2,5,1;F,1,4,6,1;'))
            self.assertFalse(capture.feed('live/6/F,0,2,5,1;'))
            self.assertEqual(capture.finish(),'F,0,2,5,1;F,1,4,6,1;')
            self.assertEqual(len((Path(d)/'frames.jsonl').read_text().splitlines()),2)
            for bad in ('live/0/F,1,0,1,1;','live/6/F,108000,0,1,1;','live/6/F,0,0,5,1;',
                        'live/6/F,2,9,6,1;','live/6/F,2,4,6,1','live/6/unknown;'):
                with self.assertRaises(ValueError):
                    capture.feed(bad)

    def test_power_observations(self):
        row=battery('temperature: 232 \nvoltage: 4000000\nnowCurrent: 500\nchargingStatus: 1\nserial: 123')
        self.assertEqual(row['batteryC'],23.2)
        self.assertEqual(row['batteryW'],-2)
        self.assertNotIn('serial',row)
        self.assertNotIn('batteryW',battery('voltage: 4000\nnowCurrent: 100'))

    def test_kept_report(self):
        with tempfile.TemporaryDirectory() as d:
            folder=Path(d)
            state=dict(status='partial')
            device=dict(restore='kept',png=True,canvasMask=15,telemetry=[dict(seconds=0,batteryC=26)],
                        runs=[dict(parse_frames('R,16',[3,1,1,60,1],1800,'src'),seconds=1800,passed=False)])
            (folder/'device.json').write_text(json.dumps(device))
            render(folder,state)
            self.assertEqual(state['failedGroups'],1)
            self.assertIn('已保留测试版',(folder/'report.html').read_text())
            self.assertIn('未通过',state['coverage']['E20'])

    def test_interrupted_measurement(self):
        with tempfile.TemporaryDirectory() as d:
            folder=Path(d)
            state=dict(status='partial',options=dict(signed_hap=True,seconds=1800))
            path=folder/'frames.jsonl'
            original='[0,10,100,2]\n[1,10,16670,2]\n[3,20,500000,3]\n'
            path.write_text(original)
            render(folder,state)
            x=state['partialEndurance']
            self.assertEqual((x['observed'],x['internal'],x['after']),(3,1,107996))
            self.assertEqual((x['stalls'],x['maxGapMs']),(0,16.57))
            self.assertNotIn('outputFps',x)
            self.assertIn('未完成验收',state['coverage']['E20'])
            self.assertIn('1 · 部分',(folder/'report.html').read_text())
            self.assertEqual(path.read_text(),original)
            self.assertEqual(state['status'],'partial')

    def test_same_run_tail(self):
        with tempfile.TemporaryDirectory() as d:
            folder=Path(d)
            state=dict(status='partial',options=dict(signed_hap=True,seconds=1800))
            (folder/'frames.jsonl').write_text('[0,10,100,2]\n')
            tail=folder/'recovered.json'
            for result in (0,16):
                tail.write_text(json.dumps(dict(done=True,result=result,samples=[[107999,4,1801000000,1]])))
                render(folder,state)
                x=state['partialEndurance']
                self.assertEqual('outputFps' in x,result==0)
                self.assertEqual(x['internal'],107998)
                self.assertEqual(x['stalls'],0)
                self.assertNotIn('passed',x)
                self.assertEqual(state['status'],'partial')
                if not result:
                    self.assertAlmostEqual(x['outputFps'],59.9667)

    def test_bad_saved_samples(self):
        with tempfile.TemporaryDirectory() as d:
            folder=Path(d)
            state=dict(status='partial',options=dict(signed_hap=True,seconds=1800))
            for invalid in ['[0,1,20,3]','[1,1,9,0]','[108000,2,20,3]','[1,21,20,0]',
                            '[1,true,10,0]','[1,-1,15,0]','[1,1,20',' '*110+'[1,1,20,3]']:
                (folder/'frames.jsonl').write_text('[0,1,10,0]\n'+invalid)
                render(folder,state)
                self.assertIn('error',state['partialEndurance'])
                self.assertIn('未计算指标',(folder/'report.html').read_text())

    def test_reject_mixed_modes(self):
        for argv in [['build','--keep-installed'],['host','--keep-installed'],
                     ['tablet','--device','--idle-confirmed','--keep-installed'],
                     ['tablet','--device','--idle-confirmed','--signed-hap','--level','4','--seconds','1800'],
                     ['host','--device'],['tablet'],['tablet','--device'],['check','--sweep'],['build','--signed-hap'],['tablet','--device','--idle-confirmed','--signed-hap','--seconds','1800']]:
            self.assertEqual(subprocess.run([sys.executable,'-B',HERE/'run.py',*argv],
                             capture_output=True).returncode,2)


if __name__=='__main__':
    unittest.main()
