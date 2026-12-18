"""Validate the installed Linux media plugins without opening any source."""
from pathlib import Path
import socket
import sys
import threading

sys.path.insert(0,str(Path(__file__).resolve().parents[3]))
from bridge.features.sessions.app_stream import LEVELS
from bridge.platforms.linux import window_source, window_video


def check():
    import gi
    gi.require_version('Gst','1.0')
    gi.require_version('GstVideo','1.0')
    from gi.repository import Gst, GstVideo
    Gst.init(None)
    if not callable(GstVideo.video_event_new_upstream_force_key_unit):
        raise RuntimeError('missing keyframe request')
    for name in ('niri','gdbus','loginctl','pw-dump','openssl'):
        window_source.binary('/usr/bin/'+name)
    total = 0
    for codec in ('hevc','avc'):
        for gpu in (False,True):
            # Never set a pipeline state. The serial is a placeholder.
            pipe = Gst.parse_launch(window_video.pipeline_spec(9,codec,*LEVELS[0],gpu))
            source = pipe.get_by_name('source')
            stop = threading.Event()
            stamp = window_video.WindowClock(Gst, pipe.get_current_running_time, stop)
            if not window_video.Cadence().attach(pipe, Gst, stop):
                raise RuntimeError('missing burst limiter')
            if not window_video.isolate_capture(pipe, Gst) or not stamp.attach(source):
                raise RuntimeError('missing source clock')
            if (pipe.get_state(0)[1] != Gst.State.NULL or source.get_property('target-object') != '9'
                    or int(source.get_property('on-disconnect')) != 0
                    or source.get_property('resend-last') or source.get_property('keepalive-time')
                    or not pipe.get_by_name('pace').get_property('drop-only')):
                raise RuntimeError('unexpected source or pacing')
            # Ask the same downstream query as pipewiresrc, without opening it.
            candidates = source.get_static_pad('src').peer_query_caps(None).normalize()
            if not 1 <= candidates.get_size() <= 16:
                raise RuntimeError('excessive PipeWire format list')
            for index in range(candidates.get_size()):
                fmt = candidates.get_structure(index)
                if (not candidates.get_features(index).contains('memory:DMABuf')
                        or fmt.get_string('drm-format') not in ('XR24', 'AR24')
                        or fmt.get_fraction('framerate') != (True, 0, 1)):
                    raise RuntimeError('invalid window input')
            enc = pipe.get_by_name('encoder')
            if (enc.get_property('bframes') or enc.get_property('rc-lookahead')
                    or not enc.get_property('repeat-sequence-header') or not enc.get_property('zerolatency')):
                raise RuntimeError('unexpected encoder delay')
            for w,h,f,rate in LEVELS:
                target = pipe.get_by_name('target')
                target.set_property('caps',Gst.Caps.from_string(window_video.output_caps(w,h,f,gpu)))
                caps = target.get_property('caps')
                enc.set_property('bitrate',rate)
                enc.set_property('gop-size',window_video.gop_frames(f))
                if (not window_video.matches(Gst.Sample.new(None,caps,None,None),(w,h,f))
                        or not enc.get_static_pad('sink').get_pad_template_caps().can_intersect(caps)):
                    raise RuntimeError('incompatible input caps')
                total += 1
            left,right = socket.socketpair()
            with left,right:
                right.settimeout(1)
                window_video.report(pipe,left,0)
                data = window_source.FEEDBACK.unpack(right.recv(window_source.FEEDBACK.size,socket.MSG_WAITALL))
                if data[1:] != (0,0,0) or pipe.get_state(0)[1] != Gst.State.NULL:
                    raise RuntimeError('unexpected activity')
    print(f'Checked {total} encoder and caps combinations in NULL state. No capture, encoding or playback.')


if __name__ == '__main__':
    check()
