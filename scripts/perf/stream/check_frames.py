"""Cross-check the Linux packet and tablet parser, with no live source."""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(root))
from bridge.platforms.linux.window_video import frame_header


def check():
    data, extended = bytearray(), bytearray()
    for seq, rev, fps, key in [(1, 1, 120, 1), (2, 1, 120, 0), (3, 2, 60, 1)]:
        au = bytes([0, 0, 0, 1, 38 if key else 2, 1, 128])
        args = (11, rev, seq, seq * 8333, (2560,1440,fps), 'hevc', key, len(au))
        data += frame_header(*args) + au
        extended += frame_header(*args, (1953,2121) if seq == 1 else (2560,1080)) + au
    (root/'.tmp').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root/'.tmp') as tmp:
        exe = Path(tmp)/'frames'
        subprocess.run(['c++','-std=c++17','-Wall','-Wextra','-Werror',root/'tests/window_frame.cpp',
                        '-o',exe],check=True)
        for payload in (data, extended):
            subprocess.run([exe],input=payload,check=True)
    print('Verified packet boundaries, rotation, cancellation, clock continuity, queue eviction and Surface ordering')


if __name__ == '__main__':
    check()
