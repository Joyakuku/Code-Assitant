"""Coordinate the current host, shared core and mobile without touching other worktrees."""
import argparse
import hashlib
import importlib.util
import zipfile
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile

import gateway_assembly as ga
import repo_privacy
import repo_sync as sync
from repo_sync import ROOT, git, read, resolve


def host_system():
    system = platform.system()
    if system == 'Linux' and ('microsoft' in platform.release().lower() or 'WSL_DISTRO_NAME' in os.environ):
        return 'windows'
    return {'Linux':'linux', 'Windows':'windows', 'Darwin':'macos'}[system]


def lines(host):
    return ('main', 'gateway/'+host, 'mobile')


def worktrees():
    records = ga.git('worktree','list','--porcelain','-z').decode().split('\0\0')
    result = {}
    for record in records:
        fields = dict(item.split(' ', 1) for item in record.split('\0') if ' ' in item)
        if 'branch' in fields:
            result[fields['branch'].removeprefix('refs/heads/')] = Path(fields['worktree'])
    return result


def exists(ref):
    return subprocess.run(['git','show-ref','--verify','--quiet',ref], cwd=ROOT).returncode == 0


def reference(branch):
    for name in ('refs/heads/'+branch, 'refs/remotes/origin/'+branch):
        if exists(name):
            return resolve(name)
    raise ValueError(f'{branch} unavailable, run init')


def init(host, base):
    if git('rev-parse','--is-shallow-repository') == 'true':
        raise ValueError('use a full-history clone')
    branches = lines(host)
    specs = ['+refs/heads/'+b+':refs/remotes/origin/'+b for b in branches]
    git('fetch','--no-tags','--no-recurse-submodules','origin',*specs)
    config = git('config','--local','--get-all','remote.origin.fetch').splitlines()
    if config in (['+refs/heads/*:refs/remotes/origin/*'], specs) or (
            len(config) == 1 and config[0] in specs):
        if config != specs:
            git('config','--local','--replace-all','remote.origin.fetch', specs[0])
            for spec in specs[1:]:
                git('config','--local','--add','remote.origin.fetch',spec)
    else:
        print('Custom fetch configuration preserved. Use init for scoped fetch.')
    current = worktrees()
    for b in branches:
        if b in current:
            print('reuse', b, current[b])
            continue
        path = base / b.replace('/','-') / ROOT.name
        if path.exists() or path.is_symlink():
            raise ValueError('destination occupied for '+b)
        if not exists('refs/heads/'+b):
            git('branch','--track',b,'origin/'+b)
        git('worktree','add',str(path),b)
        print('added', b, path)
    lock = json.loads(read(reference(branches[1]), 'gateway-core.lock'))
    if not re.fullmatch('[0-9a-f]{40}',lock['core']):
        raise ValueError('invalid lock')
    if subprocess.run(['git','cat-file','-e',lock['core']+'^{commit}'],cwd=ROOT,
                      stderr=subprocess.DEVNULL).returncode:
        git('fetch','--no-tags','origin',lock['core'])
    sync.report(host,reference(branches[1]),reference('main'))


def versions(ref, branch):
    if branch != 'mobile':
        return json.loads(read(ref,'gateway-version.json'))['tag']
    android = re.search(r'^version: (.+)$', read(ref,'mobile/flutter/pubspec.yaml').decode(),re.M)[1]
    h = json.loads(read(ref,'mobile/harmony/AppScope/app.json5'))['app']
    return f"Android {android}, HarmonyOS {h['versionName']}+{h['versionCode']}"


def status(host):
    trees = worktrees()
    print('host', host, 'current', git('branch','--show-current') or 'detached', ROOT)
    for b in lines(host):
        try:
            ref = reference(b)
        except ValueError:
            print(b,'not initialized')
            continue
        path = trees.get(b)
        state = 'not checked out'
        if path:
            state = 'modified' if git('-C',str(path),'status','--porcelain') else 'clean'
        tracking = 'origin/'+b
        delta = git('rev-list','--left-right','--count',ref+'...'+tracking) if exists(
            'refs/remotes/'+tracking) else 'unknown'
        print(b,ref[:12],versions(ref,b),state,path or '', 'ahead/behind (cached)',delta)
    print('Native acceptance: see CHANGELOG.md and CI. Unrecorded checks are unknown.')
    if (ROOT/'.tmp/repo-tested.json').is_file():
        result = json.loads((ROOT/'.tmp/repo-tested.json').read_bytes())
        print('Last successful local tests:',result)
    gateway = lines(host)[1]
    if gateway in trees or exists('refs/remotes/origin/'+gateway):
        sync.report(host,reference(gateway),reference('main'))


