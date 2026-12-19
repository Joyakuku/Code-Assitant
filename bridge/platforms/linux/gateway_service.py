"""Manage a dedicated drop-in for an existing user service. Never enable a unit."""
import os
from pathlib import Path
import re
import subprocess


class UserService:
    def __init__(self, name):
        if not re.fullmatch('[A-Za-z0-9_@.-]+[.]service', name):
            raise ValueError('用户服务名不安全')
        self.name = name
        root = Path(os.environ.get('XDG_CONFIG_HOME', Path.home() / '.config'))
        self.dropin = root / 'systemd' / 'user' / (name + '.d') / '90-code-assitant-managed.conf'

    def command(self, *args):
        return subprocess.run(['systemctl', '--user', *args], check=True, capture_output=True, text=True,
                              timeout=25).stdout.strip()

    def check(self, pid):
        actual = self.command('show', self.name, '--property=MainPID', '--value')
        if actual != str(pid) or self.command('show', self.name, '--property=LoadState', '--value') != 'loaded':
            raise ValueError('用户服务、运行进程或当前用户不匹配')

    def check_stopped(self, source):
        self.check(0)
        if (self.command('show', self.name, '--property=ActiveState', '--value') != 'inactive'
                or Path(self.command('show', self.name, '--property=WorkingDirectory', '--value')) != source):
            raise ValueError('旧服务仍在运行或工作目录不匹配')

    @staticmethod
    def quote(path):
        value = str(path)
        if not Path(value).is_absolute() or any(ord(c) < 32 for c in value):
            raise ValueError('服务路径无效')
        return '"' + value.replace('\\', '\\\\').replace('"', '\\"').replace('%', '%%').replace('$', '$$') + '"'

    def override(self, python, launcher, transaction):
        # WorkingDirectory is parsed as a path, not an ExecStart word.
        return ('# Code Assitant ' + transaction + '\n[Service]\nWorkingDirectory='
                + str(launcher.parent).replace('%', '%%') + '\nExecStart=\nExecStart='
                + self.quote(python) + ' -B ' + self.quote(launcher) + '\n')

    def configure(self, data):
        self.dropin.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with self.dropin.open('x', encoding='utf-8') as out:
            out.write(data)
        try:
            self.command('daemon-reload')
        except BaseException:
            self.restore(data)
            raise
        return data

    def restore(self, expected):
        if self.dropin.read_text(encoding='utf-8') != expected:
            raise ValueError('用户服务配置已变化，保留现场')
        self.dropin.unlink()
        self.command('daemon-reload')

    def released(self, pid):
        return self.command('show', self.name, '--property=MainPID', '--value') != str(pid)

    def start(self):
        self.command('start', self.name)
