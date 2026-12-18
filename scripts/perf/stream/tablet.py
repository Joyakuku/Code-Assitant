"""HDC sandbox: short-lived standalone ARM64 probe, never install or stop an app."""
import os
import budget
from pathlib import Path
import re
import secrets
import subprocess
from media import LEVELS, fixture, quantiles
from bench import write

HERE = Path(__file__).resolve().parent


def compile_probe(work):
    sdk=Path(os.environ['DEVECO_SDK_HOME'])/'default/openharmony/native'
    probe=work/'codec'
    subprocess.run([sdk/'llvm/bin/clang++','--target=aarch64-linux-ohos','--sysroot='+str(sdk/'sysroot'),
                    '-std=c++17','-static-libstdc++','-O2',HERE/'codec.cpp','-lnative_media_core',
                    '-lnative_media_vdec','-lnative_media_codecbase','-o',probe],check=True,timeout=120)
    return probe


def parse_caps(output):
    rows={}
    for line in output.splitlines():
        m=re.fullmatch(r'C,([012]),([0-3]),([01]),([01]),([0-9]|1[0-5])',line)
        if not m:
            raise ValueError('unexpected-capability')
        codec,size,hw,ll,mask=map(int,m.groups())
        if (codec,size) in rows or (not hw and (ll or mask)):
            raise ValueError('invalid-capability')
        rows[codec,size]=dict(codec=codec,size=size,hardware=hw,lowLatency=ll,
                              rates=[30*(i+1) for i in range(4) if mask & (1<<i)])
    if len(rows)!=12:
        raise ValueError('missing-capability')
    return list(rows.values())


def probe_device(work,folder,levels=(1,2,3,4,5,6),seconds=5):
    budget.require(len(levels)*2*(seconds+4))
    probe=compile_probe(work)
    def hdc(*args,timeout=20):
        return subprocess.run(['hdc',*args],capture_output=True,text=True,check=True,timeout=timeout).stdout.strip()
    targets=hdc('list','targets').splitlines()
    if len(targets)!=1 or not re.fullmatch('[A-Za-z0-9_.:-]{5,128}',targets[0]) or targets[0].startswith('-'):
        raise RuntimeError('no-single-hdc-target')
    target=targets[0]
    if os.environ.get('HPL_TARGET')!=target:
        raise RuntimeError('wrong-target')
    def shell(*args,timeout=20):
        return hdc('-t',target,'shell',*args,timeout=timeout)
    api=shell('param','get','const.ohos.apiversion')
    if not api.isdigit() or int(api)<20 or shell('uname','-m') not in ('arm64','aarch64'):
        raise RuntimeError('unsupported-device')
    remote='/data/local/tmp/cmb-media-'+secrets.token_hex(10)
    def send(src,name):
        dest=remote+'/'+name
        hdc('-t',target,'file','send',str(src),dest)
        import hashlib
        if shell('sha256sum',dest).split(' ')[0]!=hashlib.sha256(src.read_bytes()).hexdigest():
            raise RuntimeError('device-integrity')
    if shell('mkdir -m 700 '+remote+' && echo READY')!='READY':
        raise RuntimeError('device-temp')
    state=dict(api=int(api),runs=[],cleanup=False)
    try:
        send(probe,'codec')
        output=shell('chmod 700 '+remote+'/codec && '+remote+'/codec '+budget.device_end(shell,2))
        if 'Permission denied' in output:
            raise RuntimeError('device-exec-denied')
        caps=parse_caps(output)
        state['capabilities']=caps
        write(folder/'device.json',state)
        for level in levels:
            w,h,fps,_=LEVELS[level-1]
            size=[1280,1920,2560,3840].index(w)
            for codec in [0,1]:
                if not any(x['codec']==codec and x['size']==size and fps in x['rates'] for x in caps):
                    continue
                info,data=fixture(level,('h264','hevc')[codec])
                path=work/'clip'
                path.write_bytes(data)
                send(path,'clip')
                out=shell(remote+'/codec',str(codec),str(size),str(fps),str(seconds),remote+'/clip',budget.device_end(shell,seconds+4),timeout=seconds+8)
                samples=[]
                for line in out.splitlines():
                    if re.fullmatch(r'F,\d{1,7},\d{1,11},\d{1,11},\d{1,11}',line):
                        samples.append(list(map(int,line.split(',')[1:])))
                complete=out.endswith('R,0') and [s[0] for s in samples]==list(range(fps*seconds))
                state['runs'].append(dict(level=level,codec=codec,source=info['sha256'],complete=complete,
                                           ms=quantiles([s[1]/1000 for s in samples]),samples=samples,
                                           result=int(out.split('R,')[-1]) if re.search(r'R,\d{1,2}$',out) else -1))
                write(folder/'device.json',state)
                if not complete: raise RuntimeError('device-partial')
    finally:
        state['cleanup']=shell(f'rm -f {remote}/clip {remote}/codec && rmdir {remote} && echo CLEAN')=='CLEAN'
        write(folder/'device.json',state)
    if not state['cleanup'] or not state['runs'] or not all(r['complete'] for r in state['runs']):
        raise RuntimeError('device-partial')
