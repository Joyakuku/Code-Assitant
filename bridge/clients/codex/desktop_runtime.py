"""Opt-in native Desktop runtime sharing; never take over an existing writer.

The original App launches the CLI adapter and owns its lifetime. A Bridge only
opens a separate connection to that same runtime for explicit metadata writes.
"""
import json
import os
import shlex
import stat
import sys
import hashlib
import subprocess
import time
import uuid
import shutil
from contextlib import contextmanager
from pathlib import Path

from bridge.clients.codex.app_server import CodexAppServer, AppServerUnavailable
from bridge.resources import project_root


VERSION = 1


def directory(home):
    root = Path(home).resolve() / 'bridge-desktop-runtime'
    return root / 'records' if sys.platform == 'win32' else root


def private_directory(root):
    if sys.platform == 'win32':
        from bridge.platforms.windows import local_service
        local_service.directory(root.parent, create=True)
        return local_service.directory(root, create=True)
    root.mkdir(mode=0o700, exist_ok=True)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise ValueError('共享接入目录权限无法确认')
    return root


def socket_path(home, generation):
    uuid.UUID(generation)
    # Darwin limits Unix socket paths to 104 bytes. Independent test homes and
    # non-ASCII home paths can exceed that before the filename is even added.
    digest = hashlib.sha256(str(Path(home).resolve()).encode()).hexdigest()[:16]
    root = Path('/tmp') / f'cmb-codex-{os.getuid()}-{digest}'
    return root / (generation + '.sock')


def _daemon_directory():
    # Matches Codex's private UDS root; TMPDIR and CODEX_HOME do not select it.
    return Path('/tmp').resolve() / f'codex-daemon-{os.geteuid()}'


def verified_socket(endpoint):
    """Verify either a private socket or Codex's exact protected-socket alias."""
    endpoint = Path(endpoint)
    parent = endpoint.parent.lstat()
    if (not stat.S_ISDIR(parent.st_mode) or parent.st_uid != os.geteuid() or
            stat.S_IMODE(parent.st_mode) != 0o700):
        raise ValueError('Shared runtime socket directory is not private')
    advertised = endpoint.lstat()
    if advertised.st_uid != os.geteuid():
        raise ValueError('Shared runtime socket owner changed')
    target = endpoint
    if stat.S_ISLNK(advertised.st_mode):
        # Canonicalize only the parent, not the final symlink. The native CLI
        # hashes these OS path bytes and creates the alias itself.
        digest = hashlib.sha256(os.fsencode(endpoint.parent.resolve() / endpoint.name)).hexdigest()
        root = _daemon_directory()
        target = root / digest
        if os.readlink(endpoint) != str(target):
            raise ValueError('Shared runtime socket alias changed')
        protected = root.lstat()
        if (not stat.S_ISDIR(protected.st_mode) or protected.st_uid != os.geteuid() or
                stat.S_IMODE(protected.st_mode) != 0o700):
            raise ValueError('Native runtime socket directory is not private')
    info = target.lstat()
    if (not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.geteuid() or
            stat.S_IMODE(info.st_mode) != 0o600):
        raise ValueError('Shared runtime socket is not private')
    return (str(target), info.st_dev, info.st_ino, advertised.st_dev, advertised.st_ino)


class DesktopRuntimeBusy(ValueError):
    """Another verified lifecycle operation still owns this runtime lock."""


class DesktopRuntimeOutdated(ValueError):
    """Valid shared settings refer to a replaced App or gateway launcher."""


@contextmanager
def exclusive_lock(home, name, *, timeout=0):
    if sys.platform == 'win32':
        from bridge.platforms.windows.codex_daemon_env import _operation_lock
        root = private_directory(directory(home))
        deadline = time.monotonic() + timeout
        while True:
            with _operation_lock(root / (name + '.lock'), create=True) as acquired:
                if acquired:
                    yield
                    return
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise DesktopRuntimeBusy('共享接入仍在使用或退出中，请稍后重试')
            time.sleep(min(.25, remaining))
    import fcntl
    root = private_directory(directory(home))
    fd = os.open(root / (name + '.lock'), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ValueError('共享接入锁身份无法确认')
        deadline = time.monotonic() + timeout
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError as exc:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise DesktopRuntimeBusy('共享接入仍在使用或退出中，请稍后重试') from exc
                time.sleep(min(.25, remaining))
        yield
    finally:
        os.close(fd)


def initialization_lock(home):
    return exclusive_lock(home, 'initialize')


def _read(path):
    if sys.platform == 'win32':
        from bridge.platforms.windows.local_service import read_record
        return read_record(path)
    info = path.lstat()
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or
            info.st_mode & 0o077 or info.st_size > 65536):
        raise ValueError('共享接入文件身份无法确认')
    return json.loads(path.read_text(encoding='utf-8'))


def _write(path, value, mode=0o600):
    if sys.platform == 'win32':
        from bridge.platforms.windows.local_service import write_record
        return write_record(path, json.loads(value))
    # Same-directory atomic publication; never follow a preexisting temporary file.
    import tempfile
    fd, temporary = tempfile.mkstemp(dir=path.parent, prefix=path.name + '-')
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as stream:
            stream.write(value)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


def settings(home):
    path = directory(home) / 'settings.json'
    if not path.exists() and not path.is_symlink():
        return None
    value = _read(path)
    if (not isinstance(value, dict) or value.get('version') != VERSION or
            value.get('home') != str(Path(home).resolve())):
        raise ValueError('共享接入配置不匹配，请重新初始化')
    return value


def legacy_cli_paths(home, application):
    """Snapshot exact gateway paths from this App/home's private launch records."""
    paths = set()
    for name in ('settings.json', 'ordinary-launch.json'):
        path = directory(home)/name
        if not path.exists() and not path.is_symlink():
            continue
        value = _read(path)
        if (value.get('version') != VERSION or value.get('home') != str(Path(home).resolve()) or
                value.get('application') != os.path.normcase(str(Path(application).resolve()))):
            continue
        command = value.get('command') or []
        for candidate in (value.get('launcher'), command[0] if command else None):
            if isinstance(candidate, str) and Path(candidate).name in ('codex-mobile-gateway','codex-mobile-gateway.exe'):
                paths.add(os.path.normcase(os.path.normpath(candidate)))
    return paths


