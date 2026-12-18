"""Read one bounded Harmony detailed network journal on stdin. Never echo unknown fields."""
from collections import defaultdict
import json
import re
import sys

TOKEN = r'[a-f0-9]{16}'
NUMBER = r'[0-9]{1,16}'
ROUTES = ('recent|body|older|range|process|watch|auth|sessions|list|side-chat|delivery|send|'
          'message-management|updates|upload|download|preview|draft-upload|reply-request|interrupt-turn|asset|other')
STAGES = ('begin|feedback|saved|verify|verified|claimed|dispatch|receipt|settled|unknown|blocked|'
          'waiting|review|confirmed|submitted|preview|ready|closed|textHit|subscribeStart|firstBytes')
EVENT = re.compile(rf'OP (main|side|check|open|stream) ({STAGES}) op=({TOKEN}) at=({NUMBER})')
REQUEST = re.compile(
    rf'(GET|POST) ({ROUTES}) ([0-9]{{1,3}}) ({NUMBER}) B ({NUMBER}) ms id=({TOKEN}) at=({NUMBER})'
    rf'(?: op=({TOKEN}))?(?: conn=({TOKEN}),([1-9][0-9]{{0,8}}))?'
    rf'(?: rcp_ms=(-?{NUMBER}(?:,-?{NUMBER}){{4}}))?'
    rf'(?: gw_us=({NUMBER}),({NUMBER}),({NUMBER}) B=({NUMBER}),({NUMBER}))?')


def covered(intervals):
    """Elapsed time covered by any request. Do not add overlap twice."""
    total = end = 0
    for left, right in sorted(intervals):
        total += max(0, right - max(left, end))
        end = max(end, right)
    return total


def receive_windows(lines, operations):
    """Full, contiguous seconds only. Active and evicted requests may have no end row."""
    header = re.fullmatch(r'RX1 ([1-9]|[12][0-9]|30)', lines[0])
    if not header or len(lines) != int(header[1])+1:
        raise ValueError('incomplete receive window')
    known = {row['request']: (op, row) for op, group in operations.items() for row in group['requests']}
    bins = []
    totals = defaultdict(int)
    routes = {}
    counts = defaultdict(int)
    maximum = duration = streak = 0
    for line in lines[1:]:
        fields = line.split(' ')
        if not 2 <= len(fields) <= 11 or fields[0] != 'RX' or not re.fullmatch(NUMBER, fields[1]):
            raise ValueError('invalid receive window')
        at = int(fields[1])
        if bins and bins[-1]['start_ms']+1000 != at:
            raise ValueError('not consecutive seconds')
        parts = []
        seen = set()
        for field in fields[2:]:
            match = re.fullmatch(rf'(?:({ROUTES}):({TOKEN})|(overflow))=([1-9][0-9]{{0,14}})', field)
            if not match:
                raise ValueError('invalid receive sample')
            route, token, overflow, raw = match.groups()
            if token in seen or (overflow and len(seen) != 8) or (not overflow and len(seen) >= 8):
                raise ValueError('duplicate or excess source')
            seen.add(token)
            size = int(raw)
            part = dict(route=route or 'overflow', bytes=size)
            if token:
                if routes.setdefault(token, route) != route:
                    raise ValueError('conflicting category')
                part['request'] = token
                counts[token] += size
                if token in known:
                    op, row = known[token]
                    if (row['route'] != route or counts[token] > row['bytes'] or at > row['start_ms']+row['elapsed_ms']
                            or at+1000 <= row['start_ms']):
                        raise ValueError('inconsistent request and receive windows')
                    part['operation'] = op
            parts.append(part)
            totals[part['route']] += size
        total = sum(p['bytes'] for p in parts)
        bins.append(dict(start_ms=at, bytes=total, sources=parts))
        maximum = max(maximum, total)
        streak = streak+1 if total >= 1_000_000 else 0
        duration = max(duration, streak)
    return dict(seconds=len(bins), received_bytes=sum(totals.values()), peak_Bps=maximum,
                peak_start_ms=[b['start_ms'] for b in bins if b['bytes'] == maximum],
                longest_at_least_1_MBps_s=duration, by_route=dict(sorted(totals.items(), key=lambda p: -p[1])),
                windows=bins)


