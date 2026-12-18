"""Transfer only validated, complete, single-attempt device measurements into a local report."""
import argparse
import json
import os
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]


def require(value):
    if not value:
        raise ValueError('unexpected or incomplete lab evidence')


def extract(state, restored, run, gateway, device):
    require(re.fullmatch('[0-9a-f]{16}', run) and re.fullmatch('[0-9a-f]{8}', gateway))
    require(state['mode'] in ('matrix', 'release') and len(state['attempts']) == 1)
    attempt = state['attempts'][0]
    require(attempt['device'] is True and attempt['restore'] == 'verified' and attempt['status'] == 'passed')
    normal, measured = attempt['builds']
    require(normal['source'] == measured['source'] and normal['variant'] == 'normal' and measured['variant'] == 'pairs')
    require(all(re.fullmatch('[0-9a-f]{64}', b['sha256']) for b in [normal, measured]))
    require(normal['sha256'] != measured['sha256'])
    require(any(r.get('after') == run and r.get('controlsRemoved') is True and r.get('disabled') is True
                and r.get('editor') is True for r in restored))
    records = state['records']
    require([r['index'] for r in records] == list(map(int, '0' + device.ORDER + '0')))
    result = dict(gateway=gateway, normal=normal['sha256'], measured=measured['sha256'], verified=True, records=[])
    for seq, row in enumerate(records):
        require(row['seq'] == seq and row['attempt'] == 1 and row['complete'] is True)
        require(type(row['index']) is int and type(row['base']) is int)
        samples = [','.join(map(str, values)) for values in row['samples']]
        data = device.parse([f"LAB1,{row['index']},{row['base']}", *samples, 'ENDLAB'], row['index'])
        require(data['complete'])
        result['records'].append(data)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    parser.add_argument('run')
    parser.add_argument('gateway')
    args = parser.parse_args()
    require(re.fullmatch('[0-9a-f]{16}', args.run))
    sys.path.insert(0, str(ROOT / '.agents/skills/harmony-perf-lab/scripts'))
    import device
    path = ROOT / '.local/harmony-perf-lab' / args.run / 'state.json'
    folder = args.folder / 'matepad-wifi'
    restored = [json.loads(line) for line in (folder / 'restored.jsonl').read_text().splitlines()]
    result = extract(json.loads(path.read_text()), restored, args.run, args.gateway, device)
    out = folder / 'skill-matrix.jsonl'
    require(not out.is_symlink())
    with out.open('a+') as target:
        target.seek(0)
        for line in target:
            if json.loads(line) == result:
                return
        print(json.dumps(result), file=target)


if __name__ == '__main__':
    os.umask(0o077)
    main()
