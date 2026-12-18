"""Linux-only synthetic TCP calibration. No connection to the gateway or any host interface."""
import argparse
import concurrent.futures
import json
import os
import socket
import socketserver
import statistics
import struct
import subprocess
import threading
import time
import uuid

PROFILES = {'S1': (30, 300, 50, 0), 'S2': (60, 100, 30, .1), 'S3': (100, 50, 10, .3),
            'S4': (200, 300, 50, 0), 'S5': (250, 20, 10, .5), 'S6': (400, 10, 5, 1)}
WAVE = [(50, 100, 30, 0), (500, 8, 3, 3), (150, 40, 10, .5)]
PORT = 18288
SEED = 1216
ADDRESS = ('127.0.0.1', PORT)
CLOCK = time.monotonic_ns


def command(*args):
    return subprocess.check_output(args, text=True).strip()


def receive(sock, size):
    while size:
        chunk = sock.recv(size)
        if not chunk:
            raise EOFError()
        size -= len(chunk)


class Echo(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(12)
        try:
            while header := self.rfile.read(8):
                up, down = struct.unpack('!II', header)
                if max(up, down) > 4194304 or len(self.rfile.read(up)) != up:
                    return
                self.wfile.write(bytes(down))
        except (OSError, struct.error):
            return


def probe(sock=None, up=1, down=1):
    start = CLOCK()
    owned = sock is None
    try:
        if owned:
            sock = socket.create_connection(ADDRESS, timeout=12)
        sock.sendall(struct.pack('!II', up, down) + bytes(up))
        receive(sock, down)
        return round((CLOCK() - start) / 1e6, 3)
    except (OSError, EOFError) as error:
        return type(error).__name__
    finally:
        if owned and sock:
            sock.close()


def counters():
    return [{key: row[key] for key in ('handle', 'bytes', 'packets', 'drops')}
            for row in json.loads(command('tc', '-s', '-j', 'qdisc', 'show', 'dev', 'lo')) if row['kind'] == 'netem']


def shape(params, baseline, jitter=0):
    rtt, down, up, loss = params
    delay = max(0, (rtt - baseline) / 2)
    for i, rate in enumerate((down, up), 1):
        command('tc', 'qdisc', 'replace', 'dev', 'lo', 'parent', f'1:{i}', 'handle', f'{i}0:',
                'netem', 'limit', '5000', 'delay', f'{delay:.3f}ms', *([f'{jitter}ms'] if jitter else []), 'loss', f'{loss}%',
                'rate', f'{rate}mbit', 'seed', str(SEED + i))


def sequences(paths):
    # Reproduce the serial payload sizes, never execute input or replay credentials.
    groups = []
    for path in paths:
        with open(path) as source:
            row = next(item for item in map(json.loads, source) if item['points'] == 100000 and not item['fault'])
        sizes = [frame['bytes'] for frame in row['frames']]
        if not 1 <= len(sizes) <= 100 or any(type(n) is not int or not 0 < n <= 524288 for n in sizes):
            raise ValueError('invalid fixture sizes')
        groups.append(sizes)
    return groups


def serial_probe(sizes):
    try:
        with socket.create_connection(ADDRESS, timeout=12) as conn:
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            first = probe(conn)
            if isinstance(first, str):
                return first
            start = CLOCK()
            for size in sizes:
                elapsed = probe(conn, down=size)
                if isinstance(elapsed, str):
                    return elapsed
            return round((CLOCK() - start) / 1e6, 3)
    except OSError as exc:
        return type(exc).__name__


def compare(groups, count):
    samples = [[], []]
    drops = [[], []]
    for iteration in range(count):
        for index in (iteration % 2, 1 - iteration % 2):
            before = counters()
            samples[index].append(serial_probe(groups[index]))
            after = counters()
            drops[index].append([a['drops'] - b['drops'] for a, b in zip(after, before)])
    return {'sizes': groups, 'serial_ms': samples, 'serial_drops': drops}


def contention(count):
    # A small write-sized echo races a 1 MiB download on a separate warm TCP
    # connection. Synchronize on the first received byte, not on thread start.
    def trial(busy):
        with socket.create_connection(ADDRESS, timeout=12) as small:
            small.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            if isinstance(probe(small), str):
                return {'failure': 'warmup'}
            if not busy:
                return {'small': probe(small, 512, 256)}
            with socket.create_connection(ADDRESS, timeout=12) as image:
                if isinstance(probe(image), str):
                    return {'failure': 'warmup'}
                size = 1048576
                start = CLOCK()
                image.sendall(struct.pack('!II', 1, size) + bytes(1))
                receive(image, 1)
                first = CLOCK()
                with concurrent.futures.ThreadPoolExecutor(1) as pool:
                    def drain():
                        receive(image, size-1)
                        return CLOCK()
                    bulk = pool.submit(drain)
                    issued = CLOCK()
                    latency = probe(small, 512, 256)
                    ready = CLOCK()
                    end = bulk.result()
                return {'small': latency, 'first': (first-start)/1e6, 'bulk': (end-start)/1e6,
                        'overlap': max(0, min(end, ready)-issued)/1e6}

    visits = []
    for index in range(count):
        for busy in (bool(index % 2), not bool(index % 2)):
            try:
                result = trial(busy)
            except (OSError, EOFError) as error:
                result = {'failure': type(error).__name__}
            visits.append(dict(iteration=index, busy=busy, **result))
    return visits


def calibrate(names, count, groups, compete=False):
    with socketserver.ThreadingTCPServer(ADDRESS, Echo) as server:
        server.daemon_threads = True
        threading.Thread(target=server.serve_forever, daemon=True).start()
        with socket.create_connection(ADDRESS, timeout=12) as conn:
            raw = [probe(conn) for _ in range(count)]
        baseline = statistics.median(raw)
        emit = lambda **row: print(json.dumps(row), flush=True)
        emit(profile='loopback', warm=raw, seed=SEED)
        command('tc', 'qdisc', 'add', 'dev', 'lo', 'root', 'handle', '1:', 'prio', 'bands', '3',
                'priomap', *(['2'] * 16))
        try:
            for i, port in enumerate(('src_port', 'dst_port'), 1):
                command('tc', 'filter', 'add', 'dev', 'lo', 'parent', '1:', 'protocol', 'ip',
                        'prio', str(i), 'flower', 'ip_proto', 'tcp', port, str(PORT), 'classid', f'1:{i}')
            for name in names:
                if name == 'S7':
                    shape(WAVE[0], baseline)
                    with socket.create_connection(ADDRESS, timeout=12) as conn:
                        start = CLOCK()
                        for params in WAVE:
                            shape(params, baseline, 5)
                            changed = (CLOCK() - start) / 1e6
                            samples = [probe(conn) for _ in range(4)]
                            emit(profile=name, target=params, start_ms=changed, end_ms=(CLOCK()-start)/1e6,
                                 warm=samples, jitter_ms=5, qdisc=counters())
                    continue
                params = PROFILES[name]
                shape(params, baseline)
                before = counters()
                try:
                    with socket.create_connection(ADDRESS, timeout=12) as conn:
                        warm = [probe(conn) for _ in range(count)]
                        size = 524288
                        download = probe(conn, down=size)
                        upload = probe(conn, up=size)
                    result = dict(warm=warm, download_ms=download, upload_ms=upload, size=size,
                                  new_tcp=[probe() for _ in range(3)])
                    if name in ('S1', 'S4'):
                        with concurrent.futures.ThreadPoolExecutor(3) as pool:
                            start = CLOCK()
                            result['parallel'] = list(pool.map(lambda _: probe(), range(3)))
                            result['wall_ms'] = (CLOCK()-start)/1e6
                    if compete:
                        result['contention'] = contention(count)
                    if groups:
                        result.update(compare(groups, count))
                    after = counters()
                    if len(after) != 2 or any(a['bytes'] <= b['bytes'] for a, b in zip(after, before)):
                        raise RuntimeError('traffic bypassed directional filters')
                    emit(profile=name, target=params, before=before, after=after, **result)
                except OSError as error:
                    emit(profile=name, failure=type(error).__name__, after=counters())
            shape(PROFILES['S1'], baseline)
            with socket.create_connection(ADDRESS, timeout=3) as conn:
                conn.settimeout(.6)
                shape((30, 300, 50, 100), baseline)
                outage = probe(conn)
            shape(PROFILES['S1'], baseline)
            emit(profile='cut', outage=outage, reconnect=probe())
        finally:
            command('tc', 'qdisc', 'del', 'dev', 'lo', 'root')
            emit(profile='restored', new_tcp=probe(), qdisc=counters())
            server.shutdown()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('profiles', nargs='*')
    parser.add_argument('--samples', type=int, default=20)
    parser.add_argument('--contention', action='store_true', help='S1/S4 warm small TCP with and without a competing download')
    parser.add_argument('--compare', nargs=2, metavar=('BASE', 'CANDIDATE'))
    args = parser.parse_args()
    if args.contention and (args.compare or set(args.profiles) - {'S1', 'S4'}):
        parser.error('contention requires S1/S4 and no separate comparison')
    groups = sequences(args.compare or [])
    choices = [*PROFILES, 'S7']
    if not 1 <= args.samples <= 100 or set(args.profiles) - set(choices):
        parser.error('expected S1–S7 and 1–100 samples')
    # Always create the namespaces in this process. No user-selectable device or bypass flag.
    original = os.stat('/proc/self/ns/net').st_ino
    uid, gid = os.getuid(), os.getgid()
    os.unshare(os.CLONE_NEWUSER)
    for name, value in [('setgroups', 'deny'), ('uid_map', f'0 {uid} 1'), ('gid_map', f'0 {gid} 1')]:
        with open('/proc/self/' + name, 'w') as out:
            out.write(value)
    os.unshare(os.CLONE_NEWNET)
    if os.stat('/proc/self/ns/net').st_ino == original or socket.if_nameindex() != [(1, 'lo')]:
        raise SystemExit('isolation unavailable')
    print(json.dumps({'run': uuid.uuid4().hex, 'surface': 'isolated-linux-tcp'}), flush=True)
    command('ip', 'link', 'set', 'lo', 'up', 'mtu', '1500')
    calibrate(args.profiles or (['S1', 'S4'] if args.contention else choices), args.samples, groups, args.contention)


if __name__ == '__main__':
    main()