def include_issue(labels, host):
    platforms = {name for name in labels if name.startswith('platform:')}
    return (not platforms or bool(platforms & {'platform:'+host, 'platform:android','platform:harmony'})
            or bool(labels & {'area:core','area:protocol','area:mobile','area:tooling'}))


def issues(host, query):
    args = ['gh','issue','list','--state','all' if query else 'open','--limit','1000',
            '--json','number,title,labels,state,url']
    if query:
        args.extend(['--search',query])
    rows = json.loads(subprocess.check_output(args,cwd=ROOT,timeout=40))
    for row in rows:
        labels = {item['name'] for item in row['labels']}
        if query or include_issue(labels, host):
            title = ''.join(c for c in row['title'] if c.isprintable())
            if list(repo_privacy.findings('issue-draft',title.encode())):
                title = '[redacted]'
            print(row['state'],row['url'],','.join(sorted(labels)) or '待分类',title)
    if len(rows) == 1000:
        print('Query limit reached. Narrow the search before creating an issue.')


def prepare(host, branch):
    if branch != 'gateway/'+host:
        raise ValueError('run prepare in the current host gateway worktree')
    if git('ls-files','-u'):
        raise ValueError('resolve conflicting edits first')
    source = resolve('HEAD')
    if (ROOT/'gateway-core.lock').is_file() and git('diff','HEAD','--name-only','--','gateway-core.lock'):
        raise ValueError('commit the reviewed core lock locally before assembly')
    tmp = ROOT/'.tmp'
    tmp.mkdir(exist_ok=True)
    dest = Path(tempfile.mkdtemp(prefix='', dir=tmp))/'s'
    ga.assemble(host,source,dest)
    # Rebuild only owned files from the working tree. Release assembly stays commit-only.
    paths = set(ga.git('ls-files','-z','--cached','--others','--exclude-standard',
                       '--','bridge/platforms/'+host).decode().split('\0'))
    owned = sync.owned(source,host)
    for name in sorted(paths | owned.keys()):
        if not name or ga.owner(name) != host:
            continue
        path = ROOT/name
        if path.resolve() != path:
            raise ValueError('linked input: '+name)
        target = dest/name
        if not path.exists():
            target.unlink(missing_ok=True)
        elif name in owned or path.suffix in {'.py','.c','.cpp','.h','.swift','.rs','.toml','.md'}:
            target.parent.mkdir(parents=True,exist_ok=True)
            shutil.copyfile(path,target)
    (dest/'gateway-version.json').write_bytes((ROOT/'gateway-version.json').read_bytes())
    (dest/'DEBUG-ONLY').write_text('Working tree overlay. Never publish.\n')
    print(dest)
    return dest


def verify(host, branch):
    cfg = json.loads((ROOT/sync.MANIFEST).read_bytes())
    agents = (ROOT/'AGENTS.md').read_text(encoding='utf-8')
    body = (ROOT/'.agents/governance/coordination.md').read_text(encoding='utf-8').encode()
    if sync.rules(agents,body) != agents:
        raise ValueError('coordination block differs')
    roles = cfg['gatewaySkills'].copy()
    if (ROOT/'gateway-core.lock').exists():
        lock = json.loads((ROOT/'gateway-core.lock').read_bytes())
        if lock['host'] != host or lock != ga.core_lock(ga.paths(lock['core']),lock['core'],host):
            raise ValueError('host or core lock mismatch')
        sync.check_rules('HEAD')
        files = ga.git('ls-files','-z','--','bridge').decode().split('\0')
        if any(n and ga.owner(n) != host for n in files):
            raise ValueError('foreign or shared implementation on host branch')
    else:
        roles.extend(cfg['mobileSkills'])
    if branch == 'mobile' or os.environ.get('GITHUB_HEAD_REF') == 'mobile':
        if exists('refs/remotes/origin/main'):
            changed = git('diff','--name-only','origin/main...HEAD').splitlines()
            foreign = [n for n in changed if n.startswith(('bridge/', '.github/workflows/'))
                       or n in ('gateway-version.json','scripts/gateway-candidates.json')]
            if foreign:
                raise ValueError('mobile changes outside ownership: '+', '.join(foreign))
    for role in roles:
        if not (ROOT/'.agents/skills'/role/'SKILL.md').is_file():
            raise ValueError('missing skill '+role)
    print('rules, ownership and skills OK', len(roles))