def owned_cli_override(home, value, prior_paths):
    if os.path.normcase(os.path.normpath(value)) in prior_paths:
        return True
    path = Path(value)
    root = directory(home)
    if sys.platform != 'win32' and path == root/'codex-cli':
        try:
            info = path.lstat()
            configured = settings(home)
            return bool(configured and stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                        and not info.st_mode & 0o077
                        and path.read_text() in (_shell_launcher_script(home, configured['cli'], command=configured.get('command')),
                                                 _legacy_launcher(home, configured)))
        except (OSError, ValueError):
            return False
    if path.parent.parent != root/'gui' or path.name not in ('codex-launcher','codex-launcher.exe'):
        return False
    digest = path.parent.name
    if len(digest) != 64 or any(c not in '0123456789abcdef' for c in digest):
        return False
    try:
        if sys.platform == 'win32':
            from bridge.platforms.windows import local_service
            local_service.directory(path.parent)
            handle = local_service._open(path)
            try:
                local_service._check(handle, directory=False)
            finally:
                local_service._native().close(handle)
        else:
            for item in (path, path.parent):
                info = item.lstat()
                if stat.S_ISLNK(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
                    return False
        return hashlib.sha256(path.read_bytes()).hexdigest() == digest
    except (OSError, ValueError):
        return False


def remove_owned_cli_overrides(text, owned):
    """Clear owned native-tool overrides before the App rebuilds its config."""
    import copy
    import re
    try:
        import tomllib
    except ImportError:
        from bridge.vendor import wsl_tomli as tomllib
    before = tomllib.loads(text)
    wanted = {name for name in ('node_repl','cua_repl')
              if isinstance((before.get('mcp_servers',{}).get(name) or {}).get('env'), dict)
              and isinstance(before['mcp_servers'][name]['env'].get('CODEX_CLI_PATH'), str)
              and owned(before['mcp_servers'][name]['env']['CODEX_CLI_PATH'])}
    if not wanted:
        return text
    section = None
    changed = set()
    result = []
    value_line = re.compile(r'''^(\s*CODEX_CLI_PATH\s*=\s*)("(?:[^"\\\r\n]|\\.)*"|'[^'\r\n]*')(\s*(?:#[^\r\n]*)?)(\r?\n?)$''')
    for line in text.splitlines(keepends=True):
        if line.lstrip().startswith('['):
            match = re.fullmatch(r'\s*\[\s*mcp_servers\.(node_repl|cua_repl)\.env\s*\]\s*(?:#.*)?', line.rstrip('\r\n'))
            section = match.group(1) if match else None
        if section in wanted:
            match = value_line.fullmatch(line)
            if match and tomllib.loads('value='+match.group(2))['value'] == before['mcp_servers'][section]['env']['CODEX_CLI_PATH']:
                line = re.match(r'\s*', match.group(1)).group()+match.group(3)+match.group(4)
                changed.add(section)
        result.append(line)
    if changed != wanted:
        raise ValueError('无法精确迁移原生工具的旧 CLI 配置，已保留原文件')
    updated = ''.join(result)
    expected = copy.deepcopy(before)
    for name in wanted:
        del expected['mcp_servers'][name]['env']['CODEX_CLI_PATH']
    if tomllib.loads(updated) != expected:
        raise ValueError('原生工具 CLI 配置迁移校验失败，已保留原文件')
    return updated


def takeover_state(home):
    path = directory(home)/'takeover.json'
    if not path.exists() and not path.is_symlink():
        return None
    value = _read(path)
    if (value.get('version') != VERSION or value.get('home') != str(Path(home).resolve())
            or type(value.get('enabled')) is not bool):
        raise ValueError('Codex 桌面接管状态无法核验')
    return value


def takeover_disabled(home):
    state = takeover_state(home)
    return state is not None and state['enabled'] is False


def _registration_digest(config):
    return hashlib.sha256(json.dumps(config, sort_keys=True).encode()).hexdigest()


def launch_registered(home):
    """A local registration is independent of any prior initialization attempt."""
    try:
        return _registered_launch(home)
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError):
        return False


def _accepts_gateway(value):
    """Test the actual peer policy, including identical relocated Windows bundles."""
    if sys.platform != 'win32' or not getattr(sys, 'frozen', False):
        return True
    from .desktop_runtime_bundle import GatewayBundleMismatch
    try:
        require_gateway_image(value, {'image': str(Path(sys.executable).resolve(strict=True))})
    except GatewayBundleMismatch:
        return False
    return True


def registration_issue(home):
    """Called after validating the ordinary launch registration. Never modify a live writer."""
    if sys.platform != 'win32' or not getattr(sys, 'frozen', False):
        return None
    value = settings(home)
    if not value:
        raise ValueError('登记信息已变化，请重新检查')
    if _accepts_gateway(value):
        return None
    active = directory(home) / 'active.json'
    if active.exists() or active.is_symlink():
        try:
            require_inactive(_read(active))
        except ValueError:
            return 'exitRequired'
    return 'repairRequired'


def _registered_launch(home):
    state = takeover_state(home)
    if not state or not state['enabled'] or not state.get('registration'):
        return False
    value = settings(home)
    if not value:
        return False
    application_present = Path(value['application']).is_file() and Path(value['cli']).is_file()
    if state['registration'] != _registration_digest(value) or not application_present:
        if sys.platform != 'win32':
            return False
        from .desktop_runtime_windows import matches_store_registration
        if (not matches_store_registration(home, value, state) or
                settings(home) != value or takeover_state(home) != state):
            return False
    root = directory(home)
    command = value.get('command') or []
    if (not command or not all(Path(part).is_file() for part in command)
            or not os.access(command[0], os.X_OK)):
        return False
    _peer_adapter(value)  # Recheck retained dependencies, not just the executable.
    if sys.platform != 'win32' and (not os.access(root/'codex-cli', os.X_OK)
            or not owned_cli_override(home, str(root/'codex-cli'), set())):
        return False
    if sys.platform == 'linux':
        entry = Path(state.get('desktopEntry', ''))
        data = Path(os.environ.get('XDG_DATA_HOME') or Path.home()/'.local/share')
        if not data.is_absolute() or entry.parent != data/'applications' or entry.suffix != '.desktop':
            return False
        from bridge.platforms.linux.codex_launch import _snapshot
        current = _snapshot(entry)
        if not current or hashlib.sha256(current[1]).hexdigest() != state.get('desktopDigest'):
            return False
    elif sys.platform in ('win32', 'darwin'):
        launcher = state.get('installedEnvironment')
        if (not launcher or not owned_cli_override(home, launcher, set()) or
                _registration_digest(_read(root/'ordinary-launch.json')) != state.get('dispatcherDigest')):
            return False
        if sys.platform == 'win32':
            from bridge.platforms.windows import codex_launch
            return codex_launch.capture_environment() == {'value': launcher, 'kind': 1}
        from bridge.platforms.macos import codex_launch
        import plistlib
        plist = Path.home()/'Library/LaunchAgents'/(codex_launch.LABEL+'.plist')
        info = plist.lstat()
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or
                info.st_mode & 0o077 or info.st_size > 65536 or not os.access(launcher, os.X_OK)):
            return False
        try:
            job = plistlib.loads(plist.read_bytes())
        except plistlib.InvalidFileException:
            return False
        return (isinstance(job, dict) and job.get('Label') == codex_launch.LABEL and
                job.get('ProgramArguments') == [launcher, '--register-environment'] and
                job.get('RunAtLoad') is True and codex_launch.get_environment() == launcher and
                codex_launch._login_service(plist, root) == {'program': launcher, 'interval': None})
    else:
        return False
    return True


