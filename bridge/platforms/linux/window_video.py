"""Isolated PipeWire / NVENC process. Receives one verified niri identity on a private pipe."""
import json
import os
import select
import signal
import socket
import struct
import subprocess
import sys
import threading
import time

from . import window_source as source, window_release

HEADER = struct.Struct('!4sIIQQHHHBBI')
MAX_FRAME = 4*1024*1024
BUS = 'org.gnome.Mutter.ScreenCast'
ROOT = '/org/gnome/Mutter/ScreenCast'


class ControlChannel:
    """Keep complete renewals visible even when one read also holds the next line."""

    def __init__(self, fd):
        self.fd = fd
        self.pending = bytearray()

    def read(self, timeout=0):
        if b'\n' not in self.pending:
            if not select.select([self.fd], [], [], timeout)[0]:
                return None
            block = os.read(self.fd, 1024)
            if not block:
                raise EOFError('control closed')
            self.pending.extend(block)
        line, sep, rest = self.pending.partition(b'\n')
        if len(line) > 1023:
            raise ValueError('invalid control')
        if not sep:
            return None
        self.pending = rest
        return json.loads(line)

    def initial(self):
        until = time.monotonic() + 1
        while time.monotonic() < until:
            row = self.read(max(0, until - time.monotonic()))
            if row is not None:
                return row
        raise TimeoutError('missing control')


def node_identity(signal_name, values):
    if len(values) != 1:
        raise ValueError('invalid window signal')
    node, serial = values[0], None
    if signal_name == 'PipeWireStreamAddedV2':
        if not isinstance(node, dict):
            raise ValueError('invalid window properties')
        node, serial = node.get('node-id'), node.get('node-serial')
        if type(serial) is not int or not 0 < serial < 2**64:
            raise ValueError('invalid window serial')
    elif signal_name != 'PipeWireStreamAdded':
        raise ValueError('unknown window signal')
    if type(node) is not int or not 0 < node < 2**32-1:
        raise ValueError('invalid window node')
    return node, serial


def serial_for(rows, node, pid, expected=None):
    # On niri 26.04 the signal contains a transient ID only. Bind PipeWire
    # using the serial and check the kernel-provided client PID, not app.name.
    objects = {row['id']:row for row in rows}
    if len(objects) != len(rows):
        raise ValueError('ambiguous PipeWire registry')
    props = objects[node]['info']['props']
    client = objects[int(props['client.id'])]['info']['props']
    serial = int(props['object.serial'])
    if (int(client['pipewire.sec.pid']) != pid or not 0 < serial < 2**64 or
            (expected is not None and serial != expected) or
            'niri-screen-cast-src' not in (props.get('media.name'),props.get('node.name'))):
        raise ValueError('PipeWire source mismatch')
    return serial


def linked(rows, node, serial, owner, worker):
    """Verify the original niri producer still feeds this worker, even when idle."""
    serial_for(rows, node, owner, serial)
    objects = {row['id']: row for row in rows}
    for row in rows:
        if row.get('type') != 'PipeWire:Interface:Link':
            continue
        info = row.get('info') or {}
        if info.get('output-node-id') != node or info.get('state') != 'active':
            continue
        consumer = objects[info['input-node-id']]['info']['props']
        client = objects[int(consumer['client.id'])]['info']['props']
        if int(client['pipewire.sec.pid']) == worker:
            return True
    return False


class LinkWatch:
    """New buffers prove progress. Check the registry only during silence."""
    def __init__(self, node, serial, owner):
        self.identity = node, serial, owner, os.getpid()
        self.count = 0
        self.next = 0
        self.missing = False

    def alive(self, count, now):
        if not count:
            return True  # First-frame deadline covers initial connection.
        if count != self.count:
            self.count = count
            self.next = now + 1
            self.missing = False
        if now < self.next:
            return True
        rows = json.loads(subprocess.check_output(['/usr/bin/pw-dump','-N'],timeout=.6))
        active = linked(rows, *self.identity)
        # A resize can briefly pause the link without removing either node.
        # Never tolerate a replaced producer, or try to reconnect a lost link.
        self.next = now + (1 if active else .3)
        lost = self.missing and not active
        self.missing = not active
        return not lost


