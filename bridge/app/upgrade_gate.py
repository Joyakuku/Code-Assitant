"""An instance-bound, local maintenance barrier for business and local operations."""
from contextlib import contextmanager
import threading
import time


class UpgradeGate:
    def __init__(self, server, startup, trial='', *, ready=None):
        self.ready = ready
        self.server = server
        self.startup = startup
        self.lock = threading.Lock()
        self.active = 0
        self.trial = trial
        self.draining = False
        self.forwarding = None

    def acquire(self):
        with self.lock:
            if self.draining or self.trial:
                return False
            self.active += 1
            return True

    def release(self):
        with self.lock:
            self.active -= 1

    @contextmanager
    def request(self, path):
        # Existing passive subscriptions close on shutdown. Never count a
        # subscription as a mutation or an open tab would prevent all upgrades.
        if path == '/api/updates':
            with self.lock:
                admitted = not self.draining and not self.trial
            yield admitted
            return
        admitted = self.acquire()
        try:
            yield admitted
        finally:
            if admitted:
                self.release()

    def impact(self):
        server = self.server
        impact = server.bridge.restart_impact(server.harness, upgrade=True)
        if server.streams:
            impact.update(server.streams.restart_impact())
        server.desktop_sessions.assert_upgrade_idle()
        with server.history_transfer.connect() as db:
            if db.execute("SELECT 1 FROM manifests WHERE status='preparing' LIMIT 1").fetchone():
                impact['历史传输'] = True
        tasks = server.mobile_tasks.snapshot(server)
        if not tasks.get('complete'):
            impact['部分任务状态未知'] = True
        if tasks.get('running') or tasks.get('waiting'):
            impact['运行或等待确认的任务'] = True
        with self.lock:
            if self.active:
                impact['正在处理请求或传输'] = True
        # No task IDs, paths or payloads needed for the impact report.
        return sorted(impact)

    def control(self, payload):
        """Only called by the local control worker, never by HTTP."""
        server = self.server
        if payload.get('instanceId') != server.instance_id:
            raise ValueError('网关实例已变化')
        action = payload.get('action')
        if action == 'upgrade-status':
            entries = server.desktop_sessions.navigation_clients() if getattr(server, "desktop_sessions", None) else None
            forwarding = {'autoServe': True, 'serveDetail': self.forwarding.detail,
                          'localOnly': not self.startup.get('origin')} if self.forwarding else {}
            return dict(self.startup, **forwarding, desktopRegistration=True, enabledCount=len(entries) if isinstance(entries, list) else None, gateway=server.auth.gateway_id, trial=self.trial,
                        ready=bool(self.ready and self.ready()))
        if action == 'upgrade-impact':
            return self.impact()
        if action in ('upgrade-activate', 'upgrade-abort'):
            with self.lock:
                if not self.trial or self.trial != payload.get('trial'):
                    raise ValueError('待验版本已变化')
                self.draining = action == 'upgrade-abort'
                self.trial = ''
            return {}
        if action != 'upgrade-stop' or payload.get('expires', 0) < time.time():
            raise ValueError('升级确认已失效')
        with self.lock:
            if self.active or self.draining or self.trial:
                raise ValueError('网关仍有操作进行中')
            self.draining = True
        try:
            busy = self.impact()
            if busy:
                raise ValueError('暂缓切换，' + '、'.join(busy))
            if time.time() > payload['expires']:
                raise ValueError('重新核验超时，已取消切换')
            return {}
        except BaseException:
            with self.lock:
                self.draining = False
            raise
