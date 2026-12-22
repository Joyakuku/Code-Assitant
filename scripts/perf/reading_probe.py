"""Render the current debug app's numeric reading events. No remote listener or raw log file."""
import argparse
from collections import Counter
from html import escape
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
EVENTS = {
    1: ('诊断开始', ''), 2: ('打开对话', ''), 3: ('只读预览', '行数'), 4: ('在线页就绪', '行数'),
    5: ('挂载阅读器', '有预览 侧聊'), 6: ('卸载阅读器', '行数'), 7: ('列表更新', '旧行 新行 换行 复用过程'),
    8: ('过程分段', '显示序号 总操作 已取 分段'), 9: ('行高变化', '显示序号 旧高 新高 跟随'),
    10: ('立即追底', '首次定位 首行 总行'), 11: ('视口变化', '旧高 新高'),
    12: ('帧布局', '首行 顶部 行高 滚动量'), 13: ('正文可见', '显示序号 预览 首行'),
    14: ('保留已读正文', '原行数 新行数'), 15: ('本次缺页', ''),
    16: ('正文投影', '协商 过程组 纯操作组 截断行'), 17: ('请求详情', '显示序号 纯操作 展开轮次 总操作'),
    18: ('记录差异', '新键 正文变化 版本变化 状态变化'),
    19: ('可见行移位', '旧序 新序 显示序号 跟随'),
    28: ('手动开合', '显示序号 展开 子组 跟随'),
    29: ('帧归属', '显示序号 跟随 手势 问答'),
    30: ('阅读核验', '结果 原行数 跟随 主动'),
    31: ('活动轮缺口', '页行数 本轮行数 跳过前缀 跟随'),
}
for i, title in enumerate(['身份', '成员', '最近页', '过程页', '正文块', '版本复核', '历史页', '范围核验']):
    EVENTS[20+i] = (title, '毫秒 响应码 字节')
ROW = re.compile(r'\bRL1,(\d{1,13},\d{1,9},\d{1,2}(?:,-?\d{1,13}){4})\s*$')


def parse(lines):
    rows = []
    for line in lines:
        if 'ReadingProbe' not in line or not (m := ROW.search(line)):
            continue
        row = tuple(map(int, m[1].split(',')))
        if row[2] not in EVENTS or (rows and row[0] < rows[-1][0]):
            continue
        if row[2] == 1:
            rows.clear()
        rows.append(row)
    return rows[-4000:]


def merge(rows, batch):
    if not rows or not batch:
        return (rows or batch)[-4000:]
    if batch[0][2] == 1 and batch[0][0] > rows[-1][0]:
        return batch[-4000:]
    # Keep distinct events with identical millisecond stamps, including
    # repeated callbacks from different cells. Only deduplicate the overlap.
    at = rows[-1][0]
    tail = Counter(row for row in rows if row[0] == at)
    extra = []
    for row in batch:
        if row[0] < at:
            continue
        if row[0] == at and tail[row]:
            tail[row] -= 1
            continue
        extra.append(row)
    return (rows + extra)[-4000:]


def collect(target, seconds=0):
    if not 0 <= seconds <= 180:
        raise ValueError('采样时长应为 0 到 180 秒')
    if not target or not re.fullmatch(r'[A-Za-z0-9_.:-]{1,128}', target):
        raise ValueError('请指定唯一的 HDC 设备')
    def shell(*args):
        return subprocess.check_output(['hdc', '-t', target, 'shell', *args], timeout=15,
                                       stderr=subprocess.DEVNULL).decode(errors='replace').splitlines()
    bundle = json.loads((ROOT/'mobile/harmony/AppScope/app.json5').read_text())['app']['bundleName']
    def pid():
        matches = [s[0] for line in shell('ps', '-A', '-o', 'PID,NAME') if len(s := line.split()) == 2
                   and s[1] == bundle and s[0].isdigit()]
        if len(matches) != 1:
            raise ValueError('目标应用未运行或进程不唯一')
        return matches[0]
    current = pid()
    deadline = time.monotonic() + seconds
    rows = []
    while True:
        batch = parse(shell('hilog', '-t', 'app', '-P', current, '-T', 'ReadingProbe', '-x'))
        if pid() != current:
            raise ValueError('读取中途进程变化，请重新采样')
        rows = merge(rows, batch)
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return rows
        time.sleep(min(2, remaining))


