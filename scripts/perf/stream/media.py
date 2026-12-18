"""Common deterministic moving fixture. No desktop capture or real media."""
import hashlib
import math
import re
import struct
import subprocess
import time

LEVELS = [(1280,720,30,3), (1920,1080,30,6), (1920,1080,60,12),
          (2560,1440,60,20), (3840,2160,60,40), (1920,1080,120,24), (2560,1440,120,45)]
PROTOCOLS = ('https','udp','fec','quic')


def fixture(level, codec='h264', rate=None, software=False):
    width, height, fps, mbps = LEVELS[level-1]
    rate = rate or mbps
    fmt = 'obu' if codec == 'av1' else codec
    encoder = 'libx264' if software else codec + '_nvenc'
    opts = ['-preset','ultrafast','-tune','zerolatency','-x264-params','aud=1:repeat-headers=1'] if software else [
        '-preset','p3','-tune','ull','-rc','cbr', *([] if codec=='av1' else ['-aud','1'])]
    # All streams begin at a closed GOP and have no reordered B pictures.
    pattern = (f'testsrc2=size={width}x{height}:rate={fps},'
               "drawtext=text='main / 0123456789 / const run = true':x=18:y=24:fontsize=26:fontcolor=white:box=1,"
               "drawtext=text='frame %{n}':x=30+6*n:y=110+2*n:fontsize=32:fontcolor=white:box=1")
    cmd = ['ffmpeg','-nostdin','-loglevel','error','-f','lavfi','-i',pattern,
           '-frames:v',str(fps),'-c:v',encoder,*opts,'-g',str(fps),'-bf','0',
           '-b:v',str(int(rate*1e6)),'-f',fmt,'pipe:1']
    start = time.monotonic()
    data = subprocess.run(cmd,capture_output=True,check=True,timeout=60).stdout
    elapsed = time.monotonic()-start
    info = dict(codec=encoder,level=level,frames=fps,encodeMs=round(elapsed*1000,2),
                bytes=len(data),sha256=hashlib.sha256(data).hexdigest())
    if codec == 'av1':
        frames = subprocess.run(['ffprobe','-v','error','-f','obu','-count_frames','-show_entries',
                                'stream=nb_read_frames','-of','csv=p=0','pipe:0'],input=data,
                                capture_output=True,check=True,timeout=30).stdout
        if int(frames)!=fps:
            raise ValueError('av1-frame-count')
        return info, b''
    marker = b'\x09' if codec=='h264' else b'\x46\x01'
    offsets = [m.start() for m in re.finditer(b'\x00\x00\x00?\x01'+marker,data)]
    if len(offsets)!=fps:
        raise ValueError('access-unit-count')
    offsets[0]=0
    return info, b''.join(struct.pack('!I',end-start)+data[start:end]
                          for start,end in zip(offsets,offsets[1:]+[len(data)]))


def quantiles(values):
    xs=sorted(values)
    return [round(xs[math.ceil(len(xs)*p/100)-1],3) if xs else None for p in (50,95,99)]


def cadence(samples, fps):
    """Split the probe's output offset into input lateness and in-flight time."""
    inputs, outputs, inflight = [], [], []
    previous = None
    for frame, ready, elapsed, submit in samples:
        if (min(frame, ready, submit, elapsed-ready) < 0 or
                previous and (frame <= previous[0] or elapsed < previous[1])):
            raise ValueError('invalid-frame-order')
        # codec.cpp reads the two clocks consecutively. Input time is an
        # estimate, before PushInputBuffer. Gaps do not imply a long stall.
        pushed = elapsed - ready
        if previous and frame == previous[0]+1:
            inputs.append((pushed-previous[2])/1000)
            outputs.append((elapsed-previous[1])/1000)
        inflight.append(ready/1000)
        previous = frame, elapsed, pushed
    if not previous:
        return None
    scheduled = previous[0]*1000000//fps
    return dict(pairs=len(outputs), inputGapMs=quantiles(inputs), outputGapMs=quantiles(outputs),
                inFlightMs=quantiles(inflight), lastInputOffsetMs=round((previous[2]-scheduled)/1000,3),
                lastOutputOffsetMs=round((previous[1]-scheduled)/1000,3))


def analyze(raw, fps, seconds):
    skip=raw['Warm']
    rows=raw['Times'][skip:]
    if len(rows)!=fps*seconds or any(type(v)!=int or v<0 for v in rows):
        raise ValueError('invalid-timing')
    delivered=[(i,t/1000) for i,t in enumerate(rows) if t]
    # Non-displayed or incomplete frames must not improve a protocol's ranking.
    arrivals=sorted([i*1000/fps+t for i,t in delivered])
    gaps=[b-a for a,b in zip([0]+arrivals,arrivals+[seconds*1000])]
    stats=raw['Stats']
    return dict(ms=quantiles([t for _,t in delivered]),missed=len(rows)-len(delivered),
                completeFps=round(len(delivered)/seconds,2),stalls=sum(t>=200 for t in gaps),
                gapMs=round(max(gaps),2),drops=stats[4],recovered=raw['Recovered'],
                ipMbps=round((stats[2]+stats[5])*8/raw['Elapsed'],3),
                jitterMs=quantiles([abs(b-a) for (_,a),(_,b) in zip(delivered,delivered[1:])]),
                errors=raw['Errors'],firstMs=rows[0]/1000 if rows[0] else None)
