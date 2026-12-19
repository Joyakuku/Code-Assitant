"""Synthetic Linux gateway projections. Run from the source tree to measure."""
import argparse
import json
import math
import os
from pathlib import Path
from statistics import median
import sys
from tempfile import TemporaryDirectory
from time import perf_counter_ns

sys.path.insert(0, str(Path.cwd()))
from bridge.features.sessions import sync
from bridge.features.sessions.model import normalize_state
from bridge.features.sessions.timeline import Timeline, encoded
from bridge.features.workspace.workspace import Workspace


def rss():
    return int(Path('/proc/self/statm').read_text().split()[1]) * os.sysconf('SC_PAGE_SIZE')


def report(name, times, sizes, initial):
    count = len(times)
    print(json.dumps(dict(operation=name, samples=count, p50_ms=median(times),
                          p95_ms=sorted(times)[math.ceil(count * .95) - 1],
                          payload_bytes=median(sizes) if sizes else 0,
                          http_requests=0, rss_delta=rss() - initial)))


def history(turns, count):
    state = {'turns': [
        {'turnId': str(i), 'startedAt': 7, 'model': 'synthetic',
         'status': 'completed' if i < turns - 1 else 'inProgress',
         'items': [{'id': 'q', 'type': 'userMessage', 'content': [{'type': 'text', 'text': f'查看 {i}'}]},
                   {'id': 'a', 'type': 'agentMessage', 'phase': 'final_answer',
                    'text': f'## 内容 {i}\n' + '普通文本与代码段，混合英文。' * 35}]}
        for i in range(turns)]}
    source = normalize_state(state, item_limit=turns * 2)
    timeline = Timeline()
    updates, reads, sizes = [], [], []
    initial = rss()
    known = {}
    for i in range(count + 3):
        source['sequence'] = i
        source['turns'][-1]['messages'][-1]['text'] += str(i)
        start = perf_counter_ns()
        timeline.update(source, limit=turns * 2, conversation=True)
        middle = perf_counter_ns()
        page = sync.read(timeline, 'recent', limit=50, known=known)
        data = encoded(page)
        end = perf_counter_ns()
        assert len(timeline.rows) == turns * 2
        assert page['rows'][-1]['text'] == source['turns'][-1]['messages'][-1]['text']
        known = {row['key']: row['version'] for row in page['index']}
        if i >= 3:
            assert len(page['rows']) == 1
            updates.append((middle - start) / 1e6)
            reads.append((end - middle) / 1e6)
            sizes.append(len(data))
    report(f'update-{turns * 2}', updates, [], initial)
    report(f'recent-{turns * 2}', reads, sizes, initial)


def directory(count):
    Path('.tmp').mkdir(exist_ok=True)
    with TemporaryDirectory(dir='.tmp') as root:
        path = Path(root).resolve()
        for i in range(10000):
            item = path / f'item-{i:06}.txt'
            item.touch()
            os.utime(item, (1700000000, 1700000000))
        workspace = Workspace(path)
        for cold in (True, False):
            initial = rss()
            times, sizes = [], []
            for i in range(count):
                offset = 0 if cold else 200 * (1 + i % 49)
                start = perf_counter_ns()
                page = workspace.listing(offset=offset)
                times.append((perf_counter_ns() - start) / 1e6)
                assert len(page['entries']) == 200 and page['total'] == 10000
                assert page['entries'][0]['name'] == f'item-{offset:06}.txt'
                sizes.append(len(encoded(page)))
            report('directory-first' if cold else 'directory-next', times, sizes, initial)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--samples', type=int, default=20)
    options = parser.parse_args()
    if options.samples < 20:
        parser.error('at least 20 samples are required')
    for size in (25, 250, 600):
        history(size, options.samples)
    directory(options.samples)
