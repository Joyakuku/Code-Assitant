"""Local, transactional upgrade coordinator. This code never runs in an HTTP handler."""
import hashlib
import http.client
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import time

from bridge.app.lifecycle import private_json, read_record, request_pairing
from bridge.features.releases import launcher, managed


def control(directory, instance, action, **extra):
    return request_pairing(directory, {'action': 'upgrade-' + action, 'instanceId': instance, **extra}, timeout=12)


def health(port, instance):
    check = http.client.HTTPConnection('127.0.0.1', port, timeout=2)
    try:
        check.request('GET', '/api/health')
        reply = check.getresponse()
        body = json.loads(reply.read(16384))
        if (reply.status != 200 or body.get('service') != 'codex-mobile-bridge'
                or body.get('instanceId') != instance or body.get('notifications') is not True):
            raise ValueError('本机健康检查与当前实例不一致')
    finally:
        check.close()


def check_mapping(info, directory):
    if sys.platform == 'win32':
        from bridge.platforms.windows.gateway_serve import require_paused
        require_paused()
    else:
        from bridge.platforms.posix.gateway_serve import check_mapping as check
        check(info['origin'], directory / 'serve.sock')


def validate_version(state, version, *, rollback):
    current = state.get('current')
    if current:
        if version['dataSchema'] != current['dataSchema']:
            raise ValueError('新旧数据格式不兼容')
        if not rollback and managed.version_number(version['tag']) <= managed.version_number(current['tag']):
            raise ValueError('已是当前版本或更新版本')
        if rollback and version != state.get('previous'):
            raise ValueError('只能回到本机已验收的上一版本')


def wait_until(predicate, seconds, reason):
    deadline = time.monotonic() + seconds
    while True:
        value = predicate()
        if value:
            return value
        if time.monotonic() >= deadline:
            raise RuntimeError(reason)
        time.sleep(.1)