def _register_ordinary(home, application, value):
    root = directory(home)
    previous = takeover_state(home)
    target = root/'takeover.json'
    if settings(home) != value:
        raise ValueError('登记期间桌面接入设置已变化')
    new_entry = False
    if sys.platform == 'linux':
        from bridge.platforms.linux import codex_launch
        _, _, existing, _, _ = codex_launch._find(application, home, root/'codex-cli')
        new_entry = 'X-CMB-Original-Exec' not in existing['Desktop Entry']
    if previous and previous['enabled'] and previous.get('registration'):
        if sys.platform == 'linux':
            entry = Path(previous['desktopEntry'])
            data = Path(os.environ.get('XDG_DATA_HOME') or Path.home()/'.local/share')
            if entry.parent != data/'applications' or entry.suffix != '.desktop':
                raise ValueError('桌面入口位置已变化，请核验原有登记')
            current = codex_launch._snapshot(entry)
            if current and hashlib.sha256(current[1]).hexdigest() != previous.get('desktopDigest'):
                raise ValueError('已有桌面入口被外部修改，已保留原文件')
        elif (root/'ordinary-launch.json').exists() and (
                _registration_digest(_read(root/'ordinary-launch.json')) != previous.get('dispatcherDigest')):
            raise ValueError('已有接入调度配置被外部修改，已保留原文件')
    # A release is sticky unless this local, explicit registration succeeds.
    if previous and not previous['enabled']:
        _write(target, json.dumps({'version': VERSION, 'home': str(Path(home).resolve()), 'enabled': True}))
    installed = False
    try:
        installed = enable_ordinary_launch(home, application)
        if not installed:
            raise ValueError('未能登记 Codex 桌面启动入口')
        state = takeover_state(home) or {'version': VERSION, 'home': str(Path(home).resolve()), 'enabled': True}
        if not state['enabled'] or settings(home) != value:
            raise ValueError('登记期间桌面接入设置已变化')
        registered = {**state, 'registration': _registration_digest(value)}
        if sys.platform == 'linux':
            entry, source, config, _, _ = codex_launch._find(application, home, root/'codex-cli')
            if entry != source or 'X-CMB-Original-Exec' not in config['Desktop Entry']:
                raise ValueError('未能核验 Codex 用户启动入口')
            raw = codex_launch._snapshot(entry)
            if not raw:
                raise ValueError('Codex 用户启动入口已变化')
            registered.update(desktopEntry=str(entry), desktopDigest=hashlib.sha256(raw[1]).hexdigest())
        else:
            registered['dispatcherDigest'] = _registration_digest(_read(root/'ordinary-launch.json'))
        if registered != state:
            _write(target, json.dumps(registered))
    except Exception:
        try:
            if installed and new_entry and (root/'desktop-entry.json').is_file():
                # Only undo our own new entry, never a legacy one or a concurrent
                # edit. The platform verifies its private before-image and digest.
                codex_launch.release(application, home, root/'codex-cli')
        finally:
            if previous and not previous['enabled'] and not takeover_disabled(home):
                _write(target, json.dumps(previous))
        raise


def register_desktop_launch(home, application, cli):
    """Prepare only the next launch, never take ownership of a running App."""
    if sys.platform not in ('linux', 'darwin', 'win32') or not cli:
        raise ValueError('无法确认本机 Codex 桌面启动条件')
    home, application, cli = (Path(path).resolve() for path in (home, application, cli))
    with initialization_lock(home):
        root = directory(home)
        launcher_settings(application)
        inputs = launch_inputs(home, application, cli, registration=True)
        current = settings(home)
        state = takeover_state(home)
        if (state and state.get('registration') and
                (not current or _registration_digest(current) != state['registration'])):
            # An older Windows dispatcher may already have moved the registered
            # Store app and its bundled CLI. Verify the entire launch chain,
            # including the registry and retained runtime, before any rewrite.
            if (sys.platform != 'win32' or not current or
                    current['application'] != os.path.normcase(str(application)) or
                    current['cli'] != str(cli) or not launch_registered(home) or
                    settings(home) != current or takeover_state(home) != state):
                raise ValueError('已有登记设置被外部修改，已保留原文件')
        selected = bool(current and current['application'] == os.path.normcase(str(application))
                        and current['cli'] == str(cli))
        active = root/'active.json'
        live = None
        if active.exists() or active.is_symlink():
            record = _read(active)
            try:
                require_inactive(record)
            except ValueError:
                if (not selected or record.get('ready') is not True or record.get('version') != VERSION
                        or record.get('home') != current['home'] or record.get('cli') != current['cli']
                        or record['app']['image'] != current['application']):
                    raise ValueError('现有原生连接归属尚未核验，请保留当前桌面进程') from None
                verify_record(record)
                require_adapter_image(current, record['adapter'])
                live = record
        compatible = selected and _accepts_gateway(current)
        if live is not None and not compatible:
            raise ValueError('当前 Codex 使用其他网关的运行时，请在工作结束后退出 Codex，再重新登记')
        if live is not None or compatible and launch_registered(home):
            # Reuse the immutable generation the App is actually using. Do not
            # wait on its runtime lock or supersede its settings on disk.
            command = current.get('command') or []
            if not command or not all(Path(part).is_file() for part in command):
                raise ValueError('已登记的原生组件缺失，未替换当前接入')
            _peer_adapter(current)
            if live is not None and _read(active) != live:
                raise ValueError('原生桌面进程已变化，请重新登记')
            if sys.platform != 'win32' and not owned_cli_override(home, str(root/'codex-cli'), set()):
                raise ValueError('无法核验已有启动器，保留原有配置')
            _register_ordinary(home, application, current)
            return
        validate_runtime(cli)
        prepared = prepare_command(home, cli, registration=True)
        # Resolve the Store app and its alias outside the writer lock. The
        # application, CLI and launch files are checked again under the lock.
        windows_launcher = launcher_settings(application) if sys.platform == 'win32' else None
        if sys.platform == 'win32' and current:
            # A legacy dispatcher fails immediately on contention. The GUI can
            # already be starting before it publishes active.json. Give it
            # priority after the slow bundle preparation, before taking its lock.
            from bridge.clients.desktop_app import DesktopApp
            if DesktopApp(application, home).processes():
                raise DesktopRuntimeBusy('ChatGPT 或 Codex 已启动，保留原登记。请完全退出后再重新登记')
        with exclusive_lock(home, 'runtime'):
            if launch_inputs(home, application, cli, registration=True) != inputs:
                raise ValueError('原生桌面程序或配置正在变化，请重新登记')
            _configure(home, application, cli, prepared=prepared, windows_launcher=windows_launcher,
                       after_publish=lambda value: _register_ordinary(home, application, value))


def _record_environment(home, platform, launcher):
    state = takeover_state(home)
    if state is None or 'originalEnvironment' not in state:
        original = platform.capture_environment()
        previous = platform.get_environment()
        if previous and platform.owned_launcher(previous, directory(home)):
            original = None  # Legacy versions did not record an earlier value.
        state = {'version':VERSION, 'home':str(Path(home).resolve()), 'enabled':True,
                 'originalEnvironment':original}
    _write(directory(home)/'takeover.json', json.dumps({**state,'installedEnvironment':str(launcher)}))


def release_takeover(home, *, clean_overrides=None):
    """Disable future takeover without stopping the App or its current writer."""
    if sys.platform not in ('darwin','win32','linux'):
        raise ValueError('此系统尚未提供解除 Codex 桌面接管')
    if sys.platform == 'linux':
        from bridge.platforms.linux import codex_launch as platform
    elif sys.platform == 'darwin':
        from bridge.platforms.macos import codex_launch as platform
    else:
        from bridge.platforms.windows import codex_launch as platform
    with initialization_lock(home), exclusive_lock(home,'ordinary-launch'):
        state = takeover_state(home) or {'version':VERSION,'home':str(Path(home).resolve())}
        # Publish the user's choice before external mutation. An interrupted
        # release must never allow another gateway/login job to reinstall it.
        state = {**state, 'enabled':False, 'releaseId':uuid.uuid4().hex}
        _write(directory(home)/'takeover.json', json.dumps(state))
        record_path = directory(home)/'ordinary-launch.json'
        if record_path.exists() or record_path.is_symlink():
            record = _read(record_path)
            _write(record_path,json.dumps({**record,'enabled':False}))
        if sys.platform == 'linux':
            config = settings(home)
            restored = bool(config and platform.release(config['application'], home, directory(home)/'codex-cli'))
            if config and clean_overrides:
                clean_overrides(legacy_cli_paths(home, config['application']))
            return {'environmentRestored': restored, 'environmentPreserved': False, 'loginRemoved': False}
        previous = platform.get_environment()
        expected = state.get('installedEnvironment')
        if expected is None and previous and platform.owned_launcher(previous,directory(home)):
            expected = previous
        restored = bool(expected and platform.restore_environment(expected,state.get('originalEnvironment')))
        removed = platform.remove_login_environment(directory(home)) if sys.platform == 'darwin' else False
        return {'environmentRestored':restored,'environmentPreserved':bool(previous and not restored),
                'loginRemoved':removed}


