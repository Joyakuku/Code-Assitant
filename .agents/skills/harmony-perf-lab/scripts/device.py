"""Collect only bounded, numeric rows from the staged read-only experiment."""
import json
import os
import re
import secrets
import time

from build import Failure, require, run

ORDER = '142356677'
COUNTS = (10, 10, 10, 10, 10, 10, 5, 6)
FIELDS = {'cold': 6, 'warm': 6, 'read': 7, 'ip': 6, 'dials': 3}


def parse(rows, index):
    require(rows and rows[-1] == 'ENDLAB', 'incomplete')
    header = re.fullmatch(r'LAB1,([0-7]),([0-9]{1,4})', rows[0])
    require(header and int(header[1]) == index and int(header[2]) <= 3000, 'profile')
    samples = []
    for line in rows[1:-1]:
        name, *values = line.split(',')
        require(name in FIELDS and len(values) == FIELDS[name] and
                all(re.fullmatch(r'-?\d{1,10}', n, re.ASCII) for n in values), 'unexpected-row')
        samples.append([name, *map(int, values)])
    reads = [r for r in samples if r[0] == 'read']
    expected = COUNTS[index]
    require(len(reads) <= expected * 2, 'extra-read')
    for i, (_, pair, reuse, count, elapsed, dials, tls, size) in enumerate(reads):
        require(pair == i // 2 and reuse == ((i // 2 + i % 2) % 2) and
                0 <= count <= 3 and elapsed >= 0 and dials >= -1 and tls >= -1 and size >= 0,
                'pair-order')
    names = [s[0] for s in samples]
    if index:
        require(names == ['read'] * len(reads) + ['dials', 'ip'] and
                all(n >= 0 for row in samples[-2:] for n in row[1:]), 'network-counters')
    else:
        require(names == ['cold'] + ['warm'] * 12 + ['read'] * len(reads)
                and all(row[3] == 200 and row[2] >= 0 for row in samples[:13]), 'calibration')
    complete = len(reads) == 2 * expected and all(row[3] == 3 for row in reads)
    return dict(index=index, base=int(header[2]), samples=samples, complete=complete)


class Collector:
    def __init__(self, token, phases):
        self.prefix = 'PAIR/' + token + '/'
        self.phases = phases
        self.rows = {}
        self.done = False

    def feed(self, output):
        for line in output.splitlines():
            if self.prefix not in line:
                continue
            data = line.split(self.prefix, 1)[1].strip()
            if data == 'done':
                self.done = True
                continue
            require(data != 'blocked', 'page-not-ready')
            match = re.fullmatch(r'(\d{1,2})/(\d{1,2})/([a-zA-Z0-9,\-]{1,160})', data)
            require(match, 'protocol')
            seq, num = int(match[1]), int(match[2])
            require(seq < len(self.phases) and num < 40, 'unexpected-sequence')
            batch = self.rows.setdefault(seq, {})
            require(batch.setdefault(num, match[3]) == match[3], 'conflicting-row')

    def ready(self, seq):
        batch = self.rows.get(seq, {})
        if not batch or len(batch) != max(batch) + 1 or batch[max(batch)] != 'ENDLAB':
            return None
        return parse([batch[i] for i in range(len(batch))], int(self.phases[seq]))


def identity(output, meta):
    # bm dump may prefix the JSON with the bundle name.
    start = output.find('{')
    require(start >= 0, 'package-missing')
    info = json.JSONDecoder().raw_decode(output[start:])[0]
    require(info.get('name', info.get('bundleName')) == meta['bundleName']
            and all(str(info[k]) == str(meta[k]) for k in ('versionName', 'versionCode')), 'installed-version')
    owner = info.get('signatureInfo', {}).get('appId') or info.get('appId')
    require(owner and int(info['installTime']) > 0 and int(info['updateTime']) > 0, 'installed-identity')
    return owner, int(info['installTime']), int(info['updateTime'])


class Device:
    def __init__(self, meta):
        self.meta = meta
        self.bundle = meta['bundleName']
        self.target = os.environ['HPL_TARGET']
        require(self.target and not self.target.startswith('-') and not re.search(r'\s', self.target), 'target')
        self.current = self.inspect()

    def hdc(self, label, *args, timeout=15):
        return run(label, ['hdc', '-t', self.target, *args], timeout=timeout)

    def inspect(self):
        require(run('targets', ['hdc', 'list', 'targets'], timeout=12).splitlines() == [self.target], 'target-count')
        return identity(self.hdc('bundle', 'shell', 'bm', 'dump', '-n', self.bundle), self.meta)

    def install(self, path):
        before = self.inspect()
        require(before == self.current, 'device-changed')
        # A timeout is not proof of failure. Reconcile bm once, never repeat install.
        try:
            result = self.hdc('install', 'install', '-r', str(path), timeout=120)
            success = re.search(r'\bsuccess(?:ful(?:ly)?)?\b', result, re.I) is not None
        except Failure:
            success = False
        after = self.inspect()
        require(before[:2] == after[:2] and after[2] > before[2], 'install-unconfirmed')
        self.current = after
        require(success, 'install-result-unknown')

    def measure(self, order, receive, key):
        token = secrets.token_hex(8)
        phases = '0' + order + '0'
        batch = Collector(token, phases)
        require(self.inspect() == self.current, 'device-changed')
        result = self.hdc('launch', 'shell', 'aa', 'start', '-a', 'EntryAbility', '-b',
                          self.bundle, '--ps', 'perfBatch', key + token + '_' + order)
        require('success' in result.lower(), 'launch')
        seq = 0
        deadline = time.monotonic() + 180
        while time.monotonic() < deadline:
            time.sleep(3)
            batch.feed(self.hdc('collect', 'shell', 'hilog', '-x', '-T', 'BridgePairs'))
            while seq < len(phases):
                record = batch.ready(seq)
                if record is None:
                    break
                receive(seq, record)
                seq += 1
                deadline = time.monotonic() + 125
            if batch.done:
                require(seq == len(phases), 'missing-records')
                return
        raise Failure('batch-timeout')