def summarize(rows):
    counts = Counter(r[2] for r in rows)
    aggregates = {}
    for at, run, code, *args in rows:
        item = aggregates.setdefault(run, {})
        if code == 2:
            item['open'] = at
        if code in (3, 4, 13) and 'open' in item:
            item.setdefault({3: 'previewMs', 4: 'readyMs', 13: 'visibleMs'}[code], at - item['open'])
    return dict(events=len(rows), frames=counts[12], mounts=counts[5], unmounts=counts[6],
                reads=sum(counts[i] for i in range(20, 28)),
                recent=counts[22], process=counts[23], resets=sum(r[2] == 7 and r[3] > 0 and r[6] == -1 for r in rows),
                resizes=sum(r[2] == 9 and r[4] > 0 for r in rows),
                opens=[{k: v for k, v in item.items() if k != 'open'} for item in aggregates.values() if 'open' in item])


def anchor_samples(group, origin):
    """Pair a shifted anchor only across a single observed list patch."""
    result = []
    last = pending = None
    patched = False
    for i, (at, _, code, x, y, z, w) in enumerate(group):
        if code in (2, 5, 6, 11, 28) or (code == 7 and w == -1) or (code == 29 and z):
            last = pending = None
        elif code == 19:
            # A first index can be one frame behind layout. Require both
            # the coordinate and the actual displayed cell before the shift.
            pending = None
            if last and (last['index'], last['cell'], last['following']) == (x, z, w):
                pending = (at, y if y >= 0 else x, last)
            patched = False
        elif code == 7:
            if patched:
                pending = None
            patched = True
            last = None
        elif code == 29 and i and group[i-1][2] == 12:
            ms, _, _, index, top, height, _ = group[i-1]
            if pending and (w, y) != (pending[2]['question'], pending[2]['following']):
                pending = None
            if height <= 0 or x <= 0:
                continue
            last = dict(ms=ms, index=index, cell=x, top=top, edge=top+height, question=w, following=y)
            if pending and patched and pending[1] == index:
                change, _, old = pending
                result.append(dict(atMs=change-origin, gapMs=ms-old['ms'], sameCell=x == old['cell'],
                                   topDelta=top-old['top'], edgeDelta=top+height-old['edge']))
                pending = None
    return result


def diagnose(rows):
    """Locate candidates on the HTML timeline without inferring their cause."""
    groups = {}
    for row in rows:
        groups.setdefault(row[1], []).append(row)
    result = []
    for run, group in groups.items():
        counts = summarize(group)
        item = dict(run=run, recent=counts['recent'], process=counts['process'],
                    detailRequests=0, resets=counts['resets'], peakNewKeys=None,
                    peakChanged=None, heightReturns=[], anchorShifts=[], toggles=[], frameChanges=[],
                    validations=[], viewportReturns=[], partialWindows=[],
                    anchorSamples=anchor_samples(group, rows[0][0]))
        frame = viewport = None
        heights = {}
        for at, _, code, x, y, z, w in group:
            elapsed = at - rows[0][0]
            if code in (2, 5, 6) or (code == 7 and w == -1):
                heights.clear()
                frame = viewport = None
            if code == 31:
                item['partialWindows'].append(dict(atMs=elapsed, size=x, active=y, skipped=z, following=w))
            elif code == 30:
                item['validations'].append(dict(atMs=elapsed, result=x, size=y, following=z, explicit=w))
            elif code == 11:
                if viewport and min(x, y) > 0 and x != y and viewport[1:] == (y, x):
                    item['viewportReturns'].append(dict(atMs=elapsed, startMs=viewport[0], height=y, via=x))
                viewport = (elapsed, x, y)
            elif code == 19:
                item['anchorShifts'].append(dict(atMs=elapsed, oldIndex=x, newIndex=y, cell=z, following=w))
            elif code == 28:
                heights.pop(x, None)
                item['toggles'].append(dict(atMs=elapsed, cell=x, opened=y, subgroup=z, following=w))
            elif code == 12:
                # An index may lag a frame. Report a candidate, never an inferred
                # gesture or a claim that the same cell actually moved on screen.
                if (frame and 0 <= at - frame[0] <= 100 and x == frame[1] and w == frame[4]
                        and y != frame[2] and z != frame[3] and min(z, frame[3]) > 0):
                    item['frameChanges'].append(dict(atMs=elapsed, index=x, offset=w,
                                                     before=frame[2:4], after=[y, z]))
                frame = [at, x, y, z, w]
            elif code == 17:
                item['detailRequests'] += 1
            elif code == 9:
                if y <= 0 or z <= 0:
                    heights.pop(x, None)
                elif y != z:
                    if heights.get(x) == (z, y):
                        item['heightReturns'].append({'atMs': elapsed, 'cell': x, 'from': z, 'via': y})
                    heights[x] = (y, z)
            elif code == 18 or (code == 7 and x > 0 and w != -1):
                field, count = ('peakNewKeys', x) if code == 18 else ('peakChanged', z)
                if count > 0 and (item[field] is None or count > item[field]['count']):
                    item[field] = {'atMs': elapsed, 'count': count}
        result.append(item)
    return result


