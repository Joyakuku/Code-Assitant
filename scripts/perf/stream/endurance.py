"""Bounded incremental capture of numeric HAP observations, never raw logs."""
import json
import re
import time
from media import LEVELS


def jobs_for(levels):
    return [[i,c,[1280,1920,2560,3840].index(w),fps,s] for i in levels
            for w,_,fps,_ in [LEVELS[i-1]] for c in [0,1] for s in [0,1]]


def workload(levels,seconds):
    if seconds != 1800:
        return jobs_for(levels)
    # A single unbroken HEVC surface session. The short load checks run first.
    return [job+[5] for job in jobs_for([4,5,6]) if job[4]]+[[3,1,1,60,1,1800]]


def battery(text):
    fields={}
    for key in ('capacity','temperature','voltage','nowCurrent','chargingStatus'):
        match=re.search(r'(?m)^\s*'+key+r':\s*(-?\d{1,9})\s*$',text)
        if match:
            fields[key]=int(match[1])
    if 'temperature' in fields:
        fields['batteryC']=fields['temperature']/10
    if 2500000<fields.get('voltage',0)<5500000 and abs(fields.get('nowCurrent',100000))<15000:
        fields['batteryW']=round(-fields['voltage']*fields['nowCurrent']/1e9,3)
    return fields


def metrics(device):
    sample=battery(device.hdc('battery','shell','hidumper','-s','BatteryService','-a','-i'))
    pid=device.hdc('process','shell','pidof',device.bundle)
    if re.fullmatch('[0-9]{1,9}',pid):
        data=device.hdc('memory','shell','hidumper','--mem',pid)
        match=re.search(r'(?m)^\s*Total\s+(\d{1,10})\s',data)
        if match:
            sample['pssKiB']=int(match[1])
    return sample


class Segments:
    def __init__(self,folder,jobs):
        self.folder=folder
        self.jobs=jobs
        self.rows={}
        self.start=None
        self.next_sample=0

    def feed(self,line):
        match=re.fullmatch(r'live/(\d{1,2})/([0-9F,;]{1,800})',line)
        if not match or not match[2].endswith(';'):
            raise ValueError('bad-segment')
        j=int(match[1])
        if j>=len(self.jobs) or len(self.jobs[j])!=6 or self.jobs[j][5]<=30:
            raise ValueError('bad-segment-index')
        new=[]
        for frame in match[2][:-1].split(';'):
            if not re.fullmatch(r'F(,[0-9]{1,11}){4}',frame):
                raise ValueError('bad-live-frame')
            sample=list(map(int,frame[2:].split(',')))
            idx=sample[0]
            if idx>=self.jobs[j][3]*self.jobs[j][5] or sample[1]>sample[2]:
                raise ValueError('out-of-range')
            if idx in self.rows:
                if self.rows[idx]!=frame:
                    raise ValueError('conflicting-frame')
                continue
            self.rows[idx]=frame
            new.append(sample)
        if new:
            if self.start is None:
                self.start=time.monotonic()-new[-1][2]/1e6
            with (self.folder/'frames.jsonl').open('a') as out:
                for sample in new:
                    out.write(json.dumps(sample)+'\n')
        return bool(new)

    def sample(self,device,state):
        if self.start is None:
            return
        state['framesReceived']=len(self.rows)
        elapsed=round(time.monotonic()-self.start,2)
        if elapsed>=self.next_sample:
            from build import Failure
            try:
                sample=metrics(device)
            except (Failure,OSError,RuntimeError):
                sample={}
            state.setdefault('telemetry',[]).append(dict(seconds=elapsed,**sample))
            self.next_sample=elapsed+29

    def finish(self):
        return ''.join(self.rows[i]+';' for i in sorted(self.rows))


def interrupted(folder):
    """Report only observed frames, allowing a separate same-run log tail."""
    from media import quantiles
    total=60*1800
    frames=[]
    def add(row):
        if (not isinstance(row,list) or len(row)!=4 or
                any(type(x) is not int or not 0<=x<10**11 for x in row) or
                row[0]>=total or row[1]>row[2] or
                (frames and (row[0]<=frames[-1][0] or row[2]<frames[-1][2]))):
            raise ValueError('invalid-saved-frame')
        frames.append(row)

    with (folder/'frames.jsonl').open('rb') as src:
        while line:=src.readline(96):
            if len(line)>=96:
                raise ValueError('oversized-frame')
            add(json.loads(line))
    tail=folder/'recovered.json'
    result=None
    if tail.exists():
        if tail.stat().st_size>total*96:
            raise ValueError('oversized-tail')
        extra=json.loads(tail.read_bytes())
        result=extra['result']
        if (extra['done'] is not True or type(result) is not int or not 0<=result<=99
                or not isinstance(extra['samples'],list)):
            raise ValueError('invalid-tail')
        for row in extra['samples']:
            add(row)
    if not frames:
        raise ValueError('empty-frame-log')
    gaps=[]
    spans=[]
    start=0
    for i in range(1,len(frames)+1):
        if i<len(frames) and frames[i][0]==frames[i-1][0]+1:
            gaps.append(frames[i][2]-frames[i-1][2])
            continue
        first,last=frames[start],frames[i-1]
        duration=last[2]-(first[2] if first[0] else 0)
        count=i-start-int(first[0]!=0)
        spans.append([first[0],last[0],i-start,first[2]/1e6,last[2]/1e6,
                      round(count*1e6/duration,4) if duration and count else None])
        start=i
    # Native result 0 requires EOS and exactly total output buffers. It cannot
    # prove that all frame IDs were unique, or that every frame was displayed.
    final=frames[-1]
    summary=dict(observed=len(frames),expected=total,spans=spans,result=result,
                 before=frames[0][0],after=total-final[0]-1,
                 internal=final[0]-frames[0][0]+1-len(frames),
                 ms=quantiles([f[1]/1000 for f in frames]),
                 submitMs=quantiles([f[3]/1000 for f in frames]),
                 maxGapMs=max(gaps)/1000 if gaps else None,
                 stalls=sum(g>=200000 for g in gaps),
                 maxOffsetMs=round(max(f[2]/1000-f[0]*1000/60 for f in frames),3))
    if result==0 and final[0]==total-1 and final[2]:
        summary['outputFps']=round(total*1e6/final[2],4)
    return summary,frames
