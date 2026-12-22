"""Bind a locally confirmed wallet to a verified Codex API route."""
from concurrent.futures import Future, TimeoutError
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import stat
import threading
import time

from bridge.clients.codex import wegoo

ENTRY = re.compile(r'codex(?::[a-f0-9]{32})?')
DIGEST = re.compile('[a-f0-9]{64}')


def _digest(*parts):
    return hashlib.sha256(json.dumps(parts, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def _route(config):
    profile = (config.get('profiles') or {}).get(config.get('profile')) or {}
    effective = {**config, **profile}
    provider = effective.get('model_provider') or 'openai'
    definition = (effective.get('model_providers') or {}).get(provider) or {}
    endpoint = definition.get('base_url')
    if provider == 'openai' and not endpoint:
        endpoint = effective.get('openai_base_url') or os.environ.get('OPENAI_BASE_URL')
    if not isinstance(endpoint, str) or endpoint.removesuffix('/') not in wegoo.BASES:
        return None
    if any(definition.get(k) for k in ('auth', 'gateway_oauth', 'env_http_headers', 'http_headers', 'query_params', 'aws')):
        return None
    # Do not treat a custom provider name or an API-shaped account as proof.
    # AccountRPC runs in this same environment. File credentials are valid only
    # for a provider that actually uses shared OpenAI authentication.
    return (provider, endpoint, definition.get('env_key'), definition.get('requires_openai_auth') is True,
            definition.get('experimental_bearer_token'), config.get('profile'))


def scope(server, entry, account, rpc):
    """None means a different provider. Empty means an unverified Wegoo owner."""
    if not ENTRY.fullmatch(entry):
        return None
    route = _route(rpc.request('config/read', {'includeLayers': False})['config'])
    return _local_identity(server, entry, account, route) if route else None


def _local_identity(server, entry, account, expected=None):
    credentials = _local_credentials(server, entry, account, expected)
    return credentials[0] if credentials else ''


def _local_credentials(server, entry, account, expected=None):
    from bridge.features.endpoints.registry import load_toml
    home = account.home.resolve()
    local = _route(load_toml((home / 'config.toml').read_text(encoding='utf-8')))
    if not local or (expected and local != expected):
        return None
    provider, _, env_key, shared_auth, bearer, _ = local
    if env_key and bearer:
        return None
    if env_key:
        key = os.environ.get(env_key)
    elif bearer:
        key = bearer
    elif shared_auth or provider == 'openai':
        try:
            auth = json.loads((home / 'auth.json').read_bytes())
        except FileNotFoundError:
            auth = {}
        if auth.get('tokens') or auth.get('auth_mode') not in (None, 'apikey'):
            return None
        key = auth.get('OPENAI_API_KEY') or os.environ.get('OPENAI_API_KEY')
        if os.environ.get('OPENAI_API_KEY') not in (None, key):
            return None
    else:
        return None
    if not isinstance(key, str) or not key.strip():
        return None
    return _digest('wegoo-v1', server.auth.draft_identity, entry, str(home), local, key), local[1], key


def current_scope(server, entry):
    if not isinstance(entry, str) or not ENTRY.fullmatch(entry):
        raise ValueError('请选择本机 Codex 接入')
    manager = server.desktop_sessions
    if manager is None or manager.navigation_clients().count(entry) != 1:
        raise ValueError('请先开启所选的本机 Codex 接入')
    manager.require_enabled(entry)
    target = server.bridge if entry == 'codex' else server.bridge.for_host(entry)
    account = target.account
    with account.lock, account.rpc() as rpc:
        result = scope(server, entry, account, rpc) if account.context(rpc).get('loginType') == 'api' else None
    manager.require_enabled(entry)
    return result


def local_scope(server, value):
    """Read-only local control. Neither credential nor upstream profile crosses IPC."""
    if set(value) != {'action', 'entry'}:
        raise ValueError('钱包核验参数无效')
    try:
        identity = current_scope(server, value['entry'])
    except (OSError, ValueError, RuntimeError, AttributeError, KeyError, TypeError):
        identity = None
    if not identity:
        raise ValueError('请核对已启用的本机 Codex 接入、Wegoo 官方地址和账号配置')
    return {'scope': identity}


def path_for(directory, entry):
    if not ENTRY.fullmatch(entry):
        raise ValueError('请选择本机 Codex 接入')
    root = Path(directory) / 'wallets'
    if root.is_symlink():
        raise ValueError('钱包目录不能使用符号链接')
    return root / (_digest(entry) + '.json')


def _private(path, directory):
    info = path.lstat()
    expected = stat.S_ISDIR if directory else stat.S_ISREG
    if not expected(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
        raise ValueError('请核对钱包文件归属与权限')


def load(path, identity):
    if not identity or not path.exists():
        return None
    if os.name == 'nt':
        from bridge.platforms.windows.local_service import read_record
        row = read_record(path)
    else:
        _private(path.parent, True)
        _private(path, False)
        if path.stat().st_size > 4096:
            return None
        row = json.loads(path.read_bytes())
    if (not isinstance(row, dict) or row.get('scope') != identity or
            not isinstance(row.get('token'), str) or not wegoo.TOKEN.fullmatch(row['token']) or
            not isinstance(row.get('generation'), str) or not DIGEST.fullmatch(row['generation'])):
        return None
    return row


def save(path, identity, token):
    if not DIGEST.fullmatch(identity) or not wegoo.TOKEN.fullmatch(token):
        raise ValueError('请使用 Wegoo 账户访问令牌')
    row = dict(scope=identity, generation=secrets.token_hex(32), token=token)
    if os.name == 'nt':
        from bridge.platforms.windows.local_service import write_record
        write_record(path, row)
    else:
        from .accounts import private_json
        path.parent.mkdir(exist_ok=True, mode=0o700)
        _private(path.parent, True)
        private_json(path, row)


class WalletCache:
    """One cached value per local account service. No credentials in the cache."""

    def __init__(self):
        self.lock = threading.Lock()
        self.cached = None
        self.pending = {}

    def discard(self, binding=None):
        with self.lock:
            if not binding or self.cached and self.cached[0] == binding:
                self.cached = None

    def read(self, binding, refresh, fetch):
        with self.lock:
            if not refresh and self.cached and self.cached[0] == binding:
                _, at, value = self.cached
                if 0 <= time.monotonic() - at < 300 and 0 <= time.time() - value['updatedAt'] < 300:
                    return value
            future = self.pending.get(binding)
            if future is None:
                self.cached = None
                if len(self.pending) >= 2:
                    return dict(status='unavailable')
                self.pending[binding] = owner = Future()
        if future is not None:
            try:
                return future.result(timeout=11)
            except TimeoutError:
                return dict(status='unavailable')
        result = dict(status='unavailable')
        try:
            amount = fetch()
            result = dict(status='ok', updatedAt=int(time.time()), **amount)
        except wegoo.WalletError as error:
            result = dict(status=error.args[0])
        finally:
            with self.lock:
                self.pending.pop(binding)
                if result['status'] == 'ok':
                    self.cached = binding, time.monotonic(), result
                owner.set_result(result)
        return result


def read(server, entry, identity, account, refresh, *, key_quota=False):
    path = path_for(server.bridge.data_dir, entry)
    row = load(path, identity)
    empty = dict(kind='wallet', source='Wegoo', entry=entry, status='unbound', windows=[], binding='')
    if not row and (not key_quota or not identity):
        account.wallet_cache.discard()
        return dict(empty, kind='keyQuota') if key_quota else empty
    if row:
        binding = _digest(identity, row['generation'], row['token'])
    else:
        empty['kind'] = 'keyQuota'
        binding = _digest('wegoo-key-limit', identity)

    def permitted():
        return (server.desktop_sessions.navigation_clients().count(entry) == 1 and
                _local_identity(server, entry, account) == identity and load(path, identity) == row)

    def fetch():
        if row:
            return wegoo.balance(row['token'], permitted=permitted)
        credentials = _local_credentials(server, entry, account)
        if not credentials or credentials[0] != identity:
            raise wegoo.WalletError('unbound')
        return wegoo.key_quota(credentials[1], credentials[2], permitted=permitted)

    result = account.wallet_cache.read(binding, refresh, fetch)
    # The account lock must never cover the third-party network round trip.
    if current_scope(server, entry) != identity or load(path, identity) != row:
        account.wallet_cache.discard(binding)
        return empty
    if result.get('status') == 'ok':
        remaining = 300 - int(time.time() - result['updatedAt'])
        if not 0 < remaining <= 300:
            return dict(empty, status='unavailable')
        result = dict(result, validFor=remaining)
    return dict(empty, binding=binding, **result)
