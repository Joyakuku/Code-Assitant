"""Kill only our own private calibration and verify namespace disposal and host qdisc."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time


def qdisc():
    return subprocess.check_output(['tc', '-j', 'qdisc', 'show', 'dev', 'lo'])


def main():
    initial = qdisc()
    host = os.stat('/proc/self/ns/net').st_ino
    with subprocess.Popen([sys.executable, '-B', str(Path(__file__).with_name('netem.py')), 'S6'],
                          stdout=subprocess.PIPE) as child:
        try:
            assert json.loads(child.stdout.readline())['surface'] == 'isolated-linux-tcp'
            assert json.loads(child.stdout.readline())['profile'] == 'loopback'
            ns = os.stat(f'/proc/{child.pid}/ns/net').st_ino
            assert ns != host
            time.sleep(.8)
            assert child.poll() is None
        finally:
            child.kill()
            child.wait()
    assert child.returncode == -9 and initial == qdisc()
    for entry in Path('/proc').glob('[0-9]*/ns/net'):
        try:
            assert entry.stat().st_ino != ns
        except OSError:
            pass
    print(json.dumps(dict(killed=True, hostLoopbackUnchanged=True, visibleNamespaceHolders=0)))


if __name__ == '__main__':
    main()
