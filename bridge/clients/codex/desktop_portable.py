"""Bind a Windows App-owned runtime to verified successors of its own gateway."""
import json
import os
from pathlib import Path
import re
import sys

from bridge.features.releases import portable
from bridge.platforms.windows import local_service
from . import desktop_runtime as runtime
from .desktop_runtime_bundle import bundle_digest, require_matching_bundle

NATIVE = Path('gateway/native/codex-mobile-gateway.exe')
FOLDER = re.compile(r'windows-(v[0-9]+\.[0-9]+\.[0-9]+)-[a-f0-9]{12}')


def data_directory():
    return Path(os.environ['LOCALAPPDATA'])/'Programs/Code-Assitant/.local'


def _pointer(target):
    data = data_directory()
    if (target.parent != data or not FOLDER.fullmatch(target.name) or
            target.resolve(strict=True) != target or not (target/'Code-Assitant.exe').is_file()):
        return None
    record = local_service.read_private_record(data/'portable-current.json')
    if not isinstance(record, dict) or record.get('folder') != target.name:
        return None
    launcher = Path(record['launcher'])
    if launcher.is_absolute() and launcher != target and launcher.resolve() == launcher:
        return launcher


def installation(image):
    if len(image.parents) < 3 or image != image.parents[2]/NATIVE:
        return None
    root = image.parents[2]
    if not (root/'Code-Assitant.exe').is_file():
        return None
    if root.parent != data_directory():
        return root
    return _pointer(root)


def _verified(image, launcher, *, legacy=False):
    if len(image.parents) < 3:
        return False
    target = image.parents[2]
    if (image != target/NATIVE or image.resolve(strict=True) != image or
            _pointer(target) != launcher):
        return False
    release = portable.installed_release(target, legacy=legacy)
    return (release['tag'] == FOLDER.fullmatch(target.name)[1] and
            portable.native_pin(release) == bundle_digest(image.parent) and
            _pointer(target) == launcher)


def successor(config, image):
    """Checked independently by the retained pipe server and by the new gateway."""
    try:
        return _verified(image, Path(config['portableLauncher']))
    except (OSError, KeyError, TypeError, ValueError, RuntimeError):
        return False


def legacy_origin(config, image):
    """Only migrate a valid registration from the original launcher or its private generation."""
    if config.get('portableLauncher') or not config.get('gatewayExecutable'):
        return None
    source = Path(config['gatewayExecutable'])
    if source == image or len(source.parents) < 3 or source != source.parents[2]/NATIVE:
        return None
    launcher = _pointer(image.parents[2])
    if not launcher:
        return None
    old = source.parents[2]
    if old != launcher and (old.parent != data_directory() or not FOLDER.fullmatch(old.name)):
        return None
    if source.resolve(strict=True) != source:
        return None
    require_matching_bundle(runtime._peer_adapter(config), source)
    if _verified(image, launcher, legacy=True):
        return launcher


def migrate(home, previous, launcher, ready):
    """Replace only the retained command and its digests. Keep the dispatcher and registry."""
    from bridge.clients.desktop_app import DesktopApp
    image = Path(sys.executable).resolve(strict=True)
    app, cli = Path(previous['application']), Path(previous['cli'])
    desktop = DesktopApp(app, home)
    desktop.validate(cli)
    root = runtime.directory(home)
    with runtime.initialization_lock(home):
        if runtime.settings(home) != previous or not runtime.launch_registered(home):
            raise ValueError('原登记已变化')
        inputs = runtime.launch_inputs(home, app, cli, registration=True)
        state = runtime.takeover_state(home)
        record = runtime._read(root/'ordinary-launch.json')
        arguments = ['codex-desktop-launch', '--configuration', str(root/'settings.json'), '--']
        if (record['command'] != previous['command'] + arguments or
                record['dispatcher'] != state['installedEnvironment'] or
                any(record.get(k) != v for k, v in previous.items() if k != 'command')):
            raise ValueError('普通启动配置已变化')
        command = runtime.prepare_command(home, cli, registration=True)
        value = dict(previous, command=command, launcher=command[0], gatewayExecutable=str(image),
                     portableLauncher=str(launcher))
        updated = {**record, **value, 'command': command + arguments}
        registered = dict(state, registration=runtime._registration_digest(value),
                          dispatcherDigest=runtime._registration_digest(updated))
        files = {name: (json.dumps(content), 0o600) for name, content in (
            ('settings.json', value), ('ordinary-launch.json', updated), ('takeover.json', registered))}
        if not ready() or desktop.processes():
            return False
        with runtime.exclusive_lock(home, 'runtime'), runtime.exclusive_lock(home, 'ordinary-launch'):
            if (runtime.launch_inputs(home, app, cli, registration=True) != inputs or
                    not runtime.launch_registered(home) or runtime._read(root/'ordinary-launch.json') != record
                    or legacy_origin(previous, image) != launcher or
                    runtime._peer_adapter(value).parent.name != bundle_digest(image.parent)):
                raise ValueError('更新期间登记发生变化')
            if runtime.registration_issue(home) != 'repairRequired' or desktop.processes() or not ready():
                return False

            def check(_):
                if not runtime.launch_registered(home) or runtime.settings(home) != value:
                    raise ValueError('新版登记核验失败')
            runtime._publish_launch(root, value, files, after_publish=check)
            return True
