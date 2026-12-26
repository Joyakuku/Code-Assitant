"""Bind a Windows App-owned runtime to verified successors of its own gateway."""
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time

from bridge.features.releases import portable
from bridge.platforms.windows import local_service
from . import desktop_runtime as runtime
from .desktop_runtime_bundle import bundle_digest, require_matching_bundle

NATIVE = Path('gateway/native/codex-mobile-gateway.exe')
FOLDER = re.compile(r'windows-(v[0-9]+\.[0-9]+\.[0-9]+)-[a-f0-9]{12}')
_RELOCATION = 'pending-relocation.json'
_CLAIM_WINDOW = 7 * 24 * 3600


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


def _registration(home, previous):
    root = runtime.directory(home)
    state = runtime.takeover_state(home)
    record = runtime._read(root/'ordinary-launch.json')
    arguments = ['codex-desktop-launch', '--configuration', str(root/'settings.json'), '--']
    if (record['command'] != previous['command'] + arguments or
            record['dispatcher'] != state['installedEnvironment'] or
            any(record.get(k) != v for k, v in previous.items() if k != 'command')):
        raise ValueError('普通启动配置已变化')
    return state, record


def _publish(home, previous, value, state, record, ready):
    """Publish the three interdependent records with a private rollback journal."""
    root = runtime.directory(home)
    arguments = record['command'][len(previous['command']):]
    updated = {**record, **value, 'command': value['command'] + arguments}
    registered = dict(state, registration=runtime._registration_digest(value),
                      dispatcherDigest=runtime._registration_digest(updated))
    files = {name: (json.dumps(content), 0o600) for name, content in (
        ('settings.json', value), ('ordinary-launch.json', updated), ('takeover.json', registered))}
    if any(len(raw.encode()) > 4096 for raw, _ in files.values()):
        raise ValueError('新版登记超出 Windows 私有记录长度限制')

    def check(_):
        if (not runtime.launch_registered(home) or runtime.settings(home) != value or
                _registration(home, value) != (registered, updated) or not ready()):
            raise ValueError('新版登记核验失败')

    runtime._publish_launch(root, value, files, after_publish=check)


def registered_image(previous, image, *, allow_successor=False):
    """Accept the original installation or its signed, currently selected successor."""
    source = previous.get('gatewayExecutable')
    if (sys.platform != 'win32' or not getattr(sys, 'frozen', False) or
            not isinstance(source, str) or not Path(source).is_absolute() or
            not image.is_absolute() or image != Path(sys.executable) or image.resolve(strict=True) != image or
            not image.is_file() or image.is_symlink()):
        return False
    if os.path.normcase(source) == os.path.normcase(str(image)):
        return True
    return allow_successor and bool(previous.get('portableLauncher')) and successor(previous, image)


def _plain(path):
    info = path.lstat()
    if (info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT or
            not (stat.S_ISDIR(info.st_mode) or stat.S_ISREG(info.st_mode) and info.st_nlink == 1)):
        raise ValueError('迁移目标包含链接或特殊文件')


def _destination(home, root):
    """Pin a standalone installation; never follow a junction or a shared file."""
    if (not root.is_absolute() or not re.fullmatch('[a-zA-Z]:', root.drive) or root.resolve(strict=True) != root
            or root.is_relative_to(data_directory()) or root.is_relative_to(runtime.directory(home))):
        raise ValueError('需要独立的本机网关安装目录')
    image, tray = root/NATIVE, root/'Code-Assitant.exe'
    for path in (*root.parents, root, image.parent.parent, image.parent, tray):
        _plain(path)
    if not image.is_file() or not (image.parent/'_internal').is_dir() or not tray.is_file():
        raise ValueError('迁移目标缺少完整的网关或托盘')
    for path in image.parent.rglob('*'):
        _plain(path)
    digest = hashlib.sha256()
    with tray.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return dict(target=str(root), native=bundle_digest(image.parent), tray=digest.hexdigest())


def _binding(home, previous):
    # Keep only digests, never copies of the private records or account values.
    state, record = _registration(home, previous)
    files, identities = {}, []
    for name, expected in (('settings.json', previous), ('ordinary-launch.json', record), ('takeover.json', state)):
        snapshot = runtime._snapshot_launch(runtime.directory(home)/name)
        if not snapshot or json.loads(snapshot[-1]) != expected:
            raise ValueError('迁移期间登记已变化')
        files[name] = hashlib.sha256(snapshot[-1]).hexdigest()
        identities.append(snapshot[1])  # reject a replaced record even if its bytes are identical
    for path in (previous['application'], previous['cli'], record['dispatcher']):
        actual = Path(path).resolve(strict=True)
        info = actual.stat()
        if not stat.S_ISREG(info.st_mode):
            raise ValueError('已登记的应用或接入组件已变化')
        identities.append([os.path.normcase(str(actual)), info.st_ino, info.st_size, info.st_mtime_ns])
    return dict(files=files, identity=runtime._registration_digest(identities))


