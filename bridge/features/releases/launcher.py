"""Small, standalone bootstrap copied beside the user's version directories."""
import hashlib
import json
import os
from pathlib import Path
import sys
import time


def tree_digest(root):
    # Hash the installed tree, including relative paths, rather than trusting
    # an editable version string in a previously extracted directory.
    digest = hashlib.sha256()
    for item in sorted(root.rglob('*'), key=lambda p: p.relative_to(root).as_posix()):
        if item.is_symlink() or item.resolve() != item:
            raise ValueError('版本目录不允许链接')
        if item.is_dir():
            continue
        if not item.is_file():
            raise ValueError('版本目录包含异常文件')
        digest.update(item.relative_to(root).as_posix().encode('utf-8') + b'\0')
        content = hashlib.sha256()
        with item.open('rb') as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b''):
                content.update(chunk)
        digest.update(content.digest())
    return digest.hexdigest()


def checked_root(base, version):
    root = base / 'versions' / version['sha256']
    if (root.parent != base / 'versions' or root.resolve() != root or not root.is_dir()
            or tree_digest(root) != version['tree']):
        raise ValueError('本机网关版本与验收记录不符')
    return root


def select(base, state, *, management=False):
    # A crash/reboot must not cause a failed candidate to be tried repeatedly.
    # Only the first launcher within this transaction can start it.
    pending = state.get('pending')
    if not management and pending and pending['expires'] > time.time():
        try:
            (base / ('trial-' + pending['id'])).touch(mode=0o600, exist_ok=False)
        except FileExistsError:
            pass
        else:
            return checked_root(base, pending['target']), pending['id']
    if pending and pending.get('stopped'):
        raise ValueError('首次迁移未完成，请在原管理工具运行 recover')
    if state.get('current'):
        return checked_root(base, state['current']), ''
    return Path(state['source']), ''


def main():
    base = Path(__file__).resolve().parent
    state = json.loads((base / 'state.json').read_text(encoding='utf-8'))
    management = sys.argv[1:2] == ['--manage']
    root, trial = select(base, state, management=management)
    if trial:
        os.environ['CODE_ASSITANT_GATEWAY_TRIAL'] = trial
    else:
        os.environ.pop('CODE_ASSITANT_GATEWAY_TRIAL', None)
    if management:
        args = [str(root / 'manage.py'), '--config', state['config'], *sys.argv[2:]]
    else:
        os.chdir(root)
        args = [str(root / 'run.py'), *state['args'], '--config', state['config']]
    command = [state['python'], '-B', *args]
    if os.name == 'nt':
        # subprocess quotes paths containing spaces for CreateProcess.
        import subprocess
        sys.exit(subprocess.call(command))
    os.execv(state['python'], command)


if __name__ == '__main__':
    main()