def window_caps(formats=()):
    # Constrain the very first negotiation, before queue/videorate/GL expand
    # the sink's caps into thousands of PipeWire parameters. Never pass
    # arbitrary strings from the registry into Gst.parse_launch.
    values = []
    for row in formats:
        if not isinstance(row, dict):
            continue
        name = row.get('format')
        if name not in ('BGRx', 'BGRA'):
            continue
        code = 'XR24' if name == 'BGRx' else 'AR24'
        mods = row.get('modifier', 0)
        for mod in (mods.values() if isinstance(mods, dict) else [mods]):
            if type(mod) is not int or not -(1<<63) <= mod < 1<<64:
                continue
            mod &= (1<<64)-1
            if mod == 0x00ffffffffffffff:
                continue
            value = code if mod == 0 else f'{code}:0x{mod:016x}'
            if value not in values:
                values.append(value)
                if len(values) > 64:
                    raise ValueError('too many source modifiers')
    # Some registries expose no EnumFormat until the first connection.
    # Linear candidates must still intersect the same pinned source.
    choices = ','.join(values or ['XR24', 'AR24'])
    return ('video/x-raw(memory:DMABuf),format=DMA_DRM,framerate=0/1,'
            'drm-format=(string){'+choices+'}')


def diagnostic(stage, detail=0):
    # Only internal stage names and numeric error codes go to the journal.
    # No GStreamer debug strings, node IDs, window names, tickets or payloads.
    import syslog
    syslog.syslog(syslog.LOG_WARNING, f'window-video stage={stage} code={detail}')


def output_caps(width, height, fps, gpu):
    raw = 'video/x-raw(memory:GLMemory),format=RGBA' if gpu else 'video/x-raw,format=BGRx'
    return f'{raw},width={width},height={height},pixel-aspect-ratio=1/1,framerate={fps}/1'


def matches(sample, level):
    caps = sample.get_caps()
    if caps is None or caps.get_size() != 1:
        return False
    value = caps.get_structure(0)
    ok, num, den = value.get_fraction('framerate')
    return (ok and den > 0 and num == level[2]*den and
            value.get_value('width') == level[0] and value.get_value('height') == level[1])


