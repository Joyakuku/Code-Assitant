"""Run a zero-prompt check in a disposable Web profile. Never read the caller's DSH configuration."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from bridge.clients.deepseek.manual import ManualDeepSeek, export_package
from bridge.clients.manager import DesktopSessions


def verify(home, binding):
    adapter = ManualDeepSeek(binding)
    assert adapter.call('status').get('webProtocol') == 1
    assert adapter.call('list')['sessions'] == []
    folder = home.stat()
    created = adapter.call('create', None, {'id': str(uuid.uuid4()), 'projectDirectory': {
        'cwd': str(home), 'device': folder.st_dev, 'inode': folder.st_ino}})
    sid = created['result']['id']
    assert sid.startswith('session-')
    assert adapter.call('projects')['projects'][0]['workspaceId']
    assert adapter.call('web-watch', sid)['lease']
    assert adapter.call('tasks', sid)['tasks'] == []
    assert 'skills' in adapter.call('catalog', sid, {'section': 'plugins'})
    manager = DesktopSessions(home/'gateway', gateway_running=True)
    try:
        manager.config['enabled'] = {'codex': False, 'deepseek': False, 'claude': False}
        manager.control({'action': 'bind-deepseek-plugin', 'file': str(binding)})
        manager.config['enabled']['deepseek'] = True
        meta = manager.history_sync('deepseek', sid, 'recent', {})['session']
        assert meta['id'] == sid and meta['web']['idle'] and meta['capabilities']['send']
        assert meta['web'].get('sketchV1') is True, '原生 Web 宿主未提供草图排队接口'
        assert meta['capabilities'].get('attachments') is True, '原生 Web 宿主不支持附件'
        assert manager.list_with_activity('deepseek')['sessions'][0]['webProfile']
        account = meta['draftAccountIdentity']
        assert account and manager.call('deepseek', 'catalog', sid, {'section': 'web-models'})['account'] == account
        assert manager.offline_delivery('deepseek', sid, str(uuid.uuid4()), account)['ready']
        modes = manager.call('deepseek', 'access', sid)['modes']
        assert 'read-only' in modes
        payload = {'id': str(uuid.uuid4()), 'webVersion': meta['web']['version'],
                   'webAccount': account, 'mode': 'read-only'}
        result = manager.call('deepseek', 'access', sid, payload)
        assert result['id'] == payload['id'] and result['status'] == 'accepted'
        assert manager.call('deepseek', 'access', sid)['mode'] == 'read-only'
        assert manager.call('deepseek', 'access', sid, payload) == result
    finally:
        manager.close()


def run():
    cli = shutil.which('dsh')
    if not cli or not __debug__:
        raise SystemExit('需要本机 dsh 与启用断言的 Python')
    (ROOT/'.tmp').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT/'.tmp') as tmp:
        home = Path(tmp)
        data = home/'.dsh'
        env = {'PATH': os.environ['PATH'], 'HOME': tmp, 'DSH_HOME': str(data), 'LANG': 'C.UTF-8',
               'DEEPSEEK_API_KEY': 'fixture-only-never-invoke', 'npm_config_offline': 'true',
               'XDG_CONFIG_HOME': str(home/'config'), 'XDG_DATA_HOME': str(home/'data'),
               'XDG_CACHE_HOME': str(home/'cache')}
        bundle = export_package(tmp)
        subprocess.run([cli, 'plugin', '--profile', 'web', 'add', bundle['tarPath']], env=env,
                       cwd=tmp, check=True, timeout=40, stdout=subprocess.DEVNULL)
        folder = data/'profiles/web/codex-mobile-bridge'
        with subprocess.Popen([cli, 'web', '--no-open', '--host', '127.0.0.1', '--port', '0'],
                              env=env, cwd=tmp, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as proc:
            try:
                for _ in range(200):
                    if (folder/'endpoint.json').exists() or proc.poll() is not None:
                        break
                    time.sleep(.1)
                assert (folder/'endpoint.json').exists(), '临时 Web 档案未加载插件'
                verify(home, folder/'binding.json')
            finally:
                proc.terminate()
                try:
                    proc.wait(timeout=6)
                except subprocess.TimeoutExpired:
                    proc.kill()
    print('DSH Web isolated profile, binding, sync, attachment and sketch capabilities, delivery preflight and native permission receipt passed. No model prompt.')


if __name__ == '__main__':
    run()