def preparation(home):
    """Caller holds initialization_lock; all gateways share this write receipt."""
    path = directory(home) / 'preparation.json'
    if not path.exists() and not path.is_symlink():
        return None
    value = _read(path)
    if (not isinstance(value, dict) or value.get('version') != VERSION or value.get('home') != str(Path(home).resolve())
            or value.get('state') not in ('pending', 'complete') or not isinstance(value.get('requestId'), str)):
        raise ValueError('原生连接准备记录无法核验，请在账号管理中检查')
    return value


def record_preparation(home, request_id, *, complete=False):
    root = private_directory(directory(home))
    _write(root / 'preparation.json', json.dumps({'version': VERSION, 'home': str(Path(home).resolve()),
        'requestId': request_id, 'state': 'complete' if complete else 'pending'}))


def configure(home, application, cli, *, prepared=None):
    """Called only after the lifecycle owner has verified idle and normal exit."""
    if sys.platform not in ('darwin', 'win32', 'linux'):
        raise ValueError('此系统尚未验证 Codex 共享接入')
    # GUI exit precedes the adapter's cooperative proxy/native shutdown.
    with exclusive_lock(home, 'runtime', timeout=35):
        _configure(home, application, cli, **({'prepared': prepared} if prepared is not None else {}))
        if takeover_disabled(home):
            _write(directory(home)/'takeover.json', json.dumps({'version':VERSION,
                'home':str(Path(home).resolve()),'enabled':True}))


def wait_stopped(home, *, timeout=35):
    """Wait only during an explicit lifecycle operation; never terminate a process."""
    if not directory(home).exists():
        return
    with exclusive_lock(home, 'runtime', timeout=timeout):
        active = directory(home) / 'active.json'
        if active.exists() or active.is_symlink():
            require_inactive(_read(active))


def _snapshot_launch(path):
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if (not stat.S_ISREG(info.st_mode) or info.st_size > 65536 or info.st_nlink != 1 or
            sys.platform != 'win32' and (info.st_uid != os.getuid() or info.st_mode & 0o077)):
        raise ValueError('接管文件权限或身份异常，已保留原文件')
    if sys.platform == 'win32':
        _read(path)  # also checks protected owner and DACL
    return (info.st_dev, info.st_ino, info.st_ctime_ns, stat.S_IMODE(info.st_mode), path.read_bytes())


def _publish_launch(root, value, files, *, after_publish=None):
    """Keep a private before-image while publishing a generation under the runtime lock."""
    import base64
    digest = lambda raw: hashlib.sha256(raw).hexdigest()
    originals = {name: _snapshot_launch(root/name) for name in files}
    rows = {}
    for name, (raw, mode) in files.items():
        before = originals[name]
        rows[name] = {'original': base64.b64encode(before[-1]).decode() if before else None,
                      'mode': before[-2] if before else None,
                      'before': digest(before[-1]) if before else None,
                      'after': digest(raw.encode()), 'installedMode': mode}
    journal = root / ('launch-' + uuid.uuid4().hex + '.json')
    receipt = {'home': value['home'], 'application': value['application'], 'files': rows}
    _write(journal, json.dumps(receipt))
    installed = {}
    try:
        for name, (raw, mode) in files.items():
            target = root/name
            if _snapshot_launch(target) != originals[name]:
                raise ValueError('接管文件正在变化，已保留外部修改')
            _write(target, raw, mode)
            current = _snapshot_launch(target)
            if not current or current[-1] != raw.encode() or sys.platform != 'win32' and current[-2] != mode:
                raise ValueError('接管文件发布后已变化，已保留外部修改')
            installed[name] = current
        for name, current in installed.items():
            if _snapshot_launch(root/name) != current:
                raise ValueError('接管文件发生并发修改，已保留外部内容')
        if after_publish is not None:
            after_publish(value)
    except Exception:
        conflicts = False
        for name, expected in reversed(list(installed.items())):
            path = root/name
            try:
                if _snapshot_launch(path) != expected:
                    conflicts = True
                    continue
                before = originals[name]
                if before is None:
                    path.unlink()
                elif sys.platform == 'win32':
                    from bridge.platforms.windows.local_service import write_private
                    write_private(path, before[-1])
                else:
                    _write(path, before[-1].decode(), before[-2])
            except (OSError, ValueError):
                conflicts = True
        if conflicts:
            raise ValueError('启动文件已被修改，保留外部内容与私有恢复记录')
        raise
    else:
        journal.unlink()


def _configure(home, application, cli, *, prepared=None, windows_launcher=None, after_publish=None):
    root = private_directory(directory(home))
    active = root / 'active.json'
    if active.exists() or active.is_symlink():
        old = _read(active)
        require_inactive(old)
        active.unlink()
    value = {'version': VERSION, 'home': str(Path(home).resolve()),
             'application': os.path.normcase(str(Path(application).resolve())), 'cli': str(Path(cli).resolve())}
    if getattr(sys, 'frozen', False):
        # Bind the replaceable installation separately from its retained reader.
        # A later upgrade at this location must not retire the App-owned writer.
        value['gatewayExecutable'] = str(Path(sys.executable).resolve())
        if sys.platform == 'win32':
            from .desktop_portable import installation
            origin = installation(Path(value['gatewayExecutable']))
            if origin:
                value['portableLauncher'] = str(origin)
    if prepared is not None:
        from .desktop_runtime_bundle import verify
        verify(root / 'bundles', prepared[-1], private_directory)
        _check_executable(prepared, '--check-codex-runtime', 'codex-desktop-runtime v1')
    if sys.platform == 'win32':
        value.update(windows_launcher if windows_launcher is not None else launcher_settings(application))
        value['command'] = prepared or _runtime_command(home)
        value['launcher'] = value['command'][0]
        files = {}
    else:
        value['command'] = prepared or _runtime_command(home)
        files = {'codex-cli': (_shell_launcher_script(home, value['cli'], command=value['command']), 0o700)}
    files['settings.json'] = (json.dumps(value), 0o600)
    _publish_launch(root, value, files, after_publish=after_publish)


def _runtime_command(home):
    from .desktop_runtime_bundle import install, install_source
    with exclusive_lock(home, 'gateway-bundle', timeout=35):
        root = private_directory(directory(home) / 'bundles')
        if not getattr(sys, 'frozen', False):
            retained = install_source(root, project_root(), private_directory)
            return [str(Path(sys.executable).resolve()), str(retained)]
        return [str(install(root, sys.executable, private_directory))]


def _windows_runtime_command(home, value):
    launcher = Path(value['launcher'])
    command = value.get('command')
    if command is not None:
        from .desktop_runtime_bundle import verify
        if command != [str(launcher)]:
            raise DesktopRuntimeOutdated('共享运行时启动参数已变化，请重新初始化 Codex 原生连接')
        verify(directory(home) / 'bundles', launcher, private_directory)
        return list(command)
    # Legacy registrations remain usable only while the original executable
    # still matches; reading them must not migrate an active App's runtime.
    if not launcher.is_file() or launcher.resolve() != Path(sys.executable).resolve():
        raise DesktopRuntimeOutdated('网关程序已变化，请重新初始化 Codex 原生连接')
    return [sys.executable] + ([] if getattr(sys, 'frozen', False) else [str(project_root() / 'desktop.py')])