def gop_frames(fps):
    # Bound reference loss to a quarter second of motion even if the next
    # lease feedback is still a full second away.
    return max(1, fps // 4)


class Cadence:
    """Limit bursts after idle without catching up for missing source frames."""

    def __init__(self):
        self.next_ns = None
        self.fps = 0
        self.dropped = 0

    def accept(self, pts, fps):
        period = 1000000000 // fps
        if self.fps != fps or self.next_ns is None or pts >= self.next_ns + period:
            self.fps = fps
            self.next_ns = pts + period
        elif pts + min(period // 3, 2000000) < self.next_ns:
            self.dropped += 1
            return False
        else:
            self.next_ns += period
        return True

    def attach(self, pipe, gst, stop):
        # CAPS and buffers are serialized on this pad. Read the negotiated
        # rate once per change instead of unpacking a GstStructure per frame.
        rate = 0
        def limit(pad, info):
            nonlocal rate
            try:
                if info.type & gst.PadProbeType.EVENT_DOWNSTREAM:
                    event = info.get_event()
                    if event.type == gst.EventType.CAPS:
                        caps = event.parse_caps().get_structure(0)
                        ok, num, den = caps.get_fraction('framerate')
                        if not ok or den != 1 or num <= 0:
                            raise ValueError('bad output rate')
                        rate = num
                    return gst.PadProbeReturn.OK
                pts = info.get_buffer().pts
                if not rate or pts == gst.CLOCK_TIME_NONE:
                    raise ValueError('bad output timing')
                if self.accept(pts, rate):
                    return gst.PadProbeReturn.OK
            except Exception:
                stop.set()
            return gst.PadProbeReturn.DROP
        mask = gst.PadProbeType.BUFFER | gst.PadProbeType.EVENT_DOWNSTREAM
        return pipe.get_by_name('pace').get_static_pad('src').add_probe(mask, limit)


def isolate_capture(pipe, gst):
    # videorate and the scaler own the output rate and size. A downstream
    # RECONFIGURE reaching pipewiresrc can disconnect its pinned target and
    # free every buffer, even when the input format has not changed.
    def upstream(pad, info):
        if info.get_event().type == gst.EventType.RECONFIGURE and pad.has_current_caps():
            return gst.PadProbeReturn.HANDLED
        return gst.PadProbeReturn.OK

    return pipe.get_by_name('pace').get_static_pad('sink').add_probe(
        gst.PadProbeType.EVENT_UPSTREAM, upstream)


def pipeline_spec(serial, codec, width, height, fps, bitrate, gpu=True, formats=()):
    if type(serial) is not int or serial <= 0 or codec not in ('hevc','avc'):
        raise ValueError('invalid source')
    fmt = 'h265' if codec=='hevc' else 'h264'
    # Keep DMA-BUF in GL on the same GPU. When GL interop is unavailable
    # use one bounded download before conversion, never a different source.
    target = f'! capsfilter name=target caps="{output_caps(width,height,fps,gpu)}" '
    scale = ('! glcolorscale ' + target +
             '! gltransformation name=fit ortho=true ! video/x-raw(memory:GLMemory),format=RGBA ' if gpu else
             '! gldownload ! video/x-raw,format=RGBA ! videoconvertscale n-threads=4 add-borders=true ' + target)
    # pipewiresrc's "error" flushes the pipeline on removal of the last
    # buffer, including ordinary size renegotiation. LinkWatch checks the
    # actual link. Real Gst errors, EOS and D-Bus closure remain terminal.
    return (f'pipewiresrc name=source target-object={serial} keepalive-time=0 resend-last=false do-timestamp=true '
            'on-disconnect=none stream-properties="props,node.dont-reconnect=(boolean)true,node.dont-fallback=(boolean)true" '
            f'! capsfilter name=window_input caps="{window_caps(formats)}" '
            '! queue max-size-buffers=1 max-size-bytes=0 max-size-time=0 leaky=downstream '
            '! videorate name=pace drop-only=true skip-to-first=true '
            '! glupload ! glcolorconvert ! video/x-raw(memory:GLMemory),format=RGBA ' + scale +
            f'! nv{fmt}enc name=encoder preset=p2 tune=ultra-low-latency rc-mode=cbr '
            f'bitrate={bitrate} gop-size={gop_frames(fps)} rc-lookahead=0 bframes=0 repeat-sequence-header=true zerolatency=true '
            f'! video/x-{fmt},stream-format=byte-stream,alignment=au '
            '! appsink name=out sync=false max-buffers=1 wait-on-eos=false')


def frame_header(generation, rev, seq, timestamp, level, codec, key, size, dimensions=None):
    header = HEADER.pack(b'CMB2' if dimensions else b'CMB1', generation, rev, seq, timestamp,
                         *level, int(codec=='hevc'), int(key), size)
    if not dimensions:
        return header
    w, h = dimensions
    if not 1 <= w <= 32768 or not 1 <= h <= 32768:
        raise ValueError('invalid window geometry')
    return header + struct.pack('!HH', w, h)


def sample_time(sample, buffer, base_ns, gst):
    # NVENC may add a large PTS offset. Segment running time removes it,
    # while the pipeline clock keeps switchovers on one monotonic timeline.
    segment = sample.get_segment()
    if segment is None or segment.format != gst.Format.TIME or base_ns == gst.CLOCK_TIME_NONE:
        raise ValueError('missing clock')
    elapsed = segment.to_running_time(gst.Format.TIME,buffer.pts)
    if elapsed == gst.CLOCK_TIME_NONE:
        raise ValueError('invalid source timestamp')
    return (base_ns + elapsed) // 1000


class WindowClock:
    """Timestamp actual PipeWire arrivals before the leaky queue and rate filter."""

    def __init__(self, gst, running_time, stop):
        self.gst = gst
        self.running_time = running_time
        self.stop = stop
        self.previous = None
        self.inputs = self.invalid = 0
        self.arrival = None
        self.gap = 0
        flags = gst.BufferCopyFlags
        self.flags = flags.FLAGS | flags.TIMESTAMPS | flags.META | flags.MEMORY

    def attach(self, element):
        if not callable(getattr(self.gst.PadProbeInfo, 'set_buffer', None)):
            raise RuntimeError('missing writable probe')
        return element.get_static_pad('src').add_probe(self.gst.PadProbeType.BUFFER, self.stamp)

    def stamp(self, pad, info):
        # niri can advance the SPA sequence without setting header.pts.
        # Zero is a valid Gst timestamp, so do-timestamp alone cannot repair
        # repeated zeroes. Never use frame numbers to fill static intervals.
        gst = self.gst
        try:
            now = self.running_time()
            if self.stop.is_set() or now == gst.CLOCK_TIME_NONE:
                self.stop.set()
                return gst.PadProbeReturn.DROP
            buf = info.get_buffer()
            if self.arrival is not None:
                self.gap = max(self.gap, (now-self.arrival)//1000)
            self.arrival = now
            self.inputs += 1
            if buf.pts == gst.CLOCK_TIME_NONE or (self.previous is not None and buf.pts <= self.previous):
                self.invalid += 1
            self.previous = buf.pts
            # Preserve video layout and parent buffer lifetime. Only the
            # wrapper is writable, the DMA-BUF planes remain shared.
            stamped = buf.copy_region(self.flags, 0, buf.get_size())
            stamped.pts = stamped.dts = now
            info.set_buffer(stamped)
            return gst.PadProbeReturn.OK
        except Exception:
            self.stop.set()
            diagnostic('source-clock')
            return gst.PadProbeReturn.DROP


def write_frame(fd, header, payload):
    # Blocking pipe backpressure is bounded by the media reader and watchdog.
    # The mapped GstBuffer remains alive until the last partial write finishes.
    chunks = [memoryview(header),memoryview(payload)]
    while chunks:
        n = os.writev(fd,chunks)
        if n <= 0:
            raise BrokenPipeError('video pipe closed')
        while chunks and n >= len(chunks[0]):
            n -= len(chunks.pop(0))
        if n:
            chunks[0] = chunks[0][n:]


def report(pipe, channel, seq, clock=None, pipeline_peak=0, wait_peak=0):
    caps = pipe.get_by_name('source').get_static_pad('src').get_current_caps()
    hz = 0
    if caps and caps.get_size()==1:
        info = caps.get_structure(0)
        for key in ('max-framerate','framerate'):
            ok,num,den = info.get_fraction(key)
            if ok and den>0 and 1 <= num/den <= 1000:
                hz = round(num/den)
                break
    count = pipe.get_by_name('pace').get_property('in')
    base = (time.monotonic_ns()//1000,count,seq,hz)
    if clock is None:
        packet = source.FEEDBACK.pack(*base)
    else:
        packet = source.DETAIL.pack(*base,clock.inputs,clock.invalid,
            *(max(0,min(0xffffffff,v)) for v in (clock.gap,pipeline_peak,wait_peak)))
        clock.gap = 0
    try:
        if channel.send(packet,socket.MSG_DONTWAIT) != len(packet):
            raise BrokenPipeError('short feedback')
    except BlockingIOError:
        pass


def run(config, control, channel):
    os.environ.setdefault('GST_GL_PLATFORM','egl')
    import gi
    gi.require_version('Gst','1.0')
    gi.require_version('GstVideo','1.0')
    from gi.repository import GLib, Gio, Gst, GstVideo
    Gst.init(None)
    detail = len(config)==9 and config[-1]==2
    app,pin,identity,generation,codec,level,rate,geometry = config[:8] if detail else config
    pipeline_peak = wait_peak = 0
    owner,wid,_,_ = identity
    stop = threading.Event()
    released = threading.Event()
    loop = GLib.MainLoop()
    bus = Gio.bus_get_sync(Gio.BusType.SESSION,None)

    def check():
        source.unlocked()
        if identity not in [row for row,_ in source.windows(app,pin)]:
            raise ValueError('window closed')

    def call(path,iface,name,args=None):
        return bus.call_sync(destination,path,BUS+iface,name,args,None,Gio.DBusCallFlags.NO_AUTO_START,1200,None).unpack()

    check()
    destination, = bus.call_sync('org.freedesktop.DBus','/org/freedesktop/DBus','org.freedesktop.DBus',
        'GetNameOwner',GLib.Variant('(s)',(BUS,)),None,Gio.DBusCallFlags.NONE,1000,None).unpack()
    actual = bus.call_sync('org.freedesktop.DBus','/org/freedesktop/DBus','org.freedesktop.DBus',
        'GetConnectionUnixProcessID',GLib.Variant('(s)',(destination,)),None,Gio.DBusCallFlags.NONE,1000,None).unpack()[0]
    if actual != owner:
        raise ValueError('wrong screencast owner')
    session, = call(ROOT,'','CreateSession',GLib.Variant('(a{sv})',({},)))
    pipe = cleanup = None
    try:
        cleanup = window_release.guard(destination,session)
        stream, = call(session,'.Session','RecordWindow',GLib.Variant('(a{sv})',({
            'window-id':GLib.Variant('t',wid),'cursor-mode':GLib.Variant('u',1)},)))
        xml, = bus.call_sync(destination,stream,'org.freedesktop.DBus.Introspectable','Introspect',
                            None,None,Gio.DBusCallFlags.NO_AUTO_START,1000,None).unpack()
        info = Gio.DBusNodeInfo.new_for_xml(xml)
        iface = info.lookup_interface(BUS+'.Stream')
        name = 'PipeWireStreamAddedV2' if iface.lookup_signal('PipeWireStreamAddedV2') else 'PipeWireStreamAdded'
        node = []
        def ready(*args):
            if node:
                stop.set()
            node.append(args[5].unpack())
            loop.quit()
        def closed(*_):
            stop.set()
            loop.quit()
        bus.signal_subscribe(destination,BUS+'.Stream',name,stream,None,Gio.DBusSignalFlags.NONE,ready)
        bus.signal_subscribe(destination,BUS+'.Session','Closed',session,None,Gio.DBusSignalFlags.NONE,closed)
        timeout = GLib.timeout_add(2300,lambda:loop.quit())
        check()
        if cleanup.poll() is not None:
            raise RuntimeError('missing release guard')
        call(session,'.Session','Start')
        loop.run()
        if len(node)!=1 or stop.is_set():
            raise ValueError('missing window node')
        GLib.source_remove(timeout)
        node_id, expected = node_identity(name,node[0])
        rows = json.loads(subprocess.check_output(['/usr/bin/pw-dump'],timeout=1))
        serial = serial_for(rows,node_id,owner,expected)
        params = next(x for x in rows if x['id'] == node_id)['info'].get('params') or {}
        formats = params.get('EnumFormat') or []
        check()
        threading.Thread(target=loop.run,daemon=True).start()
        heartbeat = source.lease_clock()
        watch = LinkWatch(node_id, serial, owner)
        clock = None
        def monitor():
            try:
                while not stop.wait(.18):
                    if source.lease_clock()-heartbeat>=4:
                        break
                    check()
                    if clock and not watch.alive(clock.inputs, time.monotonic()):
                        diagnostic('link-lost')
                        break
            except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError):
                diagnostic('source-check')
            finally:
                stop.set()
                # Bound driver shutdown even when the foreground tablet is
                # still renewing. This process owns only the media session.
                if not released.wait(.75):
                    os._exit(124)
        threading.Thread(target=monitor,daemon=True).start()
        seq = rev = previous_source = 0
        gpu = all(Gst.ElementFactory.find(name) for name in ('glcolorscale','gltransformation'))
        check()
        pipe = Gst.parse_launch(pipeline_spec(serial,codec,*level,rate,gpu,formats))
        pipe.use_clock(Gst.SystemClock.obtain())
        clock = WindowClock(Gst, pipe.get_current_running_time, stop)
        cadence = Cadence()
        if (not isolate_capture(pipe, Gst) or not clock.attach(pipe.get_by_name('source'))
                or not cadence.attach(pipe, Gst, stop)):
            raise RuntimeError('source clock unavailable')
        renewals = 0
        # A caps event can overtake an older encoded sample. Keep a small
        # history keyed by pipeline running time, across rate changes too.
        from collections import deque
        dimensions = deque(maxlen=16)
        size_lock = threading.Lock()
        fit = pipe.get_by_name('fit')
        def resized(pad, event):
            msg = event.get_event()
            if msg.type == Gst.EventType.CAPS:
                caps = msg.parse_caps().get_structure(0)
                w, h = caps.get_value('width'), caps.get_value('height')
                if fit:
                    aspect = w*9/(h*16)
                    fit.set_property('scale-x',min(1.,aspect))
                    fit.set_property('scale-y',min(1.,1/aspect))
                with size_lock:
                    if not dimensions or dimensions[-1][1] != (w,h):
                        dimensions.append((time.monotonic_ns()//1000 if dimensions else 0, (w,h)))
            return Gst.PadProbeReturn.OK
        pipe.get_by_name('pace').get_static_pad('sink').add_probe(Gst.PadProbeType.EVENT_DOWNSTREAM,resized)
        sink = pipe.get_by_name('out')
        enc = pipe.get_by_name('encoder')
        if pipe.set_state(Gst.State.PLAYING)==Gst.StateChangeReturn.FAILURE:
            raise RuntimeError('encoder unavailable')
        first = True
        start = time.monotonic()
        while not stop.is_set():
            if first and start is not None and time.monotonic()-start > 4:
                diagnostic('first-frame-timeout')
                break
            update = control.read()
            if source.lease_clock()-heartbeat >= 4:
                break
            if update is not None:
                w,h,f,next_rate,idr = update
                heartbeat = source.lease_clock()
                if cleanup.poll() is not None:
                    break
                report(pipe,channel,seq,clock if detail else None,pipeline_peak,wait_peak)
                pipeline_peak = wait_peak = 0
                renewals += 1
                if renewals <= 8 or renewals % 30 == 0 or [w,h,f] != level or next_rate != rate:
                    import syslog
                    pace = pipe.get_by_name('pace')
                    syslog.syslog(syslog.LOG_INFO,
                        f"window-video inputs={clock.inputs} invalid_pts={clock.invalid} "
                        f"sampled={pace.get_property('in')} paced={pace.get_property('out')} "
                        f"burst_drops={cadence.dropped} encoded={seq} need_key={int(idr)} width={w} fps={f} kbps={next_rate}")
                if [w,h,f]!=level:
                    # Keep one RecordWindow session and one PipeWire client.
                    # Stale buffers may still be in the encoder or appsink.
                    check()
                    level = [w,h,f]
                    pipe.get_by_name('target').set_property('caps',
                        Gst.Caps.from_string(output_caps(w,h,f,gpu)))
                    enc.set_property('gop-size',gop_frames(f))
                    first = idr = True
                    # There may be no further damage on a static window.
                    # Keep the initial deadline, but only time out a later
                    # switch once a new input has actually arrived.
                    if seq:
                        start = None
                        switch_inputs = clock.inputs
                if next_rate!=rate:
                    rate = next_rate
                    enc.set_property('bitrate',rate)
                if idr:
                    enc.get_static_pad('src').send_event(GstVideo.video_event_new_upstream_force_key_unit(
                        Gst.CLOCK_TIME_NONE,True,0))
            sample = sink.emit('try-pull-sample',50000000)
            event = pipe.get_bus().pop_filtered(Gst.MessageType.ERROR | Gst.MessageType.EOS)
            if event:
                if event.type == Gst.MessageType.ERROR:
                    error, _ = event.parse_error()
                    stage = next((n for n in ('source','pace','encoder','out','fit','target','window_input')
                                  if event.src == pipe.get_by_name(n)), 'pipeline')
                    domain = next((label for label, kind in (
                        ('resource', Gst.ResourceError), ('stream', Gst.StreamError),
                        ('core', Gst.CoreError), ('library', Gst.LibraryError))
                        if error.matches(kind.quark(), error.code)), 'other')
                    diagnostic(f'{stage}-{domain}', error.code)
                else:
                    diagnostic('eos')
                break
            if first and start is None and clock.inputs > switch_inputs:
                start = time.monotonic()
            if not sample:
                continue
            if not matches(sample,level):
                if first:
                    continue
                break
            buf = sample.get_buffer()
            size = buf.get_size()
            key = not buf.has_flags(Gst.BufferFlags.DELTA_UNIT)
            if not 0<size<=MAX_FRAME or buf.pts==Gst.CLOCK_TIME_NONE:
                break
            if first and not key:
                continue
            if first:
                rev += 1
            first = False
            seq += 1
            if stop.is_set() or source.lease_clock()-heartbeat >= 4:
                break
            source_us = sample_time(sample,buf,pipe.get_base_time(),Gst)
            if source_us <= previous_source:
                break
            previous_source = source_us
            shape = None
            if geometry:
                with size_lock:
                    shape = next((wh for at,wh in reversed(dimensions) if at <= source_us), None)
                if shape is None:
                    raise ValueError('missing source geometry')
            header = frame_header(generation,rev,seq,source_us,level,codec,key,size,shape)
            ok,mapping = buf.map(Gst.MapFlags.READ)
            if not ok:
                break
            try:
                before_write = time.monotonic_ns()//1000
                pipeline_peak = max(pipeline_peak,before_write-source_us)
                write_frame(1,header,mapping.data)
                wait_peak = max(wait_peak,time.monotonic_ns()//1000-before_write)
            finally:
                buf.unmap(mapping)
    finally:
        stop.set()
        loop.quit()
        try:
            call(session,'.Session','Stop')
            if cleanup:
                cleanup.stdin.write(b'1')
        finally:
            if cleanup:
                cleanup.stdin.close()
            if pipe:
                pipe.set_state(Gst.State.NULL)
            released.set()
            if cleanup:
                cleanup.wait(timeout=3)


if __name__=='__main__':
    def release(*_):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM,release)
    try:
        with socket.fromfd(0, socket.AF_UNIX, socket.SOCK_STREAM) as channel:
            pid, uid, _ = struct.unpack('3i',channel.getsockopt(socket.SOL_SOCKET,socket.SO_PEERCRED,12))
            if (pid,uid) != (os.getppid(),os.getuid()) or sys.stdout.isatty():
                raise SystemExit(1)
    except OSError:
        raise SystemExit(1)
    # Use the peer credential captured at socketpair creation. Reading
    # getppid() afresh after the handshake could accept a new subreaper.
    import ctypes
    if pid <= 1 or ctypes.CDLL(None).prctl(1,signal.SIGKILL,0,0,0) or os.getppid()!=pid:
        raise SystemExit(1)
    control = ControlChannel(0)
    with socket.fromfd(0, socket.AF_UNIX, socket.SOCK_STREAM) as channel:
        try:
            run(control.initial(), control, channel)
        except (BrokenPipeError, ConnectionResetError, EOFError):
            raise SystemExit(1)
        except Exception as exc:
            import traceback
            frames = traceback.extract_tb(exc.__traceback__)
            line = next((f.lineno for f in reversed(frames) if f.filename == __file__), 0)
            diagnostic('worker-line', line)
            raise SystemExit(1)
