"""Signed HAP variant for retail devices without shell execution privileges."""
import hashlib
import budget
import json
import os
from pathlib import Path
import re
import secrets
import shutil
from endurance import Segments, workload, jobs_for
import time
import zipfile

from bench import write
from media import LEVELS, quantiles
from stage import ROOT, measurement
from tablet import parse_caps


def parse_frames(text,job,seconds,source):
    level,codec,_,fps,surface=job
    rows=text.split(';')
    if not re.fullmatch(r'R,[0-9]{1,2}',rows[-1]) or len(rows)>fps*seconds+1:
        raise ValueError('bad-result')
    code=int(rows.pop()[2:])
    samples=[]
    for line in rows:
        if not re.fullmatch(r'F(,[0-9]{1,11}){4}',line):
            raise ValueError('bad-frame')
        frame,ready,elapsed,submit=map(int,line.split(',')[1:])
        if frame>=fps*seconds or elapsed<ready or (samples and elapsed<samples[-1][2]):
            raise ValueError('bad-timing')
        samples.append([frame,ready,elapsed,submit])
    complete=code==0 and [r[0] for r in samples]==list(range(fps*seconds))
    return dict(level=level,codec=codec,surface=surface,source=source,complete=complete,
                samples=samples,result=code,ms=quantiles([s[1]/1000 for s in samples]),
                firstMs=samples[0][2]/1000 if samples else None,
                submitMs=quantiles([s[3]/1000 for s in samples]),
                fps=round(len(samples)/max(seconds,samples[-1][2]/1e6),2) if samples else 0)


def collect(device,folder,state,jobs,token,seconds,clips):
    prefix='M/'+token+'/'
    segments=Segments(folder,jobs)
    chunks={}
    totals={}
    seen=set()
    deadline=time.monotonic()+min(seconds,30)+30
    previous=set()
    while time.monotonic()<deadline:
        budget.require(2)
        time.sleep(1.5)
        output=device.hdc('media-log','shell','hilog','-x','-T','BridgeMedia')
        if 'CODE: -' in output:
            raise RuntimeError('invalid-log-options')
        current=set()
        for line in output.splitlines():
            if prefix not in line:
                continue
            data=line.split(prefix,1)[1].strip()
            if data.startswith('live/'):
                current.add(data)
                if data in previous:
                    continue
                if segments.feed(data):
                    deadline=time.monotonic()+45
            elif data=='cancel':
                raise RuntimeError('device-cancelled')
            elif data.startswith('caps/'):
                caps=parse_caps(data[5:].replace(';','\n'))
                if state.setdefault('capabilities',caps)!=caps:
                    raise ValueError('changed-caps')
            elif re.fullmatch(r'canvas/[0-9]{1,2}',data):
                state['canvasMask']=int(data.split('/')[1])
                state['png']=state['canvasMask']==15
            elif data=='done':
                state['done']=True
            elif data=='error':
                raise RuntimeError('device-page')
            elif re.fullmatch(r'skip/[0-9]{1,2}',data):
                j=int(data.split('/')[1])
                if j>=len(jobs) or j in chunks:
                    raise ValueError('invalid-skip')
                _,codec,size,fps,_=jobs[j][:5]
                if not any(r['codec']==codec and r['size']==size and fps not in r['rates']
                           for r in state.get('capabilities',[])):
                    raise ValueError('unexpected-skip')
                if j not in seen:
                    state['skipped'].append(jobs[j])
                    seen.add(j)
            else:
                match=re.fullmatch(r'row/(\d{1,2})/(\d{1,4})/(\d{1,4})/([0-9FR,;]{1,800})',data)
                if not match:
                    raise ValueError('malformed-row')
                j,k,n=map(int,match.groups()[:3])
                if j>=len(jobs) or k>=n or n>512 or totals.setdefault(j,n)!=n:
                    raise ValueError('invalid-chunk')
                if jobs[j] in state['skipped']:
                    raise ValueError('conflicting-skip')
                batch=chunks.setdefault(j,{})
                if batch.setdefault(k,match[4])!=match[4]:
                    raise ValueError('changed-chunk')
                if len(batch)==n and j not in seen:
                    job=jobs[j]
                    src=clips[f'clip{job[0]}{job[1]}.bin']['sha256']
                    duration=job[5] if len(job)>5 else seconds
                    payload=''.join(batch[i] for i in range(n))
                    if duration>30:
                        payload=segments.finish()+payload
                    result=parse_frames(payload,job[:5],duration,src)
                    result['seconds']=duration
                    result['missing']=duration*job[3]-len(result['samples'])
                    edges=[0]+[r[2] for r in result['samples']]+[duration*1000000]
                    gaps=[b-a for a,b in zip(edges,edges[1:])]
                    result['stalls']=sum(g>=200000 for g in gaps)
                    result['maxGapMs']=max(gaps)/1000
                    if duration==1800:
                        result['passed']=result['complete'] and result['fps']>=57
                    state['runs'].append(result)
                    seen.add(j)
                    deadline=time.monotonic()+min(seconds,30)+30
        previous=current
        segments.sample(device,state)
        write(folder/'device.json',state)
        if state.get('done') and state.get('png') is not None:
            if len(seen)!=len(jobs) or not state.get('capabilities'):
                raise RuntimeError('device-missing-rows')
            return
    raise RuntimeError('device-log-timeout')


