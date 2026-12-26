"""Explicit, local-only binding to the independently installed Harness plugin."""
import hashlib
import json
import os
import stat
from threading import RLock
import re
import io
import tarfile
import zipfile
from pathlib import Path

from bridge.clients.deepseek.adapter import DeepSeek, BRIDGE_REVISION
from bridge.clients.errors import BridgeUnavailable, ResumePreflightBlocked, TemporaryReadFailure
from bridge.clients.deepseek import contract

SOURCE = Path(__file__).resolve().parent
PACKAGE = 'dsh-codex-mobile-bridge'
# Wire schemas are reviewed independently of plugin release versions.
PROTOCOL = 1
SUPPORTED_REVISIONS = (9, 11)


class PluginUpgradeRequired(ValueError):
    pass

def _compatible(plugin):
    if (not isinstance(plugin, dict) or plugin.get('name') != PACKAGE
            or not isinstance(plugin.get('version'), str)
            or not re.fullmatch(r'\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.+-]+)?', plugin['version'])):
        return False
    if 'contractVersion' in plugin:
        return type(plugin['contractVersion']) is int and plugin['contractVersion'] == contract.VERSION
    return (type(plugin.get('protocol')) is int and plugin['protocol'] == PROTOCOL
            and type(plugin.get('revision')) is int and plugin['revision'] in SUPPORTED_REVISIONS)


# Metadata-free installations can only use a previously verified bundle.
LEGACY_DIGESTS = {
    'host.mjs': 'dd5cf0ad2062a6c26595c32bfdb929d87191a850c817844613d0fb0f40ead8fa',
    'index.mjs': '5093f5a411ae279fab94faa3037acb673d02f1779f6dcbc491d14345161d3651',
    'package.json': 'a62f7d833696f88a924171735ed0daed7f7655514bedc2736371c0999d701f98',
    'cordis.patch.yml': '88dd63b62c0021216c2f94171bc1585e5ba19fcce739a8b6ef02b2206a1e4af0',
}


def package_files():
    return {**{name: (SOURCE/'plugin'/name).read_bytes() for name in
               ('package.json', 'cordis.patch.yml', 'index.mjs', 'README.md',
                'contract/server.mjs', 'drivers/harness.mjs', 'drivers/projection.mjs',
                'icon.svg', 'locale/en.json', 'locale/zh.json')},
            'host.mjs': (SOURCE/'host.mjs').read_bytes(),
            'LICENSE': (SOURCE.parents[2]/'LICENSE').read_bytes(),
            'NOTICE': (SOURCE.parents[2]/'NOTICE').read_bytes(),
            'LICENSE.coding-mobile': (SOURCE.parent/'LICENSE.coding-mobile').read_bytes()}


def export_package(destination):
    if not isinstance(destination, str) or not destination.strip():
        raise ValueError('请选择插件包保存目录')
    target = Path(destination).expanduser().resolve()
    if not target.is_dir():
        raise ValueError('请选择插件包保存目录')
    files = package_files()
    version = json.loads(files['package.json'])['version']
    path = target/f'{PACKAGE}-{version}.zip'
    tar_path = target/f'{PACKAGE}-{version}.tgz'
    if path.exists() or tar_path.exists():
        raise FileExistsError('插件包已存在，请选择其他目录')
    # Never replace a user's existing package or add private connection files.
    with zipfile.ZipFile(path, 'x', compression=zipfile.ZIP_DEFLATED) as archive:
        for name, content in files.items():
            archive.writestr(PACKAGE+'/'+name, content)
    with tar_path.open('xb') as output, tarfile.open(fileobj=output, mode='w:gz') as archive:
        for name, content in files.items():
            entry = tarfile.TarInfo('package/'+name)
            entry.size = len(content); entry.mode = 0o644
            archive.addfile(entry, io.BytesIO(content))
    return {'path': str(path), 'sha256': hashlib.sha256(path.read_bytes()).hexdigest(),
            'tarPath': str(tar_path), 'tarSha256': hashlib.sha256(tar_path.read_bytes()).hexdigest()}


def _private(path):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or (hasattr(os, 'getuid') and
            (info.st_uid != os.getuid() or info.st_mode & 0o077)):
        raise ValueError('DSH 绑定文件权限不安全')
    if info.st_size > 16384:
        raise ValueError('DSH 绑定文件过大')
    return json.loads(path.read_text('utf-8'))