class Coordinator:
    portable = False

    def __init__(self, config):
        self.config = config.resolve()
        self.directory = self.config.parent
        self.base = self.directory / 'managed'
        self.file = self.base / 'state.json'
        self.boot = self.base / 'launch.py'
        self.record = self.directory / 'gateway-control.json'
        self.service = None
        self.process = None

    def state(self):
        if not self.file.exists():
            return {}
        state = read_record(self.file)
        if not isinstance(state, dict) or state.get('config') != str(self.config):
            raise ValueError('管理记录无效或未使用原配置路径')
        return state

    def inspect(self):
        record = read_record(self.record)
        if not record or not record.get('managedUpgrade'):
            raise ValueError('网关未启动或是旧版，请先按迁移说明启动支持升级的源码版')
        instance = record['instanceId']
        info = control(self.directory, instance, 'status')
        local = self.portable and info.get('autoServe') and info.get('localOnly') and not info.get('origin')
        if not (info['ready'] or local) or read_record(self.record) != record:
            raise ValueError('当前实例未就绪')
        health(info['port'], instance)
        return dict(info, instance=instance, pid=record['pid'])

    def stopped(self, source, service_name, argv, origin, port, serve_port):
        """Bootstrap an existing, explicitly stopped legacy deployment.

        There is no safe remote drain protocol in that version. Refuse to
        stop or signal it; check for its original identity before any switch.
        """
        source = source.resolve()
        if not (source / 'run.py').is_file():
            raise ValueError('旧源码目录缺少 run.py')
        if not 1 <= port <= 65535 or serve_port is not None and (not 1 <= serve_port <= 65535 or serve_port == port):
            raise ValueError('请核对原网关端口')
        if self.record.exists() or (self.directory / 'gateway.pid').exists():
            raise ValueError('仍有网关控制记录，请检查旧实例')
        if service_name:
            if sys.platform != 'linux':
                raise ValueError('只有 Linux 支持用户服务')
            from bridge.platforms.linux.gateway_service import UserService
            self.service = UserService(service_name)
            self.service.check_stopped(source)
        if sys.platform != 'win32' and (self.directory / 'serve.sock').exists():
            raise ValueError('旧监听仍存在，请先核对用户服务和套接字')
        for number in (port, serve_port):
            if number is not None:
                with socket.socket() as test:
                    if os.name == 'nt':
                        test.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
                    else:
                        test.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                    test.bind(('127.0.0.1', number))
        auth = read_record(self.directory / 'auth-sessions.json')
        cookie = auth.get('cookieName') if isinstance(auth, dict) else None
        if not isinstance(cookie, str) or not cookie:
            raise ValueError('未找到原网关身份，请检查 --config')
        info = dict(root=str(source), python=sys.executable, argv=argv, instance=None,
                    gateway=hashlib.sha256(cookie.encode()).hexdigest()[:32],
                    origin=origin, port=port, servePort=serve_port)
        check_mapping(info, self.directory)
        return info

    def preflight(self, state, service_name):
        info = self.inspect()
        if info['trial']:
            raise ValueError('上次升级尚未核对，请先运行 recover')
        if state.get('current'):
            expected = launcher.checked_root(self.base, state['current'])
            if (info['root'] != str(expected) or info['argv'] != state['args']
                    or info['gateway'] != state['gateway'] or info['python'] != state['python']):
                raise ValueError('启动参数或网关身份已变化')
        if service_name and state and state.get('service') != service_name:
            raise ValueError('不能更改已登记的服务')
        service_name = state.get('service') or service_name
        if service_name:
            if sys.platform != 'linux':
                raise ValueError('只有 Linux 支持用户服务')
            from bridge.platforms.linux.gateway_service import UserService
            self.service = UserService(service_name)
            self.service.check(info['pid'])
        elif info['systemd'] or info['socketActivation']:
            raise ValueError('请指定 --service 和实际的用户服务名')
        busy = control(self.directory, info['instance'], 'impact')
        if busy:
            raise ValueError('暂缓切换，' + '、'.join(busy))
        check_mapping(info, self.directory)
        return info

    def _stop(self, info, *, abort=False):
        # The local worker binds this command to its instance, closes admission
        # and repeats the work checks before requesting cooperative shutdown.
        if abort:
            control(self.directory, info['instance'], 'abort', trial=info['trial'])
        else:
            control(self.directory, info['instance'], 'stop', expires=time.time() + 9)
        wait_until(lambda: not self.record.exists() or
                   (read_record(self.record) or {}).get('instanceId') != info['instance'],
                   20, '旧网关未确认退出，请核对后运行 recover')
        if self.service:
            wait_until(lambda: self.service.released(info['pid']), 20, '旧服务尚未退出')
        else:
            def released():
                with socket.socket() as probe:
                    return probe.connect_ex(('127.0.0.1', info['port'])) != 0
            wait_until(released, 15, '健康端口仍被占用，未启动其他进程')

    def _start(self, state):
        self.process = None
        if self.service:
            self.service.start()
        else:
            kwargs = ({'creationflags': subprocess.CREATE_NEW_CONSOLE} if os.name == 'nt'
                      else {'start_new_session': True})
            with (self.base / 'startup.log').open('ab') as out:
                self.process = subprocess.Popen([state['python'], '-B', str(self.boot)],
                    cwd=self.base, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT, **kwargs)

    def _verify(self, state, trial=''):
        def started():
            if self.process is not None and self.process.poll() is not None:
                raise RuntimeError('网关启动失败，请核对本机启动日志')
            return self.record.is_file()
        wait_until(started, 30, '网关启动超时')
        info = self.inspect()
        version = state['pending']['target'] if trial else state.get('current')
        expected = str(launcher.checked_root(self.base, version)) if version else state['source']
        fields = dict(trial=trial, gateway=state['gateway'], root=expected, origin=state['origin'],
                      argv=state['args'], python=state['python'])
        changed = [key for key, value in fields.items() if info[key] != value]
        if changed:
            raise ValueError('新实例、私网来源、配置或运行目录不匹配（' + '、'.join(changed) + '）')
        if self.service:
            self.service.check(info['pid'])
        check_mapping(info, self.directory)
        return info

    def recover(self, state):
        pending = state.get('pending')
        if not pending:
            # A lost response after the durable commit must not cause another
            # restart. Complete only the activation of this exact candidate.
            if not state.get('current') or not state.get('activation'):
                raise ValueError('没有待恢复的切换')
            info = self.inspect()
            if (info['instance'] != state['activation']['instance'] or info['gateway'] != state['gateway']
                    or info['root'] != str(launcher.checked_root(self.base, state['current']))):
                raise ValueError('当前实例与待激活版本不符')
            if info['trial']:
                control(self.directory, info['instance'], 'activate', trial=state['activation']['id'])
            private_json(self.file, {k: v for k, v in state.items() if k != 'activation'})
            return
        if state.get('service') and not self.service:
            from bridge.platforms.linux.gateway_service import UserService
            self.service = UserService(state['service'])
        info = None
        if self.record.exists():
            # A trial with a failed HTTP health check must still be abortable
            # via local control. Never stop an unrelated process at this point.
            record = read_record(self.record)
            instance = record['instanceId']
            info = control(self.directory, instance, 'status')
            if self.service:
                self.service.check(record['pid'])
            if info['trial'] == pending['id']:
                self._stop(dict(info, instance=instance, pid=record['pid']), abort=True)
                info = None
            else:
                expected = (str(launcher.checked_root(self.base, state['current']))
                            if state.get('current') else state['source'])
                if info['trial'] or info['root'] != expected or info['gateway'] != state['gateway']:
                    raise ValueError('已存在其他实例，保留现场')
        if not info and self.process and self.process.poll() is None:
            try:
                self.process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                raise ValueError('新进程未确认退出，请核对后运行 recover') from None
        previous = {key: value for key, value in state.items() if key != 'pending'}
        if pending.get('dropin') and self.service.dropin.exists():
            self.service.restore(pending['dropin'])
        private_json(self.file, dict(previous, pending=dict(pending, expires=0)))
        if pending.get('stopped'):
            if info:
                raise ValueError('恢复前发现其他运行实例，请核对状态')
            self.file.unlink()
            return
        if not info:
            self._start(previous)
        self._verify(previous)
        if previous.get('current'):
            private_json(self.file, previous)
        else:
            self.file.unlink()
        self._resume_windows(previous)

    def _resume_windows(self, state):
        if sys.platform == 'win32':
            from bridge.platforms.windows.gateway_serve import foreground
            foreground(state['servePort'])

    def change(self, state, info, version, *, rollback=False):
        validate_version(state, version, rollback=rollback)
        launcher.checked_root(self.base, version)
        if not state:
            state = {'source': info['root'], 'python': info['python'], 'args': info['argv'],
                     'gateway': info['gateway'], 'config': str(self.config), 'origin': info['origin'],
                     'service': self.service.name if self.service else '', 'servePort': info['servePort']}
            source = Path(launcher.__file__).read_bytes()
            with self.boot.open('wb') as output:
                output.write(source)
        else:
            launcher.checked_root(self.base, state['current'])
        stopped = info['instance'] is None
        current = (self.stopped(Path(info['root']), state['service'], info['argv'], info['origin'],
                                info['port'], info['servePort']) if stopped else self.inspect())
        if current != info:
            raise ValueError('确认期间网关实例或参数已改变')
        if self.service and not stopped:
            self.service.check(info['pid'])
        check_mapping(info, self.directory)
        pending = {'target': version, 'id': secrets.token_hex(16), 'expires': time.time() + 70,
                   'stopped': stopped}
        if self.service and not state.get('current'):
            if self.service.dropin.exists():
                raise ValueError('服务已存在同名覆盖配置，请先核对')
            pending['dropin'] = self.service.override(state['python'], self.boot, pending['id'])
        trial = dict(state, pending=pending)
        private_json(self.file, trial)
        try:
            if pending.get('dropin'):
                self.service.configure(pending['dropin'])
            if not stopped:
                self._stop(info)
            self._start(trial)
            candidate = self._verify(trial, pending['id'])
        except BaseException:
            self.recover(trial)
            raise
        # Commit the durable pointer before enabling requests. If the local ACK
        # is lost, status/recover reconciles it; do not repeat the installation.
        committed = dict(state, current=version, previous=state.get('current'))
        private_json(self.file, dict(committed, activation={'instance': candidate['instance'], 'id': pending['id']}))
        control(self.directory, candidate['instance'], 'activate', trial=pending['id'])
        private_json(self.file, committed)
        self._resume_windows(committed)
        return candidate['instance']
