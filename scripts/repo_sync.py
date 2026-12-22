"""Reviewable distribution of coordination files, runtime locks and accepted host code."""
import hashlib
import json
from pathlib import Path
import re
import subprocess

import gateway_assembly as ga

ROOT = ga.ROOT
MANIFEST = '.agents/governance/manifest.json'
RECEIPT = '.agents/governance/distribution.json'
START, END = '<!-- coordination:start -->', '<!-- coordination:end -->'


def git(*args):
    return ga.git(*args).decode().strip()


def resolve(ref):
    return git('rev-parse', '--verify', '--end-of-options', ref + '^{commit}')


def read(ref, name):
    return ga.git('show', ref + ':' + name)


def owned(ref, host):
    return {k: v for k, v in ga.paths(ref).items() if ga.owner(k) == host}


def bundle(ref):
    cfg = json.loads(read(ref, MANIFEST))
    if cfg['schema'] != 1:
        raise ValueError('unsupported governance schema')
    paths = [*cfg['sharedFiles'], *('.agents/skills/' + k for k in cfg['gatewaySkills'])]
    files = {}
    for line in ga.git('ls-tree', '-rz', ref, '--', *paths).decode().split('\0'):
        if line:
            meta, name = line.split('\t', 1)
            mode, kind, oid = meta.split()
            if kind != 'blob' or mode not in ('100644','100755'):
                raise ValueError('unexpected governance object')
            files[name] = mode, oid
    required = set(cfg['sharedFiles']) | {p+'/SKILL.md' for p in paths[len(cfg['sharedFiles']):]}
    if not required <= files.keys():
        raise ValueError('incomplete governance bundle')
    payload = {name: raw for name, _, raw in ga.blobs(files)}
    index = '# 网关项目技能\n\n' + ''.join(f'- [{k}]({k}/SKILL.md)\n' for k in cfg['gatewaySkills'])
    source = read(ref, '.agents/skills/README.md').decode()
    index += '\n' + '\n'.join(line for line in source.splitlines() if 'https://github.com/' in line)
    payload['.agents/skills/README.md'] = (index + '\n\n## 来源与许可\n' + source.split('## 来源与许可')[-1]).encode()
    return payload


def rules(text, body):
    if START in text or END in text:
        if text.count(START) != 1 or text.count(END) != 1 or text.index(START) > text.index(END):
            raise ValueError('invalid coordination markers')
        before, after = text.split(START)[0], text.split(END)[1]
    else:
        before, after = text.rstrip() + '\n\n', '\n'
    return before + START + '\n' + body.decode() + END + after


def distribution(ref, agents):
    files = bundle(ref)
    receipt = dict(schema=1, source=ref, files={
        k: hashlib.sha256(v).hexdigest() for k,v in sorted(files.items())})
    files[RECEIPT] = (json.dumps(receipt, indent=2)+'\n').encode()
    files['AGENTS.md'] = rules(agents, files['.agents/governance/coordination.md']).encode()
    return files


def check_rules(ref):
    actual = json.loads(read(ref, RECEIPT))
    desired = distribution(actual['source'], read(ref, 'AGENTS.md').decode())
    tree = {}
    for row in ga.git('ls-tree','-rz',ref,'--',*desired).decode().split('\0'):
        if row:
            meta, name = row.split('\t',1)
            mode, kind, oid = meta.split()
            if kind != 'blob' or mode not in ('100644','100755'):
                raise ValueError('invalid distributed file')
            tree[name] = mode, oid
    if {name: raw for name, _, raw in ga.blobs(tree)} != desired:
        raise ValueError('governance drift from pinned source')


def report(host, gateway, main):
    lock = json.loads(read(gateway, 'gateway-core.lock'))
    if lock != ga.core_lock(ga.paths(lock['core']), lock['core'], host):
        raise ValueError('invalid core lock')
    newer = ga.core_lock(ga.paths(main), main, host)
    tracked = git('ls-tree', '--name-only', gateway, '--', RECEIPT)
    changed = True
    if tracked:
        check_rules(gateway)
        changed = json.loads(read(gateway, RECEIPT))['files'] != json.loads(distribution(main,'')[RECEIPT])['files']
    diff = git('diff', '--name-only', lock['core'], main, '--', 'bridge', *sorted(ga.ROOT_FILES))
    changes = [name for name in diff.splitlines() if ga.owner(name) == 'core']
    if tracked:
        receipt = json.loads(read(gateway, RECEIPT))
        print('rules source',receipt['source'][:12])
    print('protocol/API files:',sum(n.startswith(('bridge/api/','bridge/clients/')) for n in changes))
    print(host, 'core', lock['core'][:12], '→', main[:12], 'runtime changed:', newer['tree'] != lock['tree'],
          'rules changed:', changed, 'core files:', len(changes))
    for name in changes[:25]:
        print(' ', name)


def apply(host, branch, ref, part):
    if not re.fullmatch('[0-9a-f]{40}', ref) or resolve(ref) != ref:
        raise ValueError('use a complete commit id')
    expected = 'gateway/' + host
    if branch != ('main' if part == 'mirror' else expected):
        raise ValueError('wrong target branch')
    if git('status', '--porcelain', '--untracked-files=all'):
        raise ValueError('clean worktree required')
    source = expected if part == 'mirror' else 'main'
    if not any(subprocess.run(['git','merge-base','--is-ancestor',ref,base],cwd=ROOT,
                              stderr=subprocess.DEVNULL).returncode == 0
               for base in ('refs/heads/'+source,'refs/remotes/origin/'+source)):
        raise ValueError('source must belong to ' + source)
    files, remove = {}, set()
    if part == 'rules':
        check_rules('HEAD')
        files = distribution(ref, read('HEAD','AGENTS.md').decode())
        remove = set(json.loads(read('HEAD', RECEIPT))['files']) - files.keys()
    elif part == 'core':
        lock = ga.core_lock(ga.paths(ref), ref, host)
        if lock['dataSchema'] != json.loads(read('HEAD','gateway-version.json'))['dataSchema']:
            raise ValueError('review data migration first')
        files['gateway-core.lock'] = (json.dumps(lock, indent=2)+'\n').encode()
    else:
        if json.loads(read(ref, 'gateway-core.lock'))['host'] != host:
            raise ValueError('wrong platform')
        selected = owned(ref, host)
        if not selected:
            raise ValueError('empty host source')
        files = {k: data for k, _, data in ga.blobs(selected)}
        remove = set(owned(resolve('HEAD'),host)) - files.keys()
        files['.agents/governance/mirror-'+host+'.json'] = (json.dumps({'source':ref})+'\n').encode()
    tracked = set(ga.git('ls-files','-z').decode().split('\0'))
    for name in files.keys() | remove:
        path = ROOT/name
        if (not path.resolve().is_relative_to(ROOT) or path.is_symlink() or
                path.resolve() != path or path.exists() and name not in tracked):
            raise ValueError('unsafe destination or local file: ' + name)
    for name, data in files.items():
        path = ROOT/name
        if not path.exists() or path.read_bytes() != data:
            path.parent.mkdir(parents=True,exist_ok=True)
            path.write_bytes(data)
            if part == 'mirror' and name in selected:
                path.chmod(int(selected[name][0],8) & 0o777)
    for name in remove:
        (ROOT/name).unlink()
    print(git('status','--short') or 'already current')
