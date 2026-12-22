"""Minimal quota projection for one enabled route, without account management data."""
import hashlib
import math
import time

from .account import AccountError
from . import wallet


def number(value):
    return type(value) in (int, float) and 0 <= value <= 2**53 and math.isfinite(value)


def project(entry, source, scope, usage):
    now = time.time()
    checked = usage.get('updatedAt') or usage.get('checkedAt')
    binding = hashlib.sha256(repr((entry, scope)).encode()).hexdigest() if scope else ''
    result = dict(status='unavailable', source=source, binding=binding, windows=[])
    if usage.get('status') == 'unsupported':
        return dict(result, status='unsupported')
    if (not binding or usage.get('error') or usage.get('status') == 'error' or
            not number(checked) or not 0 <= now - checked < 300):
        return result
    deadline = checked + 300
    complete = True
    for limit in usage.get('limits') or []:
        for window in limit.get('windows') or []:
            if window.get('unit') not in (None, '%', 'tokens'):
                complete = False
                continue
            tokens = window.get('unit') == 'tokens'
            remaining = window.get('remaining' if tokens else 'remainingPercent')
            reset = window.get('resetsAt')
            bounds = [v for v in (reset, window.get('validUntil')) if v is not None]
            if (not number(remaining) or not tokens and remaining > 100 or
                    any(not number(v) or v - now < 1 for v in bounds)):
                complete = False
                continue
            deadline = min([deadline, *bounds])
            label = str(limit.get('name') or source)[:100]
            duration = window.get('windowDurationMins')
            if number(duration) and duration:
                divisor, unit = (1440, '天') if duration % 1440 == 0 else (
                    (60, '小时') if duration % 60 == 0 else (1, '分钟'))
                label += f' · {int(duration / divisor) if divisor > 1 else duration} {unit}'
            item = dict(label=label, remaining=remaining, unit='tokens' if tokens else '%')
            if number(reset):
                item['resetAt'] = int(reset)
            result['windows'].append(item)
    if deadline - now < 1:
        result['windows'].clear()
    if result['windows']:
        exhausted = complete and all(w['remaining'] == 0 for w in result['windows'])
        result.update(updatedAt=int(checked), validFor=int(deadline - now),
                      status='exhausted' if exhausted else 'ok')
    return result


def read(server, entry, *, money=False, refresh=False, key_quota=False):
    manager = server.desktop_sessions
    def check():
        if manager:
            if manager.navigation_clients().count(entry) != 1:
                raise PermissionError('此接入不可用')
            manager.require_enabled(entry)
        elif entry != 'codex':
            raise PermissionError('此接入不可用')
    check()
    client = entry.split(':')[0]
    source = {'codex': 'OpenAI', 'zcode': 'ZCode'}.get(client, client)
    scope = None
    usage = {'status': 'unsupported'}
    try:
        if client == 'codex':
            target = server.bridge if entry == 'codex' else server.bridge.for_host(entry)
            account = target.account
            identity = None
            with account.lock, account.rpc() as rpc:
                context = account.context(rpc)
                if context.get('loginType') == 'chatgpt':
                    scope = context['_routeCacheKey']
                    usage = account.limits(rpc, context, refresh=refresh)
                    if account.context(rpc).get('_routeCacheKey') != scope:
                        scope, usage = None, {}
                elif context.get('loginType') == 'api':
                    source = 'Codex API'
                    if money:
                        identity = wallet.scope(server, entry, account, rpc)
                        if identity is not None and not hasattr(account, 'wallet_cache'):
                            account.wallet_cache = wallet.WalletCache()
                else:
                    usage = {}
            if identity is not None:
                check()
                result = wallet.read(server, entry, identity, account, refresh, key_quota=key_quota)
                check()
                return result
        elif client == 'zcode':
            adapter = manager.resolve_instance(client, entry, require_enabled=True) if ':' in entry else manager
            store = adapter._account_store(client)
            with store.lock:
                info = store.public()
                rows = [r for r in info['accounts'] if r['id'] == info['activeId'] and r.get('canReadQuota')]
                if len(rows) == 1 and store.quota_cache:
                    scope = store.quota_cache[0]
                    usage = rows[0].get('usage') or {}
    except (OSError, AccountError, KeyError, RuntimeError, ValueError, TypeError, AttributeError):
        scope, usage = None, {}
    check()
    return project(entry, source, scope, usage)
