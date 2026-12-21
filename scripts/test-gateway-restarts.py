"""Isolated Linux lifecycle exercise. No real Tailscale, login, agent or host files."""
import argparse
import hashlib
import http.client
import json
import os
from pathlib import Path
import socket
import statistics
import subprocess
import sys
import tempfile
import time


def cycle(root, directory, port, env):
    config = directory / 'config.json'
    code = ("import run; run.local_origin=lambda:'https://fixture.example.ts.net'; "
            "run.main()")
    process = subprocess.Popen([sys.executable, '-B', '-c', code, '--config', str(config),
        '--port', str(port), '--codex-home', str(directory/'home'), '--ipc-path', str(directory/'missing'),
        '--codex-bin', str(directory/'none')], cwd=root, env=env, stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL)
    try:
        deadline = time.monotonic()+15
        record = directory/'gateway-control.json'
        while not record.exists():
            if process.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError('startup failed')
            time.sleep(.025)
        control = json.loads(record.read_bytes())
        assert control['pid'] == process.pid and (directory/'serve.sock').is_socket()
        for route, expected in [('/api/health', 200), ('/api/auth', 403), ('/api/sessions', 403)]:
            client = http.client.HTTPConnection('127.0.0.1', port, timeout=3)
            try:
                client.request('GET', route)
                response = client.getresponse()
                assert response.status == expected
                response.read()
            finally:
                client.close()
        identity = json.loads((directory/'auth-sessions.json').read_bytes())['cookieName']
        subprocess.run([sys.executable, '-B', 'stop.py', '--config', str(config)], cwd=root,
                       env=env, check=True, stdout=subprocess.DEVNULL, timeout=20)
        assert process.wait(timeout=6) == 0
        assert not any((directory / name).exists() for name in ('gateway-control.json', 'gateway.stop', 'serve.sock'))
        return hashlib.sha256(identity.encode()).digest(), control['instanceId']
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=5)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--count', type=int, default=100)
    parser.add_argument('--root', type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    if sys.platform != 'linux' or not 1 <= args.count <= 1000:
        parser.error('Use 1–1000 cycles on Linux')
    tmp = Path(__file__).resolve().parents[1]/'.tmp'
    tmp.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=tmp) as folder:
        directory = Path(folder)
        (directory/'home').mkdir()
        env = dict(HOME=folder, CODEX_HOME=str(directory/'home'), XDG_CONFIG_HOME=folder,
                   PATH=os.defpath, LANG='C.UTF-8')
        with socket.socket() as probe:
            probe.bind(('127.0.0.1', 0))
            port = probe.getsockname()[1]
        identity, instances, elapsed = None, set(), []
        for i in range(args.count):
            start = time.monotonic()
            current, instance = cycle(args.root, directory, port, env)
            assert instance not in instances and (identity is None or identity == current)
            identity = current
            instances.add(instance)
            elapsed.append(round(1000*(time.monotonic()-start)))
            if (i+1) % 10 == 0:
                print('verified', i+1, flush=True)
        print('count, p50/p95/max ms', len(instances), statistics.median(elapsed),
              sorted(elapsed)[int(.95*(len(elapsed)-1))], max(elapsed))


if __name__ == '__main__':
    main()