class ManualDeepSeek(DeepSeek):
    manual = True

    def connection_error(self):
        return '已绑定的 Harness 档案“'+self.binding['profile']+'”尚未连接，请在原客户端重新加载接入插件；无需重复安装桌面接入。'

    def __init__(self, binding_file, instance_id=None, *, pin=None, persist=None):
        path = Path(binding_file).expanduser().absolute()
        if path.name != 'binding.json':
            raise ValueError('请选择插件生成的 binding.json')
        binding = _private(path)
        directory = path.parent.resolve()
        required = ('directory', 'home', 'profileDirectory', 'profile', 'instanceId', 'packageDirectory')
        if binding.get('protocol') != 1 or any(not isinstance(binding.get(key), str) or not binding[key] for key in required):
            raise ValueError('DSH 绑定格式不兼容')
        if instance_id is not None and binding['instanceId'] != instance_id:
            raise ValueError('DSH 插件实例已改变，请重新绑定')
        if binding['directory'] != str(directory) or directory.parent != Path(binding['profileDirectory']).resolve():
            raise ValueError('DSH 绑定目录不匹配')
        if Path(binding['profileDirectory']).resolve() != (Path(binding['home'])/'profiles'/binding['profile']).resolve():
            raise ValueError('DSH 档案目录不匹配')
        self._pin_lock = RLock()
        if pin is not None and (not isinstance(pin, dict) or not isinstance(pin.get('credential'), str)
                                or type(pin.get('optimisticLock')) is not bool or 'contractVersion' not in pin):
            raise ValueError('DSH 已保存绑定无效')
        self._pin = pin or {}
        self.persist = persist
        self.credential = self._pin.get('credential')
        self._version = self._pin.get('contractVersion', 1)
        if type(self._version) is not int or self._version not in (1, 2):
            raise ValueError('DSH 接入版本无效')
        super().__init__(directory, binding['home'])
        self.binding = binding
        self.receipts_path = directory/'requests.sqlite'
        self._connection()

    def _package(self, binding):
        package = Path(binding['packageDirectory'])
        if binding.get('plugin') is None:
            # A metadata-free bundle can only be tied to this trusted export.
            # Unknown old packages need an explicit plugin-manager upgrade.
            for name, digest in LEGACY_DIGESTS.items():
                content = (package/name).read_bytes().replace(b'\r\n', b'\n')
                if hashlib.sha256(content).hexdigest() != digest:
                    raise PluginUpgradeRequired('DSH 旧通用插件缺少可核验的协议声明，请在原客户端升级插件；原绑定和凭据保留')
            return
        manifest = json.loads((package/'package.json').read_text('utf-8'))
        metadata = manifest.get('dshBridge')
        if not isinstance(metadata, dict) or 'name' in metadata or 'version' in metadata:
            raise ValueError('DSH 插件清单无效')
        declared = {'name': manifest.get('name'), 'version': manifest.get('version'), **metadata}
        if not _compatible(binding['plugin']) or declared != binding['plugin']:
            raise ValueError('DSH 插件协议或版本不兼容，请安装受支持的通用插件')

    @property
    def v2(self):
        return self._version == contract.VERSION

    @property
    def optimistic_lock(self):
        return self._locked

    @property
    def pin(self):
        return {'credential': self.credential, 'contractVersion': self._version,
                'optimisticLock': self._locked}

    def _connection(self):
        binding = _private(self.directory/'binding.json')
        config = _private(self.directory/'connection.json')
        stable = ('protocol', 'directory', 'home', 'profileDirectory', 'profile', 'instanceId', 'packageDirectory')
        if (any(binding.get(key) != self.binding[key] for key in stable)
                or config.get('instanceId') != self.binding['instanceId']
                or config.get('endpoint') != str(self.directory/'endpoint.json')):
            raise ValueError('DSH 插件实例已改变，请重新绑定')
        self._package(binding)
        plugin = binding.get('plugin')
        version = (plugin or {}).get('contractVersion', 1)
        locked = binding.get('optimisticLock') if version == 2 else binding['profile'] == 'web'
        token = config.get('token')
        if not isinstance(token, str) or not re.fullmatch('[a-fA-F0-9]{64}', token):
            raise ValueError('DSH 插件凭据无效')
        fingerprint = hashlib.sha256(token.encode()).hexdigest()
        with self._pin_lock:
            if self.credential is not None and self.credential != fingerprint:
                raise ValueError('DSH 插件凭据已改变，请重新绑定')
            if version < self._version or type(locked) is not bool or (
                    self._pin.get('optimisticLock') is True and not locked):
                raise ValueError('DSH 接入协议已变化，请重新绑定')
            self.credential = fingerprint
            self._version = version
            self._locked = locked
        return binding, config

    def _snapshot(self):
        try:
            binding, config = self._connection()
            try:
                endpoint = _private(self.directory/'endpoint.json')
            except FileNotFoundError as exc:
                raise TemporaryReadFailure(self.connection_error()) from exc
        except OSError as exc:
            raise BridgeUnavailable(self.connection_error()) from exc
        return binding, config, endpoint

    def _handshake(self, snapshot, schema_only):
        binding, config, endpoint = snapshot
        plugin = binding.get('plugin')
        modern = (plugin or {}).get('contractVersion') == 2
        envelope = None
        if modern:
            contract.require(contract.identifier(endpoint.get('generation')))
            envelope = {'contractVersion': 2, 'instanceId': binding['instanceId'],
                        'generation': endpoint['generation']}
        status = super().call('status', None, {'schemaOnly': True} if schema_only else {},
                              snapshot=(config, endpoint), envelope=envelope)
        if status.get('plugin') != plugin:
            raise BridgeUnavailable('DSH 插件运行版本与安装版本不匹配，请在原客户端重新加载插件')
        catalog = None
        if modern:
            contract.check_envelope(status, envelope, None, 'status')
            catalog = contract.check_status(status, binding['optimisticLock'])
        elif ('contractVersion' in status or status.get('bridgeRevision') !=
              (plugin['revision'] if plugin else BRIDGE_REVISION)):
            raise BridgeUnavailable('DSH 插件运行版本与安装版本不匹配，请在原客户端重新加载插件')
        if status.get('connected') is not True:
            raise BridgeUnavailable(self.connection_error())
        if self._snapshot() != snapshot:
            raise BridgeUnavailable('DSH 插件在核验期间已变化，请重试')
        with self._pin_lock:
            if self.v2 != modern or modern and self._locked != binding['optimisticLock']:
                raise BridgeUnavailable('DSH 契约在核验期间已变化')
            pin = self.pin
        if self._pin != pin:
            if self.persist:
                self.persist(self, pin)
            with self._pin_lock:
                if pin != self.pin:
                    raise BridgeUnavailable('DSH 保存绑定时接入已变化')
                self._pin = pin
        status.update(bindingMode='manual', profile=binding['profile'], nativeQuit=False, updateRequired=False)
        return status, envelope, catalog

    def _catalog_key(self, catalog):
        if not catalog:
            raise BridgeUnavailable('DSH 模型目录身份尚未确认')
        # Preserve the serialized key used by existing on-disk model catalogs.
        scope = ['dsh-plugin-catalog-v2', self.binding['instanceId'], self.credential, catalog]
        return hashlib.sha256(json.dumps(scope).encode()).hexdigest()

    def catalog_identity(self):
        _, _, catalog = self._handshake(self._snapshot(), True)
        return self._catalog_key(catalog)

    def call(self, action, sid=None, body=None, *, expected_account=None):
        if action == 'quit':
            raise ValueError('请在第三方客户端中退出应用；网关仅管理接入')
        body = body or {}
        snapshot = self._snapshot()
        status, envelope, catalog = self._handshake(snapshot, action != 'status')
        if action == 'status':
            return status
        connection = snapshot[1:]
        if envelope is None:
            return super().call(action, sid, body, snapshot=connection)
        maximum = status['capabilities']
        if action == 'web-watch' and not maximum.get('watch'):
            raise BridgeUnavailable('当前插件未启用观察能力')

        def read_detail(options):
            value = super(ManualDeepSeek, self).call('detail', sid, options, snapshot=connection, envelope=envelope)
            contract.check_envelope(value, envelope, sid, 'detail')
            owner = contract.detail(value, sid, maximum, catalog, self.binding['instanceId'], self.credential)
            return value, owner

        if action == 'detail':
            value, _ = read_detail(body)
            # The handshake and the detail envelope proved the same catalog.
            # Derive the public key here instead of requesting another status.
            if catalog and not value.get('readOnly'):
                value['modelCatalogIdentity'] = self._catalog_key(catalog)
        else:
            if contract.mutating(action, body):
                page, owner = (None, None) if action == 'create' else read_detail({'historyLimit': 1})
                envelope.update(contract.prepare(action, body, status, catalog, page, owner, expected_account))
                if self._snapshot() != snapshot:
                    raise ResumePreflightBlocked('DSH 插件在提交前已变化')
            value = super().call(action, sid, body, snapshot=connection, envelope=envelope)
            contract.check_envelope(value, envelope, sid, action)
            contract.result(action, value, sid, body, maximum)
        if self._snapshot() != snapshot:
            raise BridgeUnavailable('DSH 返回结果时运行实例已变化')
        return value

    def discover_existing(self):
        self._connection()
        return {'installed': True, 'updateRequired': False, 'manual': True}

    def ensure_installed(self):
        raise ValueError('当前使用手动安装插件，请在第三方客户端管理插件')

    def uninstall(self):
        raise ValueError('请先解除绑定，再在第三方客户端中卸载插件')


def discover_plugins(home):
    """Inspect explicit Harness profiles, never executable names or arbitrary ports."""
    if not isinstance(home, str) or not home.strip():
        raise ValueError('请选择 Harness 数据目录')
    root = Path(home).expanduser().resolve()
    profiles = root/'profiles'
    if not profiles.is_dir():
        return []
    candidates = []
    for profile in sorted(profiles.iterdir()):
        if profile.is_symlink() or not profile.is_dir():
            continue
        path = profile/'codex-mobile-bridge/binding.json'
        if not path.exists():
            continue
        try:
            adapter = ManualDeepSeek(path)
            if Path(adapter.binding['home']).resolve() != root:
                continue
            candidates.append({'file': str(path), 'profile': adapter.binding['profile']})
        except (OSError, ValueError):
            continue
    return candidates