def prepare_relocation(home, source_image, target_root, *, expected_digest):
    """Local installer only, after user approval. The App keeps its writer lock."""
    home, source, target = map(Path, (home, source_image, target_root))
    if (sys.platform != 'win32' or not home.is_absolute() or not source.is_absolute() or
            len(source.parents) < 3 or source != source.parents[2]/NATIVE or
            source.resolve(strict=True) != source or not source.is_file() or
            target.is_relative_to(source.parents[2]) or source.is_relative_to(target)):
        raise ValueError('请核对原网关与新安装目录')
    destination = _destination(home, target)
    if destination['native'] != expected_digest:
        raise ValueError('新安装包与批准的网关摘要不符')
    marker = runtime.directory(home)/_RELOCATION
    with runtime.initialization_lock(home), runtime.exclusive_lock(home, 'ordinary-launch'):
        previous = runtime.settings(home)
        if (not previous or not runtime.launch_registered(home) or
                not (previous.get('gatewayExecutable') and
                     (Path(previous['gatewayExecutable']) == source or successor(previous, source))) or
                previous.get('command') != [previous.get('launcher')] or
                previous.get('portableLauncher') and Path(previous['portableLauncher']) == target):
            raise ValueError('原网关登记无法核验')
        runtime.require_gateway_image(previous, {'image': str(source)})
        if runtime._snapshot_launch(marker) is not None:
            raise ValueError('已有未完成的迁移请求')
        intent = dict(version=1, issued=int(time.time()), **destination, **_binding(home, previous))
        runtime._write(marker, json.dumps(intent))
        if runtime._read(marker) != intent:
            raise ValueError('迁移请求发布后发生变化')
        return runtime._registration_digest(intent)


def cancel_relocation(home, receipt):
    """Cancel only the specific local installer request which supplied this receipt."""
    home = Path(home)
    if sys.platform != 'win32' or not home.is_absolute() or not isinstance(receipt, str):
        return False
    with runtime.initialization_lock(home):
        marker = runtime.directory(home)/_RELOCATION
        snapshot = runtime._snapshot_launch(marker)
        if not snapshot or runtime._registration_digest(json.loads(snapshot[-1])) != receipt:
            return False
        if runtime._snapshot_launch(marker) != snapshot:
            return False
        marker.unlink()
        return True


def _auto_image(image):
    return (sys.platform == 'win32' and getattr(sys, 'frozen', False) and len(sys.argv) == 4 and
            sys.argv[1:3] == ['serve-auto', '--data-dir'] and Path(sys.argv[3]) == data_directory() and
            image == Path(sys.executable) and len(image.parents) >= 3 and image == image.parents[2]/NATIVE)


def pending_relocation(home, image):
    if not _auto_image(image):
        return None
    snapshot = runtime._snapshot_launch(runtime.directory(home)/_RELOCATION)
    if snapshot and json.loads(snapshot[-1]).get('target') == str(image.parents[2]):
        return snapshot


