"""Host-only paired tests in a disposable user-space IP stack."""
import json
import budget
import os
import subprocess
import time

from media import LEVELS, PROTOCOLS, fixture, analyze
from stage import stack


def write(path, obj):
    temp = path.with_suffix('.part')
    temp.write_text(json.dumps(obj, ensure_ascii=False, allow_nan=False))
    temp.replace(path)


def run_matrix(work, folder, level=2, profiles=range(8), full=False, sweep=False):
    if full:
        raise ValueError('long-run-disabled')
    budget.require()
    bench = stack(work)
    warm, duration, repeats = 0,2,1
    sources = []
    for codec in ('h264','hevc','av1'):
        try:
            info, data = fixture(level, codec)
        except (OSError, subprocess.SubprocessError, ValueError) as error:
            sources.append(dict(codec=codec+'_nvenc',failure=type(error).__name__))
            if codec != 'h264':
                continue
            info, data = fixture(level, software=True)
        sources.append(info)
        if codec=='h264':
            src=data
            source=info['sha256']
    write(folder/'sources.json',sources)
    with (folder/'transport.jsonl').open('x') as results:
        def trial(proto,profile,seq,video,digest,fps,payload=1100,rate=0):
            params = dict(protocol=proto,profile=profile,seq=seq,level=level,source=digest,
                          warm=warm,seconds=duration,bytes=payload,rate=rate,fps=fps)
            budget.require(warm+duration+1)
            start = time.monotonic()
            cpu = os.times()
            try:
                sample = subprocess.run([bench,proto,*map(str,(profile,fps,warm,duration,payload))],
                                        capture_output=True,input=video,timeout=min(budget.require(),warm+duration+4),check=True)
                raw = json.loads(sample.stdout)
                used = os.times()
                params.update(cpuSeconds=round(used.children_user+used.children_system-cpu.children_user-cpu.children_system,3),
                              summary=analyze(raw,fps,duration),raw=raw)
            except (OSError,ValueError,subprocess.SubprocessError) as e:
                params.update(failure=type(e).__name__)
            params['wallSeconds']=round(time.monotonic()-start,3)
            results.write(json.dumps(params)+'\n')
            results.flush()
            if 'failure' in params: raise RuntimeError('trial-failed')
        for profile in profiles:
            for seq in range(repeats):
                order=PROTOCOLS[seq:]+PROTOCOLS[:seq]
                for proto in order:
                    trial(proto,profile,seq,src,source,LEVELS[level-1][2])
        if sweep:
            # Application load excludes IPv4, UDP and the 8-byte lab sequence header.
            import struct
            import hashlib
            for payload in (900,1100,1200,1232):
                for rate in (2,5,10,20,40,80):
                    size=round(rate*1e6/8/100)
                    body=struct.pack('!I',size)+bytes((i%251 for i in range(size)))
                    trial('udp',0,0,body,hashlib.sha256(body).hexdigest(),100,payload,rate)