def render(rows):
    report = summarize(rows)
    cards = ''.join(f'<div>{label}<b>{report[name]}</b></div>' for name, label in
                    [('frames', '布局采样'), ('mounts', '挂载'), ('unmounts', '卸载'), ('reads', '只读请求'),
                     ('recent', '最近页'), ('process', '过程页'), ('resets', '整页重载'), ('resizes', '已显示行改高')])
    lines = []
    start = rows[0][0]
    for at, run, code, x, y, z, w in rows:
        name, fields = EVENTS[code]
        data = '　'.join(f'{label} {v}' for label, v in zip(fields.split(), (x, y, z, w)))
        tag = 'net' if 20 <= code <= 27 else 'frame' if code in (12, 29) else 'critical' if code in (6, 10, 14, 15) else 'change'
        if code == 7 and w == -1:
            name, data = '加载整页', f'旧行 {x}　新行 {y}'
        lines.append(f'<tr class="{tag}"><td>+{at-start}</td><td>{run}</td><td>{name}</td><td>{escape(data)}</td></tr>')
    return """<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<title>鸿蒙阅读诊断</title><style>
body{max-width:1050px;margin:36px auto;padding:0 18px;background:#f6f7f8;color:#172735;font:15px/1.7 system-ui}
h1{font-size:28px;margin:0}p{color:#526374}section{display:grid;grid-template-columns:repeat(4,1fr);gap:10px;margin:22px 0}
section div,table{background:white;border-radius:12px}section div{padding:14px}b{font-size:26px;display:block}
table{width:100%;text-align:left;border-collapse:collapse;font-variant-numeric:tabular-nums}th,td{padding:8px;border-bottom:1px solid #e3e8ec}
th{background:#e4eaee;position:sticky;top:0}.critical{color:#9a401a}.net{color:#145f88}.frame{color:#657383}
input:not(:checked)~table .frame{display:none}</style><h1>鸿蒙阅读诊断</h1>
<p>按设备单调时钟排列。布局采样由界面变更触发，单位为 vp。日志可能被系统丢弃，空档不能证明画面消失。此页只保留数值。</p>
<section>""" + cards + """</section><input type="checkbox" id="frames" checked><label for="frames">显示逐帧布局</label>
<table><thead><tr><th>时间 ms</th><th>打开序号</th><th>事件</th><th>观测值</th></tr></thead><tbody>""" + ''.join(lines) + '</tbody></table></html>'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--target', default=os.getenv('HPL_TARGET'))
    parser.add_argument('--seconds', type=int, default=0, help='连续采样秒数，默认仅取当前缓冲')
    parser.add_argument('--diagnose', action='store_true', help='按打开序号定位新键、换行峰值和行高往返')
    args = parser.parse_args()
    try:
        rows = collect(args.target, args.seconds)
    except (OSError, subprocess.SubprocessError, ValueError) as error:
        raise SystemExit(str(error) if isinstance(error, ValueError) else 'HDC 读取失败') from None
    if not rows:
        raise SystemExit('当前进程没有诊断事件，请核对调试包和设备日志权限')
    directory = ROOT/'.local/reading-probe'
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.NamedTemporaryFile('w', encoding='utf-8', suffix='.html', dir=directory, delete=False) as out:
        out.write(render(rows))
    report = summarize(rows)
    if args.diagnose:
        report['diagnostics'] = diagnose(rows)
    print(json.dumps(report, ensure_ascii=False))
    print(out.name)


if __name__ == '__main__':
    main()
