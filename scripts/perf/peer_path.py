"""Observe one active Harmony peer locally. No ping, route change or raw status output."""
import argparse
import json
import subprocess
import time


def snapshot(status):
    peers = status.get('Peer') or {}
    if not isinstance(peers, dict) or len(peers) != 1:
        return None
    peer = next(iter(peers.values()))
    if (not isinstance(peer, dict) or peer.get('HostName') != 'harmony-bridge'
            or peer.get('Active') is not True or peer.get('Online') is not True
            or not isinstance(peer.get('ID'), str) or not peer['ID']
            or any(type(peer.get(key)) is not int or peer[key] < 0 for key in ('RxBytes', 'TxBytes'))):
        return None
    # A home DERP region alone never demonstrates transport via DERP.
    path = 'unknown'
    if peer.get('CurAddr') and not peer.get('PeerRelay'):
        path = 'direct'
    elif peer.get('PeerRelay') and not peer.get('CurAddr'):
        path = 'peerRelay'
    elif peer.get('Relay') and not peer.get('PeerRelay') and not peer.get('CurAddr'):
        path = 'relayIndicated'
    return peer['ID'], path, peer['RxBytes'], peer['TxBytes']


def interval(a, b):
    if not a or not b or a[0] != b[0] or b[2] < a[2] or b[3] < a[3]:
        return dict(path='unknown', rx=None, tx=None)
    return dict(path=a[1] if a[1] == b[1] else 'unknown', rx=b[2]-a[2], tx=b[3]-a[3])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--seconds', type=int, default=30)
    args = parser.parse_args()
    if not 1 <= args.seconds <= 3600:
        parser.error('expected 1–3600 seconds')
    last = None
    start = previous = time.monotonic_ns()
    for n in range(args.seconds+1):
        time.sleep(max(0, n-(time.monotonic_ns()-start)/1e9))
        try:
            status = json.loads(subprocess.check_output(['tailscale','status','--json'],
                                timeout=2, stderr=subprocess.DEVNULL))
            current = snapshot(status) if isinstance(status, dict) else None
        except (OSError, subprocess.SubprocessError, ValueError):
            current = None
        now = time.monotonic_ns()
        if n:
            print(json.dumps(dict(n=n, elapsedMs=round((now-previous)/1e6), **interval(last, current))), flush=True)
        last, previous = current, now


if __name__ == '__main__':
    main()
