"""Sample Linux gateway resource counts locally. No process names, addresses or file paths in output."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import time


def gateway(unit):
    pid = int(subprocess.check_output(['systemctl', '--user', 'show', '--value', '-p', 'MainPID', unit],
                                      timeout=4, stderr=subprocess.DEVNULL))
    if pid <= 1:
        raise ValueError
    proc = Path('/proc') / str(pid)
    root = Path(__file__).resolve().parents[2]
    if proc.stat().st_uid != os.getuid() or (proc/'cwd').resolve() != root:
        raise ValueError
    cmd = (proc/'cmdline').read_bytes().split(b'\0')
    if not {b'run.py', os.fsencode(root/'run.py')}.intersection(cmd):
        raise ValueError
    return proc


def stats(proc):
    # comm may include spaces or parentheses. The fields following it start at field 3.
    fields = (proc/'stat').read_text().rsplit(')', 1)[1].split()
    return int(fields[19]), int(fields[11])+int(fields[12])


def snapshot(proc, started):
    identity, ticks = stats(proc)
    if identity != started:
        raise ValueError
    status = (proc/'status').read_text()
    counts = dict((k, int(v)) for k,v in re.findall(r'^(VmRSS|Threads):\s+(\d+)', status, re.M))
    files = sockets = 0
    for path in (proc/'fd').iterdir():
        try:
            sockets += os.readlink(path).startswith('socket:[')
            files += 1
        except FileNotFoundError:
            continue
    if stats(proc)[0] != started:
        raise ValueError
    return dict(rss_kib=counts['VmRSS'], threads=counts['Threads'], fds=files, sockets=sockets,
                cpu_ms=ticks*1000//os.sysconf('SC_CLK_TCK'))


def sample(unit, count, interval):
    proc = gateway(unit)
    identity = stats(proc)[0]
    origin = time.monotonic()
    first = None
    for i in range(count):
        time.sleep(max(0, origin+i*interval-time.monotonic()))
        if gateway(unit)!=proc:
            raise ValueError
        row = snapshot(proc, identity)
        if first is None:
            first = row['cpu_ms']
        row['cpu_ms'] -= first
        row['elapsed_ms'] = round((time.monotonic()-origin)*1000)
        print(json.dumps(row), flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--unit', default='bridge-private.service')
    parser.add_argument('--count', type=int, default=121)
    parser.add_argument('--seconds', type=int, default=5)
    args = parser.parse_args()
    if not re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9_-]*\.service',args.unit) or not (
            1<=args.count<=86401 and 1<=args.seconds<=600):
        parser.error('invalid unit or sample bounds')
    try:
        sample(args.unit, args.count, args.seconds)
    except (OSError, ValueError, KeyError, IndexError, subprocess.SubprocessError):
        raise SystemExit('gateway identity or resource sample unavailable')