def test(host, branch):
    verify(host,branch)
    run = lambda *cmd: subprocess.run(cmd,cwd=ROOT,check=True)
    py = (sys.executable,'-B')
    run(*py,'-m','unittest','discover','-s','tests','-p','test_repo_coordination.py')
    if (ROOT/'gateway-core.lock').exists():
        ga.contract(prepare(host,branch))
        return
    run(*py,'scripts/check-source.py')
    run(shutil.which('npm') or 'npm','run','verify-notes')
    run(shutil.which('npm') or 'npm','run','test:boundaries')
    if branch != 'mobile':
        for pattern in ('test_gateway_contract.py','test_release_manifest.py','test_release_native.py',
                        'test_session_resume.py','test_managed_gateway.py','test_release_distribution.py','test_release_harmony.py'):
            run(*py,'scripts/test-backend.py','-p',pattern)
    run(*py,'scripts/test-backend.py','--source-only','-p','test_mobile_harmony_build.py')
    run('node','--test','tests/mobile-assets.test.cjs','tests/harmony-private-network.test.cjs',
        'tests/harmony-resources.test.cjs')
    if branch == 'mobile':
        flutter = shutil.which('flutter')
        if flutter:
            subprocess.run([flutter,'test','--no-pub'],cwd=ROOT/'mobile/flutter',check=True)
        else:
            print('SKIP Flutter SDK unavailable')
    print('Device acceptance is separate.')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--host',choices=ga.HOSTS,default=host_system())
    sub = p.add_subparsers(dest='command',required=True)
    for cmd in ('status','doctor','test','prepare','verify'):
        sub.add_parser(cmd)
    sub.add_parser('init').add_argument('--root',type=Path,default=Path(os.environ.get(
        'CODEX_HOME',Path.home()/'.codex'))/'worktrees',help='worktree parent, one directory per branch')
    sub.add_parser('evidence').add_argument('package',type=Path)
    sub.add_parser('issues').add_argument('--search',help='search all platforms and states for duplicates')
    privacy = sub.add_parser('privacy').add_mutually_exclusive_group()
    privacy.add_argument('--staged',action='store_true')
    privacy.add_argument('--history',action='store_true')
    privacy.add_argument('--draft',type=Path)
    update = sub.add_parser('sync')
    mode = update.add_mutually_exclusive_group(required=True)
    mode.add_argument('--check',action='store_true')
    mode.add_argument('--apply',metavar='SHA')
    update.add_argument('--part',choices=('rules','core','mirror'),default='rules')
    args = p.parse_args()
    host, cmd = args.host, args.command
    branch = git('branch','--show-current')
    if cmd == 'init':
        init(host,args.root.expanduser().resolve())
    elif cmd == 'privacy':
        if not repo_privacy.scan('staged' if args.staged else 'history' if args.history else 'index',args.draft):
            raise SystemExit(1)
    elif cmd == 'sync':
        if args.check:
            sync.report(host,reference(lines(host)[1]),reference('main'))
        else:
            sync.apply(host,branch,args.apply,args.part)
    elif cmd == 'evidence':
        file = args.package
        if branch != 'gateway/'+host or git('status','--porcelain') or file.is_symlink():
            raise ValueError('clean matching host branch and regular package required')
        verify(host,branch)
        lock = json.loads(read('HEAD','gateway-core.lock'))
        with zipfile.ZipFile(file) as package:
            info = json.loads(package.read('gateway-host.json'))
            if any(info.get(k) != v for k,v in dict(source=resolve('HEAD'),host=host,
                       arch=lock['arch'],core=lock['core']).items()) or 'DEBUG-ONLY' in package.namelist():
                raise ValueError('candidate source mismatch')
        data = dict(source=resolve('HEAD'),host=host,arch=lock['arch'],core=lock['core'],
                    version=versions('HEAD',branch),size=file.stat().st_size,
                    sha256=hashlib.sha256(file.read_bytes()).hexdigest(),stage='candidate')
        with file.with_suffix('.json').open('x',encoding='utf8') as out:
            json.dump(data,out,indent=2)
    elif cmd == 'issues':
        issues(host,args.search)
    elif cmd == 'doctor':
        status(host)
        verify(host,branch)
        print('Python',platform.python_version(),'shallow',git('rev-parse','--is-shallow-repository'))
        if not importlib.util.find_spec('cryptography') and not (ROOT/'gateway-core.lock').exists():
            print('missing cryptography: activate the environment with requirements-test.txt')
        for exe in ('git','gh','node','npm','go','flutter','hdc','adb','pyinstaller'):
            print(exe,'available' if shutil.which(exe) else 'missing')
    elif cmd == 'status':
        status(host)
    else:
        {'verify':verify,'prepare':prepare,'test':test}[cmd](host,branch)
        if cmd == 'test':
            (ROOT/'.tmp').mkdir(exist_ok=True)
            (ROOT/'.tmp/repo-tested.json').write_text(json.dumps(dict(
                branch=branch,commit=resolve('HEAD'),dirty=bool(git('status','--porcelain')),
                nativeAcceptance='not recorded')))


if __name__ == '__main__':
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, 'reconfigure') and not stream.isatty():
            stream.reconfigure(encoding='utf-8')
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError) as exc:
        raise SystemExit(str(exc)) from None