def _shell_launcher_script(home, cli, *, command=None):
    command = list(command) if command is not None else (
        [sys.executable] if getattr(sys, 'frozen', False) else
        [sys.executable, str(project_root() / 'desktop.py')])
    config = directory(home) / 'settings.json'
    native = shlex.quote(str(cli))
    # This branch is legal only before handing stdin to any native writer.
    fallback = 'export CODEX_CLI_PATH='+native+'; unset CMB_CODEX_DESKTOP_CONFIGURATION; exec '+native+' "$@"'
    script = '#!/bin/sh\n'
    script += 'if [ ! -x '+shlex.quote(command[0])+' ]; then '+fallback+'; fi\n'
    script += 'if [ ! -f '+shlex.quote(str(config))+' ]; then '+fallback+'; fi\n'
    script += 'if ! '+shlex.join(command)+' --check-codex-runtime </dev/null >/dev/null 2>&1; then '+fallback+'; fi\n'
    command += ['codex-desktop-runtime', '--configuration', str(config), '--']
    return script+'exec ' + shlex.join(command) + ' "$@"\n'


def _legacy_launcher(home, config):
    command = config.get('command') or [sys.executable, str(project_root() / 'desktop.py')]
    script = '#!/bin/sh\n'
    if sys.platform == 'linux':
        script += 'if [ ! -x '+shlex.quote(command[0])+' ]; then exec '+shlex.quote(config['cli'])+' "$@"; fi\n'
    args = [*command, 'codex-desktop-runtime', '--configuration', str(directory(home) / 'settings.json'), '--']
    return script + 'exec ' + shlex.join(args) + ' "$@"\n'