def attribute_windows(run):
    """Use only requests wholly covered by RX. A residual needs exactly one possible overflow bin."""
    bins = run['rcp_receive']['windows']
    if not bins:
        return []
    start = bins[0]['start_ms']
    end = start + len(bins) * 1000
    direct = defaultdict(int)
    allocations = []
    for i, window in enumerate(bins):
        if window['start_ms'] != start + i * 1000:
            raise ValueError('inconsistent window timing')
        amounts = defaultdict(int)
        tokens = set()
        for source in window['sources']:
            route = source['route']
            if route != 'overflow':
                if not re.fullmatch(ROUTES, route):
                    raise ValueError('invalid route category')
                token = source['request']
                tokens.add(token)
                direct[token] += source['bytes']
            amounts[route] += source['bytes']
        if sum(amounts.values()) != window['bytes']:
            raise ValueError('window total mismatch')
        allocations.append((tokens, amounts, defaultdict(int)))
    for group in run['operations'].values():
        for row in group['requests']:
            left = row['start_ms']
            right = left + row['elapsed_ms']
            if left < start or right >= end:
                continue
            token = row['request']
            remaining = row['bytes'] - direct[token]
            if remaining <= 0:
                continue
            candidates = [i for i in range((left-start)//1000, (right-start)//1000+1)
                          if allocations[i][1].get('overflow') and token not in allocations[i][0]]
            if len(candidates) == 1:
                if not re.fullmatch(ROUTES, row['route']):
                    raise ValueError('invalid request category')
                allocations[candidates[0]][2][row['route']] += remaining
    result = []
    for window, (_, amounts, assigned) in zip(bins, allocations):
        overflow = amounts.pop('overflow', 0)
        if sum(assigned.values()) > overflow:
            raise ValueError('request bytes exceed overflow')
        for route, size in assigned.items():
            amounts[route] += size
        result.append(dict(start_ms=window['start_ms'], bytes=window['bytes'], routes=dict(amounts),
                           classified=sum(assigned.values()), unknown=overflow-sum(assigned.values())))
    return result


def analyze(lines):
    operations = defaultdict(lambda: dict(kind=None, stages=[], requests=[]))
    requests = set()
    connections = defaultdict(set)
    skipped = 0
    rx = next((i for i, line in enumerate(lines) if line.startswith('RX')), len(lines))
    lines, windows = lines[:rx], lines[rx:]
    if len(lines) > 96 + int(bool(lines) and lines[0] == '网络诊断 · 详细') or len(windows) > 31:
        raise ValueError('expected one network journal')
    for pos, line in enumerate(lines):
        if line == '网络诊断 · 详细':
            if pos:
                raise ValueError('multiple journal headers')
            continue
        event = EVENT.fullmatch(line)
        if event:
            kind, stage, op, stamp = event.groups()
            group = operations[op]
            if group['kind'] not in (None, kind) or (stage == 'begin' and group['stages']):
                raise ValueError('conflicting operation')
            group['kind'] = kind
            group['stages'].append([stage, int(stamp)])
            continue
        match = REQUEST.fullmatch(line)
        if not match:
            skipped += 1
            continue
        method, route, status, size, elapsed, token, start, op, conn, seq, phases, gw, auth, work, raw, sent = match.groups()
        if token in requests:
            raise ValueError('repeated request id')
        requests.add(token)
        start, elapsed = int(start), int(elapsed)
        row = dict(method=method, route=route, status=int(status), bytes=int(size),
                   start_ms=start, elapsed_ms=elapsed, request=token)
        if phases:
            row['rcp_ms'] = list(map(int, phases.split(',')))
        if gw and 200 <= int(status) < 300:
            # Device endpoints have millisecond resolution. Widen both by
            # one tick. No half-RTT estimate and no cross-operation clock fit.
            a, b, c = int(gw), int(auth), int(work)
            lo = a+b+c-(start+elapsed+1)*1000
            hi = a-(start-1)*1000
            if lo > hi:
                raise ValueError('impossible time bounds')
            row.update(offset_us=[lo, hi], auth_us=b, handler_us=c, raw_bytes=int(raw), encoded_bytes=int(sent))
            if conn:
                if int(seq) in connections[conn]:
                    raise ValueError('duplicate connection sample')
                connections[conn].add(int(seq))
                row.update(handler_connection=conn, sample_index=int(seq))
        operations[op or 'unassigned']['requests'].append(row)
    for op, group in operations.items():
        rows = group['requests']
        intervals = [(r['start_ms'], r['start_ms']+r['elapsed_ms']) for r in rows]
        group['request_union_ms'] = covered(intervals)
        group['received_bytes'] = sum(r['bytes'] for r in rows)
        group['missing_gateway_samples'] = sum('offset_us' not in r for r in rows)
        stages = group['stages']
        begin = next((t for name, t in stages if name == 'begin'), None)
        if begin is not None:
            group['relative_ms'] = [[name, t-begin] for name, t in stages]
        bounds = [r['offset_us'] for r in rows if 'offset_us' in r]
        group['clock'] = 'unavailable'
        if op != 'unassigned' and bounds:
            lo, hi = max(b[0] for b in bounds), min(b[1] for b in bounds)
            span = max(b for _, b in intervals)-min(a for a, _ in intervals)
            if span > 10000:
                group['clock'] = 'split-long-window'
            elif lo > hi:
                group['clock'] = 'inconsistent'
            else:
                group.update(clock='interval', offset_us=[lo, hi], uncertainty_us=(hi-lo)/2)
    result = dict(operations=dict(operations), ignored_lines=skipped, requests=len(requests),
                handler_connections=len(connections), repeated_handler_samples=sum(len(v)-1 for v in connections.values()))
    if windows:
        result['rcp_receive'] = receive_windows(windows, operations)
    return result


if __name__ == '__main__':
    try:
        data = sys.stdin.buffer.read(65537)
        if len(data) > 65536:
            raise ValueError('input too large')
        result = analyze(data.decode('utf8').splitlines())
        if not result['operations'] and 'rcp_receive' not in result:
            raise ValueError('no samples')
        print(json.dumps(result, indent=2))
    except (ValueError, UnicodeError):
        sys.exit('需要同一详细档的最多 96 条网络记录及可选的连续接收窗口。请检查编号、时间和字节是否一致。')
