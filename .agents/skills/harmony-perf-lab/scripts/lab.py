"""Run from the repository root. No device operation without explicit flags."""
import argparse
from contextlib import contextmanager
import fcntl
import html
import json
import math
import os
from pathlib import Path
import re
import secrets
import signal
from statistics import median
import sys
import tempfile
import time

from build import (HOME, ROOT, Failure, PYTHON, build, configure, digest, require, run, stage)
from device import Device, ORDER, COUNTS


@contextmanager
def exclusive(folder):
    with (folder / 'lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Failure('lab-busy') from None
        yield


def write(path, data):
    tmp = path.with_suffix('.new')
    tmp.write_text(data)
    tmp.replace(path)


def check(mode, record):
    jobs = [('hap-tests', [*PYTHON, '-m', 'unittest', 'discover', '-s', 'tests',
                            '-p', 'test_mobile_harmony_build.py'])]
    if mode == 'quick':
        jobs += [('arkts', ['node', '--test', 'tests/harmony-network.test.cjs'])]
    if mode == 'release':
        tests = sorted((ROOT / 'tests').glob('harmony*.test.cjs'))
        require(tests, 'missing-tests')
        jobs += [('go', ['go', 'test', '-count=1', '-mod=readonly', './...']),
                 ('arkts', ['node', '--test', *tests]),
                 ('backend', [*PYTHON, 'scripts/test-backend.py', '--source-only']),
                 ('desktop', ['npm', 'run', 'test:desktop']),
                 ('boundaries', ['npm', 'run', 'test:boundaries']),
                 ('notes', ['npm', 'run', 'verify-notes']),
                 ('replay', ['node', 'scripts/perf/replay.cjs', '--check'])]
    for name, command in jobs:
        start = time.monotonic()
        output = run(name, command, cwd=ROOT / 'mobile/harmony/tsnet' if name == 'go' else ROOT, timeout=1200)
        if name in ('arkts', 'desktop', 'replay'):
            require(output, name + '-empty')
        record['checks'][name] = round(time.monotonic() - start, 2)


def summarize(records):
    stats = []
    for index in range(8):
        runs = [r for r in records if r['index'] == index]
        if not runs:
            continue
        pairs, failures = [], 0
        for row in runs:
            reads = [v for v in row['samples'] if v[0] == 'read']
            failures += sum(r[3] != 3 for r in reads)
            for i in range(1, len(reads), 2):
                a, b = sorted(reads[i-1:i+1], key=lambda r: r[2])
                if a[3] == b[3] == 3:
                    pairs.append((a[4], b[4]))
        n = len(pairs)
        stats.append(['S' + str(index) if index else 'W0', n, failures, len(runs)*COUNTS[index]-n,
                      *[median(col) for col in zip(*pairs)]])
        if not n:
            stats[-1].extend(['—', '—'])
        stats[-1].append(median(a-b for a, b in pairs) if n else '—')
        stats[-1].extend([sorted(col)[math.ceil(.95*n)-1] for col in zip(*pairs)] if n >= 20 else ['—', '—'])
    return stats


def report(folder, state):
    write(folder / 'state.json', json.dumps(state, ensure_ascii=False, indent=2))
    def row(values, tag='td'):
        return '<tr>' + ''.join(f'<{tag}>{html.escape(str(v))}</{tag}>' for v in values) + '</tr>'
    table = row(['档位', '成功对', '失败组', '未配成对', '新建 P50', '复用 P50', '配对节省 P50',
                 '新建 P95', '复用 P95'], 'th')
    table += ''.join(row(r) for r in summarize(state['records']))
    events = ''.join(row([a['status'], a['seconds'], a.get('restore', '—'),
                           ', '.join(a['checks']), ', '.join(b['variant'] + (' 命中' if b['hap_hit'] else ' 构建')
                           for b in a['builds'])]) for a in state['attempts'])
    write(folder / 'report.html', f"""<!doctype html><html lang="zh"><meta charset="utf-8">
<meta name="viewport" content="width=device-width"><title>鸿蒙配对回归</title>
<style>body{{font:16px/1.6 system-ui;margin:4%;color:#183345}}table{{border-collapse:collapse}}
td,th{{padding:.45rem .7rem;text-align:right;border-bottom:1px solid #cfdde2}}th{{background:#edf6fa}}</style>
<h1>鸿蒙配对回归 · {html.escape(state['mode'])}</h1><table>
{row(['本轮状态','秒','恢复普通包','通过检查','构建缓存'],'th')}{events}</table>
<h2>同包三次身份读取（毫秒）</h2><table>{table}</table>
<p>W0 为设备原始网络，S1–S7 为隔离模拟，S7 动态变化。真实路径未知。少于 20 对不显示 P95。
仅计入成对成功时延，配对节省按各对作差再取中位数。失败与补测均保留。空表表示未取得可解析数据。</p>
<p>该测试未覆盖业务发送、模型、正文绘制、真实蜂窝或实际中继。各次构建摘要、计时与数字样本见同目录 state.json。</p></html>""")


def matrix(device, normal, pairs, key, state, attempt, save):
    completed = {r['slot'] for r in state['records'] if r['complete'] and r['slot'] >= 0}
    slots = [i for i in range(len(ORDER)) if i not in completed]
    order = ''.join(ORDER[i] for i in slots)

    def accept(seq, row):
        row.update(slot=slots[seq-1] if 0 < seq <= len(slots) else -1,
                   attempt=len(state['attempts']), seq=seq)
        state['records'].append(row)
        save()
    attempt['restore'] = 'pending'
    save()
    device.install(pairs)
    try:
        device.measure(order, accept, key)
        current = [r for r in state['records'] if r['attempt'] == len(state['attempts'])]
        require(len(current) == len(order) + 2 and all(r['complete'] for r in current), 'partial-pairs')
    finally:
        attempt['restore'] = 'unconfirmed'
        save()
        device.install(normal)
        attempt['restore'] = 'verified'
        save()


def execute(args, folder, state, attempt, save):
    if not args.resume:
        check(args.mode, attempt)
    if args.check_only:
        with tempfile.TemporaryDirectory(dir=HOME) as tmp:
            stage(Path(tmp), True, secrets.token_hex(16))
        return
    cache = HOME / 'cache'
    cache.mkdir(exist_ok=True)
    keyfile = cache / 'launch-key'
    if not keyfile.exists():
        write(keyfile, secrets.token_hex(16))
    key = keyfile.read_text()
    with tempfile.TemporaryDirectory(dir=HOME) as tmp:
        work = Path(tmp)
        config = configure(work)
        for variant in ['normal'] + (['pairs'] if args.mode != 'quick' else []):
            start = time.monotonic()
            hap, meta, details = build(work / variant, variant == 'pairs', cache, config, args.fresh, key)
            details['seconds'] = round(time.monotonic() - start, 2)
            attempt['builds'].append(details)
            if variant == 'normal':
                normal = hap
            else:
                pairs = hap
            save()
        require(len({b['source'] for b in attempt['builds']}) == 1, 'source-changed-during-build')
        if not args.device:
            return
        device = Device(meta)
        if args.mode == 'quick':
            device.install(normal)
            return
        context = digest(*[b['sha256'] for b in attempt['builds']], device.target, *device.current[:2],
                         os.environ['HPL_CONTEXT'], Path(__file__), Path(__file__).with_name('device.py'))
        require(state.setdefault('context', context) == context, 'resume-context')
        matrix(device, normal, pairs, key, state, attempt, save)


def main():
    if sys.argv[1:2] == ['stream']:
        import subprocess
        return subprocess.call([*PYTHON, ROOT / 'scripts/perf/stream/run.py', *sys.argv[2:]])
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=['quick', 'matrix', 'release'])
    parser.add_argument('--check-only', action='store_true', help='host checks and disposable injection only')
    parser.add_argument('--device', action='store_true', help='authorize replacement on the selected device')
    parser.add_argument('--idle-confirmed', action='store_true', help='tasks, inputs and dedicated device checked')
    parser.add_argument('--fresh', action='store_true', help='ignore HAP and tsnet cache')
    parser.add_argument('--resume', metavar='RUN_ID')
    args = parser.parse_args()
    require(args.device == args.idle_confirmed and not (args.device and args.check_only), 'device-flags')
    require(not args.resume or (args.device and not args.fresh and args.mode != 'quick'
            and re.fullmatch('[a-f0-9]{16}', args.resume)), 'resume-flags')
    if args.device:
        require(os.getenv('HPL_TARGET', '').strip(), 'missing-target')
    if args.device and args.mode != 'quick':
        require(os.getenv('HPL_CONTEXT', '').strip(), 'missing-context')
    os.umask(0o077)
    HOME.mkdir(parents=True, exist_ok=True)
    require(not HOME.is_symlink() and not HOME.stat().st_mode & 0o077, 'lab-permissions')
    with exclusive(HOME):
        folder = HOME / (args.resume or secrets.token_hex(8))
        if args.resume:
            state = json.loads((folder / 'state.json').read_text())
            require(state['mode'] == args.mode and 'context' in state and state['attempts'][-1]['status'] != 'passed'
                    and state['attempts'][-1].get('restore') == 'verified', 'resume-unsafe')
        else:
            folder.mkdir()
            state = dict(mode=args.mode, attempts=[], records=[])
        started = time.monotonic()
        attempt = dict(status='running', checks={}, builds=[], device=args.device, check_only=args.check_only)
        state['attempts'].append(attempt)
        def save():
            attempt['seconds'] = round(time.monotonic() - started, 2)
            report(folder, state)
        save()
        try:
            execute(args, folder, state, attempt, save)
            attempt['status'] = 'passed'
        except (Exception, KeyboardInterrupt) as error:
            attempt['status'] = str(error) if isinstance(error, Failure) else type(error).__name__
        finally:
            save()
        print(json.dumps(dict(run=folder.name, status=attempt['status'], seconds=attempt['seconds'],
                              device=args.device, checks=len(attempt['checks']), restore=attempt.get('restore'),
                              hap_hits=sum(b['hap_hit'] for b in attempt['builds']),
                              pairs=sum(r[1] for r in summarize(state['records'])),
                              report=str((folder / 'report.html').relative_to(ROOT)))))
        return int(attempt['status'] != 'passed')


def interrupt(*_):
    raise KeyboardInterrupt


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, interrupt)
    try:
        sys.exit(main())
    except (Exception, KeyboardInterrupt) as error:
        print(json.dumps({'status': str(error) if isinstance(error, Failure) else type(error).__name__}))
        sys.exit(1)