def _check_executable(command, option, expected):
    try:
        result = subprocess.run([*command, option], check=True, timeout=10, cwd=Path(command[0]).parent,
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            env={**os.environ, 'PYTHONDONTWRITEBYTECODE':'1', 'PYINSTALLER_RESET_ENVIRONMENT':'1'},
            creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        if result.stdout.decode('utf-8-sig').strip() != expected:
            raise ValueError('原生启动组件自检响应不匹配')
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError('缺少可用的原生启动组件，已保留官方启动方式') from exc


def launch_inputs(home, application, cli, *, registration=False):
    """Bind manual consent to this client, selected runtime and opt-out generation."""
    if not cli:
        raise ValueError('无法核验原生 CLI')
    native = Path(cli).resolve()
    if native.is_relative_to(directory(home)) or native == Path(sys.executable).resolve():
        raise ValueError('不能将接管启动器登记为官方 CLI')
    paths = [Path(application), native, Path(sys.executable)]
    if not getattr(sys, 'frozen', False):
        paths.append(project_root()/'desktop.py')
    if sys.platform in ('darwin', 'win32'):
        paths.append(ordinary_launch_helper())
    if sys.platform == 'win32' and not registration:
        from bridge.platforms.windows.codex_quit import helper_path
        paths.append(helper_path())
    generation = []
    for path in paths:
        try:
            actual = path.resolve(strict=True)
            info = actual.stat()
        except OSError as error:
            raise ValueError('缺少原生启动组件，已保留官方启动方式') from error
        if not stat.S_ISREG(info.st_mode):
            raise ValueError('原生启动组件路径无效')
        generation.append((actual, info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns))
    root = directory(home)
    launch_files = [_snapshot_launch(root/'settings.json')]
    if sys.platform != 'win32':
        shell = root/'codex-cli'
        previous = _snapshot_launch(shell)
        if previous and not owned_cli_override(home, str(shell), set()):
            raise ValueError('原有 CLI 启动器已被修改，已保留现有接管文件')
        launch_files.append(previous)
    return generation, takeover_state(home), launch_files


def prepare_command(home, cli, *, registration=False):
    root = directory(home)
    if Path(cli).resolve().is_relative_to(root) or Path(cli).resolve() == Path(sys.executable).resolve():
        raise ValueError('不能将接管启动器登记为官方 CLI')
    source = [sys.executable]
    if not getattr(sys, 'frozen', False):
        source.append(str(project_root() / 'desktop.py'))
    _check_executable(source, '--check-codex-runtime', 'codex-desktop-runtime v1')
    if sys.platform in ('darwin', 'win32'):
        _check_executable([str(ordinary_launch_helper())], '--self-check', 'Codex ordinary launch dispatcher ready')
    if sys.platform == 'win32' and not registration:
        from bridge.platforms.windows.codex_quit import helper_path
        _check_executable([str(helper_path())], '--self-check', 'Codex menu selectors and cancellation guards OK')
    command = _runtime_command(home)
    _check_executable(command, '--check-codex-runtime', 'codex-desktop-runtime v1')
    return command


def _peer_adapter(config):
    command = config.get('command')
    if command is not None and (not isinstance(command, list) or len(command) not in (1, 2)
                                or not all(isinstance(part, str) and part for part in command)):
        raise ValueError('原生接入启动命令无法核验')
    adapter = Path(command[0] if command else config.get('launcher') or sys.executable)
    if command and len(command) == 2 and Path(command[1]).parent.parent == directory(config['home']) / 'bundles':
        from .desktop_runtime_bundle import verify
        verify(directory(config['home']) / 'bundles', command[1], private_directory)
    if command is not None and len(command) == 1:
        from .desktop_runtime_bundle import verify
        verify(directory(config['home']) / 'bundles', adapter, private_directory)
    return adapter


def require_adapter_image(config, peer):
    """Shared retained-role proof; native transport additionally checks PID/birth."""
    adapter = _peer_adapter(config)
    if os.path.normcase(peer['image']) != os.path.normcase(str(adapter.resolve())):
        raise ValueError('原生接入进程与登记的运行时副本不匹配')


def require_gateway_image(config, peer):
    """Allow the registered installation or an identical complete generation."""
    adapter = _peer_adapter(config)
    image = Path(peer['image'])
    if (not image.is_file() or image.is_symlink() or
            os.path.normcase(str(image.resolve())) != os.path.normcase(str(image))):
        raise ValueError('网关进程程序路径已变化')
    command = config.get('command')
    if command is None or len(command) != 1:
        if os.path.normcase(str(image)) != os.path.normcase(str(adapter.resolve())):
            raise ValueError('网关进程与原生接入来源不匹配')
        return
    source = config.get('gatewayExecutable')
    if source and os.path.normcase(str(image)) == os.path.normcase(source):
        return  # Exact installation authority survives an in-place upgrade.
    if sys.platform == 'win32' and source and config.get('portableLauncher'):
        from .desktop_portable import successor
        if successor(config, image):
            return
    # Legacy records have no installation authority. Prove all dependencies,
    # without migrating settings or copying a new bundle during a read.
    from .desktop_runtime_bundle import require_matching_bundle
    require_matching_bundle(adapter, image)


def launcher_settings(application):
    """Check Windows launch prerequisites before quitting the original App."""
    if sys.platform == 'linux':
        from bridge.platforms.linux.codex_launch import supported
        if not supported(application):
            raise ValueError('此 Linux Codex 安装布局尚未核验原生初始化，请继续使用原有接入')
        return {}
    if sys.platform == 'darwin':
        from bridge.platforms.macos.codex_supervisor import node_runtime
        node_runtime(application)
        return {}
    if sys.platform != 'win32':
        return {}
    if not getattr(sys, 'frozen', False):
        raise ValueError('缺少 Windows 原生组件，请使用带有已编译网关和启动助手的安装包')
    from bridge.platforms.windows.discovery_ext import application_user_model_id, application_execution_alias
    identity = application_user_model_id(application)
    packaged = any((parent / 'AppxManifest.xml').is_file() for parent in Path(application).parents)
    if packaged and not identity:
        raise ValueError('无法核验 Codex 安装包身份；尚未改变原生连接设置')
    if packaged and application_execution_alias(application) is None:
        raise ValueError('无法核验 Codex 应用启动别名；尚未改变原生连接设置')
    return {'launcher': str(Path(sys.executable).resolve()), 'sandboxFamily': identity.split('!')[0]}


def validate_runtime(cli):
    """Read native capabilities before any App exit; no model or daemon starts."""
    try:
        probes = ((['app-server', '--help'], 'stdio://'),) if sys.platform == 'win32' else (
            (['app-server', '--help'], 'unix://'), (['app-server', 'proxy', '--help'], '--sock'))
        for arguments, required in probes:
            options = {'creationflags': getattr(subprocess, 'CREATE_NO_WINDOW', 0)} if sys.platform == 'win32' else {}
            result = subprocess.run([str(cli), *arguments], stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                    text=True, timeout=10, check=True, **options)
            if required not in result.stdout:
                raise ValueError('此 Codex 版本不支持共享接入，请先更新原 App')
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError('无法核验 Codex 共享接入能力；原 App 保持不变') from exc


def launch_environment(home, application):
    if takeover_disabled(home):
        return {}
    value = settings(home) if sys.platform in ('darwin', 'win32', 'linux') else None
    if value is None:
        return {}
    if value['application'] != os.path.normcase(str(Path(application).resolve())):
        raise DesktopRuntimeOutdated('Codex 程序已变化，请重新初始化共享接入')
    if sys.platform == 'win32':
        command = _windows_runtime_command(home, value)
        from bridge.platforms.windows.codex_launch import install
        with exclusive_lock(home, 'ordinary-launch'):
            if takeover_disabled(home):
                return {}
            command += ['codex-desktop-launch', '--configuration', str(directory(home)/'settings.json'), '--']
            launcher = install(directory(home), value, ordinary_launch_helper(), command, register_environment=False)
        return {'CODEX_CLI_PATH': str(launcher),
                'CODEX_APP_SERVER_WS_URL': '', 'CODEX_APP_SERVER_FORCE_CLI': '0'}
    launcher = directory(home) / 'codex-cli'
    if (not owned_cli_override(home, str(launcher), set()) or
            any(not Path(part).is_file() for part in value.get('command', []))):
        raise DesktopRuntimeOutdated('共享接入启动器缺失或已变化，请解除或重新初始化')
    info = launcher.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise ValueError('共享接入启动器身份无法确认')
    return {'CODEX_CLI_PATH': str(launcher), 'CODEX_APP_SERVER_WS_URL': '',
            'CODEX_APP_SERVER_FORCE_CLI': '0'}


def ordinary_launch_helper():
    root = project_root()
    if not getattr(sys, 'frozen', False):
        root = root / 'dist'
    return root / 'client-helpers' / ('codex-launcher.exe' if sys.platform == 'win32' else 'codex-launcher')


def enable_ordinary_launch(home, application, *, cancelled=lambda: False):
    """Prepare normal GUI opening without changing the App or restarting it."""
    if cancelled() or takeover_disabled(home):
        return False
    if sys.platform == 'win32':
        value = settings(home)
        if value is None:
            return False
        if value['application'] != os.path.normcase(str(Path(application).resolve())):
            raise DesktopRuntimeOutdated('Codex 程序已变化，请重新初始化共享接入')
        from bridge.platforms.windows import codex_launch
        with exclusive_lock(home, 'ordinary-launch'):
            if takeover_disabled(home):
                return False
            original = codex_launch.capture_environment()
            for previous in (codex_launch.get_environment(), os.environ.get(codex_launch.KEY)):
                if previous and not codex_launch.owned_launcher(previous,directory(home)):
                    raise ValueError('已有其他 Codex 启动配置，保留原配置；当前连接不受影响')
            command = _windows_runtime_command(home, value)
            command += ['codex-desktop-launch', '--configuration', str(directory(home)/'settings.json'), '--']
            # Capture the original registry value/type before first install.
            launcher = codex_launch.install(directory(home), value, ordinary_launch_helper(), command,
                                            register_environment=False)
            if cancelled() or takeover_disabled(home):
                return False
            if codex_launch.capture_environment() != original:
                raise ValueError('系统启动环境已变化，已保留外部修改')
            _record_environment(home,codex_launch,launcher)
            if codex_launch.capture_environment() != original:
                raise ValueError('系统启动环境已变化，已保留外部修改')
            codex_launch.set_environment(launcher)
            if codex_launch.get_environment() != str(launcher):
                raise ValueError('系统启动环境未生效，请在电脑上核对')
        return True
    if sys.platform == 'linux':
        from bridge.platforms.linux.codex_launch import install
        with exclusive_lock(home, 'ordinary-launch'):
            if cancelled() or takeover_disabled(home):
                return False
            value = settings(home)
            if not value or value['application'] != str(Path(application).resolve()):
                raise DesktopRuntimeOutdated('Codex 程序已变化，未接管启动入口')
            install(application, home, directory(home)/'codex-cli')
            return True
    if sys.platform != 'darwin':
        return False
    value = settings(home)
    if value is None:
        return False
    if value['application'] != str(Path(application).resolve()):
        raise DesktopRuntimeOutdated('Codex 程序已变化，请重新初始化共享接入')
    from bridge.platforms.macos import codex_launch
    root = private_directory(directory(home))
    helper = ordinary_launch_helper()
    if not helper.is_file():
        raise ValueError('普通启动接入组件尚未编译')
    with exclusive_lock(home, 'ordinary-launch'):
        if takeover_disabled(home):
            return False
        previous = codex_launch.get_environment()
        if cancelled():
            return False
        gui = private_directory(root / 'gui')
        if previous and not (Path(previous).parent.parent == gui and Path(previous).name == 'codex-launcher'):
            raise ValueError('已有其他 Codex 启动配置，保留原配置；当前连接不受影响')
        digest = hashlib.sha256(helper.read_bytes()).hexdigest()
        generation = private_directory(gui / digest)
        launcher = generation / 'codex-launcher'
        if launcher.is_symlink():
            raise ValueError('普通启动接入组件身份已变化')
        if not launcher.exists():
            shutil.copyfile(helper, launcher, follow_symlinks=False)
            launcher.chmod(0o700)
        elif launcher.is_symlink() or hashlib.sha256(launcher.read_bytes()).hexdigest() != digest:
            raise ValueError('普通启动接入组件身份已变化')
        command = list(value.get('command') or _runtime_command(home))
        command += ['codex-desktop-runtime', '--configuration', str(root / 'settings.json'), '--']
        record = {**value, 'command': command, 'launcher': str(launcher)}
        target = root / 'ordinary-launch.json'
        if cancelled():
            return False
        if not target.exists() or _read(target) != record:
            _write(target, json.dumps(record))
        _record_environment(home,codex_launch,launcher)
        # Retire the old loaded job before the final environment write. An old
        # pre-lock dispatcher may otherwise put its generation back mid-update.
        codex_launch.install_login_environment(launcher)
        current = codex_launch.get_environment()
        if current and not codex_launch.owned_launcher(current, root):
            raise ValueError('已有其他 Codex 启动配置，保留原配置；当前连接不受影响')
        if current != str(launcher):
            codex_launch.set_environment(launcher)
        return True


def ordinary_launch_status(home):
    """A saved receipt is diagnostic history, never current readiness."""
    path = directory(home) / 'ordinary-launch-status.json'
    if not path.exists() and not path.is_symlink():
        return {'state': 'unchecked'}
    value = _read(path)
    if (not isinstance(value, dict) or value.get('version') != VERSION or
            value.get('home') != str(Path(home).resolve()) or
            type(value.get('checkedAt')) not in (int, float) or
            value.get('state') not in ('ready', 'failed') or
            value.get('lastError') is not None and not isinstance(value['lastError'], str)):
        raise ValueError('普通启动登记记录无法核验')
    return {'state': 'unchecked', 'lastCheckedAt': value.get('checkedAt'),
            'lastError': value.get('lastError')}


def current_launch_status(home):
    """Read actual App-owned attachment evidence, independently of registration."""
    try:
        if takeover_disabled(home):
            return {'state': 'disabled'}
        value = settings(home)
        if value is None:
            return {'state': 'unconfigured'}
        active = directory(home) / 'active.json'
        if not active.exists() and not active.is_symlink():
            return {'state': 'not-loaded'}
        record = _read(active)
        if (record.get('version') != VERSION or record.get('home') != value['home'] or
                record.get('cli') != value['cli'] or record['app']['image'] != value['application']):
            raise ValueError('Shared attachment configuration changed')
        if record.get('ready') is not True:
            for kind in ('app', 'host', 'adapter'):
                if kind in record and process_identity(record[kind]['pid']) != record[kind]:
                    raise ValueError('Starting attachment process changed')
            return {'state': 'starting'}
        verify_record(record)
        endpoint = socket_path(home, record['generation'])
        if record.get('socket') != str(endpoint):
            raise ValueError('Shared attachment endpoint changed')
        identity = verified_socket(endpoint)
        if _read(active) != record or verified_socket(endpoint) != identity:
            raise ValueError('Shared attachment changed during verification')
        return {'state': 'loaded', 'appPid': record['app']['pid'],
                'adapterPid': record['adapter']['pid'], 'runtimePid': record['runtime']['pid']}
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        # No endpoint token, command arguments, chat data or process environment.
        return {'state': 'unavailable'}


def record_ordinary_launch_status(home, *, ready=False, error=None):
    """Keep the last failure across gateway restarts, without saving credentials."""
    root = private_directory(directory(home))
    path = root / 'ordinary-launch-status.json'
    previous = ordinary_launch_status(home)
    result = {'state': 'ready' if ready else 'failed', 'checkedAt': time.time(),
              'error': error, 'lastError': error or previous.get('lastError')}
    value = {'version': VERSION, 'home': str(Path(home).resolve()), **result}
    # A status receipt is cheap, but stable maintenance need not write every 30s.
    old = _read(path) if path.exists() else {}
    if (any(old.get(key) != value[key] for key in ('state', 'error', 'lastError')) or
            result['checkedAt'] - old.get('checkedAt', 0) >= 300):
        _write(path, json.dumps(value))
    return result


def repair_ordinary_launch(home, application, cli, *, cancelled=lambda: False):
    """Repair only a completed macOS registration, independently of live tasks.

    Only an explicit repair can use this. No startup loop may reregister it.
    """
    if sys.platform != 'darwin' or cancelled():
        return None
    configured = directory(home) / 'settings.json'
    if not configured.exists() and not configured.is_symlink():
        return None
    with initialization_lock(home):
        if cancelled():
            return None
        try:
            if takeover_disabled(home):
                return None
            value, receipt = settings(home), preparation(home)
            if value is None or receipt is None or receipt['state'] != 'complete':
                return None
            if (value['application'] != str(Path(application).resolve()) or
                    value['cli'] != str(Path(cli).resolve())):
                raise DesktopRuntimeOutdated('Codex 程序已变化，普通启动登记尚未更新')
            ready = enable_ordinary_launch(home, application, cancelled=cancelled)
            if cancelled():
                return None
            return record_ordinary_launch_status(home, ready=ready,
                error=None if ready else '普通启动自动接入尚未登记')
        except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError) as exc:
            return record_ordinary_launch_status(home, error=str(exc))