def install_trial(work,folder,jobs,token,seconds,info,build,keep=False):
    from device import Device
    meta=json.loads((ROOT/'mobile/harmony/AppScope/app.json5').read_text())['app']
    target=Device(meta)
    api=target.hdc('api','shell','param','get','const.ohos.apiversion')
    build.require(api.isdigit() and int(api)>=21 and target.hdc('arch','shell','uname','-m') in ('arm64','aarch64'),'device-api')
    sdk,_,ref,_,_=build.configure(work)
    hap=folder/'measurement-only.hap'
    normal=Path(os.environ['HPL_TRUSTED_HAP']).resolve(strict=True)
    build.require(build.signature(sdk,hap,work)==ref and hashlib.sha256(hap.read_bytes()).hexdigest()==info['sha256'],'probe-identity')
    with zipfile.ZipFile(normal) as z:
        abc=z.read('ets/modules.abc')
        build.require(all(k not in abc for k in (b'mediaTrial',b'mediaCaps',b'perfBatch')),'restore-variant')
    state=dict(api=int(api),runs=[],skipped=[],restore='pending',normal=hashlib.sha256(normal.read_bytes()).hexdigest())
    write(folder/'device.json',state)
    recovery=folder/'recovery.hap'
    shutil.copyfile(normal,recovery)
    build.require(hashlib.sha256(recovery.read_bytes()).hexdigest()==state['normal'],'backup-changed')
    build.require(build.signature(sdk,recovery,work)==ref,'backup-signature')
    idle_workspace(target,build)
    build.require(target.inspect()==target.current,'device-changed')
    original=target.current
    state['restore']='install-unconfirmed'
    write(folder/'device.json',state)
    budget.require(len(jobs)*(seconds+4)+12)
    target.install(hap)
    state.update(restore='kept' if keep else 'pending',installationVerified=True,
                 sameIdentity=original[:2]==target.current[:2],updated=target.current[2]>original[2])
    write(folder/'device.json',state)
    try:
        end=budget.device_end(lambda *args: target.hdc('uptime','shell',*args),len(jobs)*(seconds+4))
        result=target.hdc('launch','shell','aa','start','-a','EntryAbility','-b',target.bundle,'--ps','mediaTrial',token,'--ps','mediaEnd',end)
        build.require('success' in result.lower(),'launch-failed')
        collect(target,folder,state,jobs,token,seconds,info['clips'])
    finally:
        if not keep:
            state['restore']='unconfirmed'
            write(folder/'device.json',state)
            build.require(hashlib.sha256(recovery.read_bytes()).hexdigest()==state['normal'],'restore-changed')
            target.install(recovery)
            state['restore']='verified'
            write(folder/'device.json',state)
            result=target.hdc('restore-launch','shell','aa','start','-a','EntryAbility','-b',target.bundle)
            state['relaunched']='success' in result.lower()
            write(folder/'device.json',state)
    if keep:
        time.sleep(8)
        build.require(target.inspect()==target.current,'identity-changed')
        idle_workspace(target,build)
        state['workspaceVisible']=True
        write(folder/'device.json',state)
    if (not state.get('png') or not (keep or state.get('relaunched')) or not state['runs']
            or not all(r['complete'] and r.get('passed',True) for r in state['runs'])
            or (seconds==1800 and not any(r.get('passed') for r in state['runs']))):
        raise RuntimeError('device-partial')


def idle_workspace(device,build):
    """Inspect current bundle only. Never persist layout or text on the host."""
    path='/data/local/tmp/media-'+secrets.token_hex(12)+'.json'
    try:
        result=device.hdc('layout','shell','uitest','dumpLayout','-b',device.bundle,'-p',path)
        build.require(path in result,'layout-unavailable')
        root=json.loads(device.hdc('layout-read','shell','cat',path))
    finally:
        device.hdc('layout-clean','shell','rm',path)
    def nodes(tree):
        yield tree.get('attributes',{})
        for child in tree.get('children',[]):
            yield from nodes(child)
    views=list(nodes(root))
    editors=[v for v in views if v.get('type') in ('TextArea','Search','TextInput','RichEditor')]
    build.require(len(editors)==1 and editors[0].get('type')=='TextArea'
                  and editors[0].get('focused')=='false' and editors[0].get('text')=='','editor-not-idle')
    busy=('发送中','正在发送','上传中','停止生成','中断任务','断开终端','撤销发送','取消上传',
          '停止运行','停止回答','正在上传','正在处理','排队中','等待发送')
    build.require(not any(marker in node.get(key,'') for node in views
                          for key in ('text','description') for marker in busy),'workspace-busy')


def signed_probe(work,folder,levels,seconds,build,state,keep=False):
    if seconds not in (5,30): raise ValueError('long-run-disabled')
    budget.require(len(levels)*4*(seconds+4))
    jobs=workload(levels,seconds)
    token=secrets.token_hex(12)
    state['build']=measurement(work,folder,build,False,(jobs,token,seconds))
    install_trial(work,folder,jobs,token,seconds,state['build'],build,keep)
