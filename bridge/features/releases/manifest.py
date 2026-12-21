"""Authenticated release bytes. Trust roots are compiled into each consumer."""
import base64
import hashlib
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

REPO = 'Joyakuku/Code-Assitant'
ROOT = 'https://github.com/' + REPO + '/releases/download/'
PROTOCOL = 1
PUBLIC_KEY = 'kErkXJSNnqbPSO30gFpBhWiJTowzxqcLc91OcTLq8QI='
LIMIT = 131072
ASSETS = {
    ('android', 'public'): 'Code-Assitant-Android.apk',
    ('android', 'local'): 'Code-Assitant-Android-unsigned.apk',
    ('harmony', 'local'): 'Code-Assitant-HarmonyOS-arm64-unsigned.hap',
    ('gateway', 'public'): 'Code-Assitant-Gateway.zip',
}


def digest(path):
    result = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 512), b''):
            result.update(chunk)
    return result.hexdigest()


def authenticate(raw, signature):
    if not 0 < len(raw) <= LIMIT or len(signature) != 64:
        raise ValueError('更新清单或签名长度无效')
    key = base64.b64decode(PUBLIC_KEY, validate=True)
    try:
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
        from cryptography.exceptions import InvalidSignature
    except ImportError:
        # Source installs still run without pip on platforms with OpenSSL 3.
        program = shutil.which('openssl')
        if not program:
            raise ValueError('更新验签需要 cryptography 或 OpenSSL 3')
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / 'key').write_bytes(bytes.fromhex('302a300506032b6570032100') + key)
            (root / 'data').write_bytes(raw)
            (root / 'sig').write_bytes(signature)
            result = subprocess.run([program, 'pkeyutl', '-verify', '-pubin', '-keyform', 'DER',
                                     '-inkey', 'key', '-rawin', '-in', 'data', '-sigfile', 'sig'],
                                    cwd=root, capture_output=True, timeout=10)
            if result.returncode:
                raise ValueError('无法验证更新签名，请检查 OpenSSL 3 或安装 cryptography')
    else:
        try:
            Ed25519PublicKey.from_public_bytes(key).verify(signature, raw)
        except InvalidSignature:
            raise ValueError('更新签名不符') from None


def verify(raw, signature):
    authenticate(raw, signature)
    return validate(raw)


def unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError('重复的清单字段')
    return obj


def validate(raw):
    value = json.loads(raw.decode('utf-8'), object_pairs_hook=unique)
    def number(n):
        return type(n) is int and 0 < n <= 2147483647
    def matches(pattern, text):
        return isinstance(text, str) and re.fullmatch(pattern, text)
    if not (isinstance(value, dict) and type(value.get('schema')) is int and value['schema'] == 1
            and value.get('keyId') == 'v1' and number(value.get('seq'))
            and matches(r'v\d+\.\d+\.\d+', value.get('tag'))
            and matches('[a-f0-9]{40}', value.get('commit'))
            and isinstance(value.get('notes'), str) and len(value['notes']) <= 24000
            and isinstance(value.get('assets'), list)):
        raise ValueError('不支持的更新清单')
    expected = ASSETS.copy()
    for item in value['assets']:
        if not isinstance(item, dict) or not all(isinstance(item.get(k), str) for k in ('platform', 'channel')):
            raise ValueError('无效平台')
        name = expected.pop((item['platform'], item['channel']), None)
        if not (name and item.get('name') == name and item.get('url') == ROOT + value['tag'] + '/' + name
                and matches(r'\d+\.\d+\.\d+', item.get('version'))
                and matches('[0-9a-f]{64}', item.get('sha256'))
                and all(number(item.get(k)) for k in ('build', 'size', 'minProtocol', 'maxProtocol'))
                and item['size'] <= 512 * 1024**2 and item['minProtocol'] <= item['maxProtocol']):
            raise ValueError('更新附件或协议范围无效')
    if expected:
        raise ValueError('缺少更新附件')
    return value