def process_identity(pid):
    # Keep the protocol independent of the platform identity implementation.
    if sys.platform == 'win32':
        from bridge.platforms.windows.zcode_pipe import _identity
        return _identity(pid, parent=True)
    if sys.platform == 'linux':
        from bridge.platforms.linux.codex_runtime import identity
        return identity(pid)
    from bridge.platforms.macos.force_exit import Native
    value = Native().identity(pid)
    if value['uid'] != os.getuid() or value['ruid'] != os.getuid() or value['zombie']:
        raise ValueError('共享运行时进程身份无法确认')
    return {key: (list(item) if isinstance(item, tuple) else item) for key, item in value.items()}


def spawn_native(config, arguments, **options):
    if sys.platform == 'darwin':
        from bridge.platforms.macos.codex_supervisor import spawn
        script = project_root()/'bridge/platforms/macos/codex-supervisor.cjs'
        return spawn(config['application'], config['cli'], arguments, script, **options)
    return subprocess.Popen([config['cli'], *arguments], **options)


def bind_supervisor(record, child):
    if getattr(child, 'supervisor_pid', None) is not None:
        identity = process_identity(child.supervisor_pid)
        from bridge.platforms.macos.codex_supervisor import node_runtime
        if identity['parent'] != record['adapter']['pid'] or identity['image'] != node_runtime(record['app']['image']):
            raise ValueError('原生监督进程身份已变化')
        record['supervisor'] = identity


def desktop_owner(parent, application):
    """Bind either the original App or its bundled utility host to that App."""
    if parent['image'] == application:
        if sys.platform not in ('win32', 'linux'):
            return parent, None
        try:
            ancestor = process_identity(parent['parent'])
        except (OSError, ValueError):
            return parent, None  # A verified main App need not retain its launcher.
        if ancestor['image'] != application:
            return parent, None
        if process_identity(parent['pid']) != parent:
            raise ValueError('Desktop host generation changed')
        return ancestor, parent
    if sys.platform != 'darwin':
        raise ValueError('Desktop runtime parent is not the selected App')
    frameworks = Path(application).parent.parent / 'Frameworks'
    if frameworks not in Path(parent['image']).parents:
        raise ValueError('Desktop runtime host is outside the selected App')
    app = process_identity(parent['parent'])
    if app['image'] != application or process_identity(parent['pid']) != parent:
        raise ValueError('Desktop runtime host owner changed')
    return app, parent


def verify_record(record):
    """Recheck every process generation, including the optional utility host."""
    parent = record.get('host', record['app'])
    dispatcher = record.get('dispatcher')
    if dispatcher is not None and (sys.platform != 'win32' or dispatcher['parent'] != parent['pid']):
        raise ValueError('Shared runtime dispatcher ancestry changed')
    supervisor = record.get('supervisor')
    if supervisor is not None and (sys.platform != 'darwin' or
            supervisor['parent'] != record['adapter']['pid']):
        raise ValueError('Shared runtime supervisor ancestry changed')
    if (record['adapter']['parent'] != (dispatcher or parent)['pid'] or
            record['runtime']['parent'] != (supervisor or record['adapter'])['pid']):
        raise ValueError('Shared runtime process ancestry changed')
    if 'host' in record and desktop_owner(record['host'], record['app']['image']) != (record['app'], record['host']):
        raise ValueError('Shared runtime host changed')
    for kind in ('app', 'host', 'dispatcher', 'adapter', 'supervisor', 'runtime'):
        if kind in record and process_identity(record[kind]['pid']) != record[kind]:
            raise ValueError('Shared runtime generation changed')