class AdapterRefresh:
    """One immutable startup plan. Preparation never takes the App's writer lock."""
    def __init__(self, home, previous, image, *, relocation=None):
        from bridge.clients.desktop_app import DesktopApp
        self.home, self.previous, self.image = home, previous, image
        self.root = runtime.directory(home)
        self.relocation = relocation
        if relocation is not None:
            self.intent = json.loads(relocation[-1])
            issued = self.intent.get('issued')
            # The deadline governs first binding, not how long the App may stay open.
            if type(issued) is not int or not 0 <= time.time()-issued < _CLAIM_WINDOW:
                raise ValueError('迁移请求已过期或时间无法核验')
        if (not self._authorized() or not runtime.launch_registered(home) or
                runtime.settings(home) != previous or image.is_relative_to(self.root) or
                previous.get('command') != [previous.get('launcher')] or
                not (image.parent/'_internal').is_dir() or (image.parent/'_internal').is_symlink()):
            raise ValueError('原登记与当前网关不匹配')
        adapter = runtime._peer_adapter(previous)
        if adapter.name.casefold() != image.name.casefold():
            raise ValueError('原登记程序已变化')
        self.digest = bundle_digest(image.parent)
        self.current = relocation is None and adapter.parent.name == self.digest
        self.app, self.cli = Path(previous['application']), Path(previous['cli'])
        self.desktop = DesktopApp(self.app, home)
        self.desktop.validate(self.cli)
        self.state, self.record = _registration(home, previous)
        self.inputs = runtime.launch_inputs(home, self.app, self.cli, registration=True)
        self.ordinary = runtime._snapshot_launch(self.root/'ordinary-launch.json')
        self.takeover = runtime._snapshot_launch(self.root/'takeover.json')
        self.value = None
        self.waiting_adapter = False

    def pending(self):
        return self.relocation is None or pending_relocation(self.home, self.image) == self.relocation

    def _authorized(self):
        if self.relocation is None:
            return registered_image(self.previous, self.image, allow_successor=True)
        if not self.pending() or registered_image(self.previous, self.image, allow_successor=True):
            return False
        return self.intent == dict(version=1, issued=self.intent['issued'],
                                   **_destination(self.home, self.image.parents[2]),
                                   **_binding(self.home, self.previous))

    def idle(self, *, waiting_for_exit=False):
        # Do not wait on the native child here. A departed adapter can leave
        # that child behind and only reconcile() may decide its disposition.
        from . import desktop_recovery as recovery
        self.waiting_adapter = False
        try:
            record = recovery._private(self.root/'active.json')
            if record is not None:
                recovery._record(self.home, self.previous, record)
                adapter = record['adapter']
                if os.path.normcase(adapter['image']) != os.path.normcase(self.previous['launcher']):
                    return False
                if not recovery._absent(adapter):
                    self.waiting_adapter = True
                    return False
                if waiting_for_exit and not recovery._absent(record['runtime']):
                    return False
            return not self.desktop.processes()
        except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
            # A transiently unreadable active record or process inventory is
            # not proof of either an idle App or a damaged retained bundle.
            return False

    def prepare(self):
        if self.value is None:
            command = runtime.prepare_command(self.home, self.cli, registration=True)
            # A signed update must never grant permanent installation authority
            # to a temporary generation. Keep the original rollback path.
            value = dict(self.previous, command=command, launcher=command[0])
            if len(command) != 1 or runtime._peer_adapter(value).parent.name != self.digest:
                raise ValueError('网关程序正在变化')
            if self.relocation is not None:
                value.update(gatewayExecutable=str(self.image), portableLauncher=str(self.image.parents[2]))
            self.value = value

    def _check_inputs(self):
        if (runtime.launch_inputs(self.home, self.app, self.cli, registration=True) != self.inputs or
                runtime._snapshot_launch(self.root/'ordinary-launch.json') != self.ordinary or
                runtime._snapshot_launch(self.root/'takeover.json') != self.takeover):
            raise ValueError('更新期间登记或网关程序发生变化')

    def apply(self, ready):
        from .desktop_recovery import reconcile

        def committed():
            if self.relocation is not None:
                pins = _destination(self.home, self.image.parents[2])
                if not _auto_image(self.image) or any(self.intent[k] != v for k, v in pins.items()):
                    return False
            return (registered_image(self.value, self.image, allow_successor=True) and
                    runtime.launch_inputs(self.home, self.app, self.cli, registration=True)[0] == self.inputs[0] and
                    bundle_digest(self.image.parent) == self.digest and ready())

        with runtime.initialization_lock(self.home), runtime.exclusive_lock(self.home, 'runtime'), \
                runtime.exclusive_lock(self.home, 'ordinary-launch'):
            self._check_inputs()
            if (not self._authorized() or
                    not runtime.launch_registered(self.home) or
                    runtime.settings(self.home) != self.previous or
                    _registration(self.home, self.previous) != (self.state, self.record)):
                raise ValueError('更新期间原登记发生变化')
            if not self.idle() or not ready():
                return False
            reconcile(self.home, self.previous)
            if (runtime._peer_adapter(self.value).parent.name != self.digest or
                    bundle_digest(self.image.parent) != self.digest):
                raise ValueError('更新期间网关程序发生变化')
            # The Store App can start before the dispatcher publishes a writer.
            # Finish expensive tree verification before our final App check.
            if not self.idle() or not ready():
                return False
            self._check_inputs()
            if self.relocation is not None:
                if not self.pending():
                    raise ValueError('迁移授权已变化')
                # Spend the one-shot intent before the first write. A rollback
                # or uncertain result must not replay when the gateway restarts.
                (self.root/_RELOCATION).unlink()
            _publish(self.home, self.previous, self.value, self.state, self.record, committed)
            return True


def migrate(home, previous, launcher, ready):
    """Replace only the retained command and its digests. Keep the dispatcher and registry."""
    from bridge.clients.desktop_app import DesktopApp
    image = Path(sys.executable).resolve(strict=True)
    app, cli = Path(previous['application']), Path(previous['cli'])
    desktop = DesktopApp(app, home)
    desktop.validate(cli)
    with runtime.initialization_lock(home):
        if runtime.settings(home) != previous or not runtime.launch_registered(home):
            raise ValueError('原登记已变化')
        inputs = runtime.launch_inputs(home, app, cli, registration=True)
        state, record = _registration(home, previous)
        command = runtime.prepare_command(home, cli, registration=True)
        value = dict(previous, command=command, launcher=command[0], gatewayExecutable=str(image),
                     portableLauncher=str(launcher))
        if not ready() or desktop.processes():
            return False
        with runtime.exclusive_lock(home, 'runtime'), runtime.exclusive_lock(home, 'ordinary-launch'):
            if (runtime.launch_inputs(home, app, cli, registration=True) != inputs or
                    not runtime.launch_registered(home) or _registration(home, previous) != (state, record)
                    or legacy_origin(previous, image) != launcher or
                    runtime._peer_adapter(value).parent.name != bundle_digest(image.parent)):
                raise ValueError('更新期间登记发生变化')
            if runtime.registration_issue(home) != 'repairRequired' or desktop.processes() or not ready():
                return False

            _publish(home, previous, value, state, record, ready)
            return True
