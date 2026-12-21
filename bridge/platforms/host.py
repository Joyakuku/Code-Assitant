"""Closed host registry. Runtime descriptors select no code or import paths."""
import json
import platform
from pathlib import Path
import re
import sys


CONTRACT = 1
SYSTEMS = {'linux': 'linux', 'win32': 'windows', 'darwin': 'macos'}
ARCHES = {'AMD64': 'x86_64', 'x86_64': 'x86_64', 'aarch64': 'arm64', 'arm64': 'arm64'}
TARGETS = {'linux': 'x86_64', 'windows': 'x86_64', 'macos': 'arm64'}
ADAPTERS = {
    'linux': ('linux/gateway_service', 'linux/discovery', 'posix/transport', 'posix/terminal', 'posix/gateway_serve'),
    'windows': ('windows/serve', 'windows/discovery', 'windows/transport', 'windows/terminal', 'windows/gateway_serve'),
    'macos': ('macos/serve', 'macos/discovery', 'posix/transport', 'posix/terminal', 'posix/gateway_serve'),
}


def verify(root):
    descriptor = Path(root) / 'gateway-host.json'
    if not descriptor.exists():
        return None  # portable source and the v1 compatibility archive
    value = json.loads(descriptor.read_text(encoding='utf-8'))
    host = SYSTEMS.get(sys.platform)
    if (not host or not isinstance(value, dict) or value.get('host') != host or
            value.get('arch') != TARGETS[host] or value['arch'] != ARCHES.get(platform.machine()) or
            type(value.get('contract')) is not int or value['contract'] != CONTRACT or
            not all(isinstance(value.get(k), str) and re.fullmatch('[0-9a-f]{40}', value[k]) for k in ('core', 'source'))):
        raise ValueError('网关系统、架构或核心契约不匹配')
    for adapter in ADAPTERS[host]:
        if not (Path(root) / 'bridge/platforms' / (adapter + '.py')).is_file():
            raise ValueError('缺少本机网关适配器')
    return value
