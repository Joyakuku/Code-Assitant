"""Scan Git blobs without displaying matched text. Only local Git plumbing is used."""
from pathlib import Path, PurePosixPath
import hashlib
import json
import ipaddress
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
RULES = {
    "home": r'(?i)(?<![\w])(?:/(?:home|users)/|[a-z]:[\\/]+users[\\/]+)(?!runner(?:admin)?[/\\]|<|\$|\{)[\w.-]+[/\\]',
    "private-host": r'(?i)\b[\w.-]+\.ts\.net\b',
    "email": r'(?i)\b[\w.+-]+@(?!example\.(?:org|com|net)(?![\w.-])|[\w.-]+\.invalid(?![\w.-])|users\.noreply\.github\.com\b)[\w.-]+\.[a-z]{2,}\b',
    "key": r'-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----|\b(?:gh[pousr]_|github_pat_|sk-(?:proj-)?)[A-Za-z0-9_-]{20,}|tskey-(?:auth|api)-[\w-]{12,}',
    "credential": r'''(?i)(?:\bbearer\s+[\w.+/-]{16,}|(?:password|api[_-]?key|access[_-]?token|client[_-]?secret|storePassword|keyPassword)["']?\s*[:=]\s*["'][\w+/=.-]{12,}["'])''',
    "literal": r'(?im)^\s*(?:export\s+)?(?:[a-z0-9_]*_)?(?:api_key|token|password|secret)\s*=\s*[a-z0-9_+/-]{14,}\s*$',
    "ipv6": r'(?i)(?<![\w:])(?:fd[0-9a-f]{2}|fe80):[0-9a-f:]{3,}:[0-9a-f]{1,4}(?![\w:])',
    "device": r'(?i)\b(?:udid|serialno|device[_-]?id|android_id|HPL_TARGET)\b["\x27]?\s*[:=]\s*["\x27]?[a-z0-9-]{12,}\b|(?:[\da-f]{2}:){5}[\da-f]{2}\b',
}
PATTERNS = {name: re.compile(pattern) for name, pattern in RULES.items()}
IP = re.compile(r'(?<![\w.])(?:\d{1,3}\.){3}\d{1,3}(?![\w.])')
EXAMPLES = tuple(map(ipaddress.ip_network, ('192.0.2.0/24','198.51.100.0/24','203.0.113.0/24')))
FORBIDDEN = {'.local','.tmp','.env','key.properties','local.properties','signing','auth.json','credentials.json'}
PRIVATE_SUFFIX = {'.keystore','.jks','.p12','.pfx','.pem','.key','.p7b','.cer','.sqlite','.log','.apk','.hap'}


def candidates(name, raw):
    path = PurePosixPath(name)
    if FORBIDDEN.intersection(path.parts) or path.suffix.lower() in PRIVATE_SUFFIX or (
            path.name.startswith('.env.') and path.name != '.env.example'):
        yield 0, 'private-file'
    if raw.startswith((b'\xff\xfe',b'\xfe\xff')):
        raw = raw.decode('utf-16',errors='replace').encode()
    if b'\0' in raw:
        if name.startswith(('.agents/', '.github/')) or path.name == 'AGENTS.md':
            yield 0, 'binary'
        return
    for i, line in enumerate(raw.decode('utf8', errors='replace').splitlines(), 1):
        for kind, pattern in PATTERNS.items():
            if kind == 'private-host' and not any(
                    not re.search(r'(?:^|\.)(?:example|demo|test)\.ts\.net$', v, re.I)
                    for v in pattern.findall(line)):
                continue
            if pattern.search(line):
                yield i, kind
        for match in IP.finditer(line):
            try:
                addr = ipaddress.ip_address(match[0])
            except ValueError:
                continue
            if not (addr.is_loopback or addr.is_unspecified or any(addr in net for net in EXAMPLES)):
                yield i, 'address'
                break


REVIEW = ROOT / '.agents/governance/fixtures.json'


def fingerprint(name, kind, line):
    return hashlib.sha256((name + '\\0' + kind + '\\0' + line).encode()).hexdigest()


def findings(name, raw):
    lines = None
    for i, kind in candidates(name, raw):
        if i and name != 'issue-draft' and REVIEW.exists():
            if lines is None:
                lines = raw.decode(errors='replace').splitlines()
                reviewed = json.loads(REVIEW.read_bytes())
            if fingerprint(name, kind, lines[i-1]) in reviewed.get(name, []):
                continue
        yield i, kind


def git(*args):
    return subprocess.check_output(['git', *args], cwd=ROOT)


def objects(mode):
    if mode == 'history':
        lines = git('rev-list', '--objects', '--all', '--', '.agents', '.github', 'scripts', '*AGENTS.md', 'docs')
        for row in lines.decode().splitlines():
            oid, _, name = row.partition(' ')
            if name:
                yield oid, name
        return
    if mode == 'staged':
        names = set(git('diff','--cached','--name-only','--diff-filter=ACMRT','-z').decode().split('\0'))
    else:
        names = None
    for row in git('ls-files','--stage','-z').decode().split('\0'):
        if not row:
            continue
        meta, name = row.split('\t', 1)
        perm, oid, stage = meta.split()
        if names is not None and name not in names:
            continue
        if stage != '0' or perm not in ('100644','100755'):
            raise ValueError('unsupported index entry: ' + name)
        yield oid, name


def scan(mode='index', draft=None):
    count = failures = 0

    def inspect(name, raw):
        nonlocal count, failures
        count += 1
        for line, kind in findings(name, raw):
            failures += 1
            if failures <= 80:
                print(f'{name}:{line} [{kind}]')

    if draft:
        inspect('issue-draft', Path(draft).read_bytes())
    else:
        with subprocess.Popen(['git', 'cat-file', '--batch'], cwd=ROOT, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE) as proc:
            for oid, name in objects(mode):
                proc.stdin.write(oid.encode() + b'\n')
                proc.stdin.flush()
                _, kind, size = proc.stdout.readline().split()
                raw = proc.stdout.read(int(size))
                if proc.stdout.read(1) != b'\n':
                    raise ValueError('truncated Git blob')
                if kind == b'blob':
                    inspect(name, raw)
            proc.stdin.close()
            if proc.wait():
                raise ValueError('cannot read Git blobs')
    print(f'{count} files, {failures} findings')
    return failures == 0
