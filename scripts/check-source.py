"""Check the public Git file set and local Markdown links, without external access."""
from pathlib import Path
import re
import subprocess
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]
files = set(subprocess.check_output(['git', 'ls-files', '-z'], cwd=ROOT).decode().split('\0')) - {''}
required = {
    'LICENSE', 'NOTICE', 'README.md', 'README_EN.md', 'run.py', 'desktop.py', 'mobile/shared/sha256.json',
    'mobile/flutter/pubspec.lock', 'mobile/flutter/THIRD_PARTY_NOTICES.md',
    'mobile/flutter/lib/main.dart', 'mobile/flutter/tool/build_tsnet.sh',
    'mobile/harmony/AppScope/app.json5', 'mobile/harmony/tsnet/go.sum',
    'mobile/harmony/tsnet/input.go', 'mobile/harmony/tsnet/bridge_android.c',
    'mobile/harmony/entry/src/main/ets/pages/Index.ets',
}
errors = [f'Missing {n}' for n in sorted(required - files)]
if any(name.startswith('web/') for name in files):
    errors.append('The retired Web workspace must not be included in source archives.')
blocked = {'.local', '.tmp', '.env', 'node_modules', 'build', 'oh_modules', '.gradle', '.hvigor',
           'local.properties', 'key.properties', '.dart_tool', 'signing', 'google-services.json'}
suffixes = {'.apk', '.hap', '.aab', '.so', '.jks', '.keystore', '.p12', '.pfx', '.p7b', '.pem',
            '.key', '.cer', '.sqlite', '.sqlite3', '.log', '.tgz', '.zip'}
directories = {parent for name in files for parent in (ROOT/name).parents}
anchors = {}
for name in sorted(files):
    path = ROOT / name
    if (blocked.intersection(Path(name).parts) or path.suffix.lower() in suffixes
            or path.is_symlink() or not path.is_file() or path.name.startswith('.env.')):
        errors.append(f'Review file {name}')
        continue
    if path.suffix != '.md' or '/vendor/' in name or name.startswith('.agents/skills/'):
        continue
    text = re.sub(r'```.*?```', '', path.read_text(), flags=re.S)
    for raw in re.findall(r'\]\(([^\s)]+)\)', text):
        if raw.startswith(('https:', 'http:', 'mailto:')):
            continue
        rel, _, anchor = unquote(raw).partition('#')
        target = (path.parent / rel).resolve() if rel else path
        if not target.is_relative_to(ROOT) or (target not in directories and
                                                target.relative_to(ROOT).as_posix() not in files):
            errors.append(f'{name} -> {raw}')
        elif anchor and target.suffix == '.md':
            if target not in anchors:
                body = target.read_text()
                headings = re.findall(r'^#+ (.+)$', body, re.M)
                anchors[target] = {re.sub(r'[^\w -]', '', h.lower()).replace(' ', '-') for h in headings}
                anchors[target].update(re.findall(r'<a id="([^"]+)"', body))
            if anchor not in anchors[target]:
                errors.append(f'{name} -> {raw}')
if errors:
    raise SystemExit('\n'.join(errors))
print(f'Checked {len(files)} tracked files and local document links.')