def runtime_alive(identity):
    if sys.platform == 'win32':
        from bridge.platforms.windows.codex_daemon_env import recorded_process_absent
        # A terminated Windows process can retain a PID/handle while image
        # queries already fail. The recorded birth and wait state prove exit.
        if recorded_process_absent(identity['pid'], {'processStartTime': str(identity['created'])}):
            return False
    try:
        current = process_identity(identity['pid'])
    except ProcessLookupError:
        return False
    # If an adapter exits before native shutdown completes, macOS reparents the
    # child. A changed parent alone never permits starting a second writer.
    keys = ('pid', 'created', 'session', 'image') if sys.platform == 'win32' else ('pid', 'birth', 'started', 'image', 'uid', 'ruid')
    return all(current[key] == identity[key] for key in keys)


def require_inactive(record):
    """A failed launch is not permission to create an untracked second writer."""
    identity = record.get('runtime')
    if not identity:
        raise ValueError('原共享运行时启动结果待核对，请在电脑端检查；不会重复启动')
    if record.get('ready') is True or sys.platform == 'win32':
        alive = runtime_alive(identity)
    else:
        try:
            current = process_identity(identity['pid'])
        except ProcessLookupError:
            alive = False
        else:
            # A native shell launcher may exec its bundled binary before the
            # handshake; the process generation remains the same across exec.
            alive = (current['birth'][0] == identity['birth'][0] and
                     all(current[key] == identity[key]
                         for key in ('pid', 'started', 'uid', 'ruid')))
    if alive:
        raise ValueError('原共享运行时尚未退出，请稍后重新检查')


def connect(home, cli):
    """None means never configured; configured but unavailable must fail closed."""
    try:
        if takeover_disabled(home):
            return None
        value = settings(home) if sys.platform in ('darwin', 'win32', 'linux') else None
        if value is None:
            return None
        record = _read(directory(home) / 'active.json')
        if (record.get('version') != VERSION or record.get('ready') is not True or
                record.get('home') != value['home'] or
                record.get('cli') != value['cli'] or value['cli'] != str(Path(cli).resolve()) or
                record['app']['image'] != value['application'] or
                record['adapter']['parent'] != record.get('dispatcher', record.get('host', record['app']))['pid'] or
                record['runtime']['parent'] != record.get('supervisor', record['adapter'])['pid']):
            raise ValueError('Shared runtime owner mismatch')
        verify_record(record)
        if record.get('transport') == 'desktop-stdio':
            from bridge.clients.codex.desktop_host import MetadataClient
            client = MetadataClient(home)
            client.connect()
            return client
        if sys.platform == 'win32':
            from bridge.clients.codex.desktop_runtime_windows import MetadataClient
            client = MetadataClient(directory(home), record)
            client.connect()
            return client
        expected = socket_path(home, record['generation'])
        if record['socket'] != str(expected):
            raise ValueError('Shared runtime socket mismatch')
        endpoint_identity = verified_socket(expected)
        client = CodexAppServer(expected, cli=value['cli'])
        try:
            result = client.connect()
            if Path(result['codexHome']).resolve() != Path(home).resolve():
                raise ValueError('Shared runtime configuration changed')
            for kind in ('app', 'adapter', 'runtime'):
                if process_identity(record[kind]['pid']) != record[kind]:
                    raise ValueError('Shared runtime generation changed during handshake')
            if verified_socket(expected) != endpoint_identity:
                raise ValueError('Shared runtime socket changed during handshake')
            return client
        except Exception:
            client.close()
            raise
    except (OSError, KeyError, TypeError, ValueError, AppServerUnavailable) as exc:
        raise AppServerUnavailable('Codex 原生共享连接尚未就绪，可在账号管理中查看自动准备状态；不会另起运行时重试写入') from exc


def hosted_endpoint(home):
    """An authenticated, live hosted record selects the new control transport."""
    if takeover_disabled(home):
        return None
    value = settings(home) if sys.platform in ('darwin', 'win32', 'linux') else None
    if value is None:
        return None
    active = directory(home) / 'active.json'
    if not active.exists():
        return None
    record = _read(active)
    if record.get('transport') != 'desktop-stdio':
        return None
    if (record.get('version') != VERSION or record.get('ready') is not True or
            record.get('home') != value['home'] or record.get('cli') != value['cli'] or
            record['app']['image'] != value['application']):
        raise ValueError('原生桌面接入记录尚未就绪或归属已变化')
    verify_record(record)
    expected = (r'\\.\pipe\cmb-codex-desktop-' + record['generation'] if sys.platform == 'win32'
                else str(socket_path(home, record['generation'])))
    if record.get('socket') != expected or not isinstance(record.get('controlToken'), str) or len(record['controlToken']) != 64:
        raise ValueError('原生桌面接入端点身份不匹配')
    identity = verified_socket(expected) if sys.platform != 'win32' else None
    return {'path': expected, 'generation': record['generation'], 'controlToken': record['controlToken'],
            'record': record, 'identity': identity}


def verify_hosted_peer(stream, hosted):
    """Bind a Windows pipe to the recorded adapter before sending its secret."""
    if sys.platform != 'win32':
        return  # POSIX already verifies the private socket and its inode.
    from bridge.platforms.windows import local_service
    record = hosted['record']
    value = settings(record['home'])
    if value is None:
        raise ValueError('原生接入配置已变化')
    local_service.require_peer(stream, server=False, expected=record['adapter'],
        verify_image=lambda peer: require_adapter_image(value, peer))


def server_arguments(arguments, socket_path):
    """Select only the Desktop stdio server, preserving every native override."""
    args = list(arguments)
    try:
        i = args.index('app-server')
    except ValueError:
        return None
    # Keep global feature/config additions before the unchanged subcommand.
    # One-shot native invocations never consume a Desktop initialize message.
    if any(token in ('--help', '-h', '--version', '-V') for token in args[:i]):
        return None
    result = args[:i + 1]
    i += 1
    auxiliary_position = True
    while i < len(args):
        token = args[i]
        if token in ('-c', '--config') and i + 1 < len(args):
            result.extend(args[i:i + 2]); i += 2
        elif token.startswith('--config=') or token == '--analytics-default-enabled':
            result.append(token); i += 1
        elif token in ('--plugin-mcp-launch-cwd', '--mcp-launch-cwd'):
            if i + 3 >= len(args):
                return None
            result.extend(args[i:i + 4]); i += 4
        elif token == '--stdio':
            i += 1
        elif token == '--listen' and i + 1 < len(args) and args[i + 1] == 'stdio://':
            i += 2
        elif token == '--listen=stdio://':
            i += 1
        elif (token == '--listen' or token.startswith('--listen=') or
              token in ('--print-startup-config', '--startup-oauth', '--startup-sign-out',
                        '--help', '-h', '--version', '-V') or
              auxiliary_position and token in ('proxy', 'daemon', 'generate-ts', 'generate-json-schema')):
            # Startup actions finish without initialize, even while App stdin
            # stays open. Match actions, not metadata such as --startup-client-info.
            return None  # Auxiliary commands and explicit other transports stay native.
        else:
            # Feature additions may add startup flags while keeping the same
            # stdio/initialize contract. Preserve them for the native parser;
            # the App's primary initialize and owner proof still gate sharing.
            # A value after an unknown flag may itself spell "proxy"/"daemon".
            auxiliary_position = False
            result.append(token); i += 1
    return [*result, '--listen', 'unix://' + str(socket_path)]
