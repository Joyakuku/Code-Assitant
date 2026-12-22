"""Wegoo wallet and model-key limits use separate credentials and destinations."""
import http.client
import json
import re
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP

from bridge.features.auth.tls import client_context

HOST = 'ai.wegoo.site'
# These model routes identify the provider only. Wallet requests always use HOST.
BASES = (
    'https://' + HOST, 'https://' + HOST + '/v1',
    'https://api-us.wegoo.site/v1',
    'https://api-cn.wegoo.ai/v1',
    'https://api-cf.wegoo.ai/v1',
    'https://api-us.wegoo.ai/v1',
)
TOKEN = re.compile(r'nap_[A-Za-z0-9_-]{8,512}')
MAX_BYTES = 256 * 1024


class WalletError(Exception):
    """A safe status code, never an upstream message or profile."""


def _request(host, path, token=None):
    # HTTPSConnection never follows redirects, shares cookies or reads .netrc.
    headers = {'Accept': 'application/json'}
    if token is not None:
        headers['Authorization'] = 'Bearer ' + token
    connection = None
    try:
        connection = http.client.HTTPSConnection(host, timeout=5, context=client_context())
        connection.request('GET', path, headers=headers)
        response = connection.getresponse()
        if token and response.status in (401, 403):
            raise WalletError('unauthorized')
        if response.status != 200:
            raise WalletError('unavailable')
        data = response.read(MAX_BYTES + 1)
        if len(data) > MAX_BYTES:
            raise WalletError('unavailable')
        body = json.loads(data, parse_float=Decimal)
        if (not isinstance(body, dict) or 'error' in body or
                ('success' in body and body['success'] is not True)):
            raise WalletError('unavailable')
        return body
    except (OSError, http.client.HTTPException, ValueError, RecursionError, InvalidOperation):
        raise WalletError('unavailable') from None
    finally:
        if connection is not None:
            connection.close()


def _get(token=None):
    body = _request(HOST, '/api/status' if token is None else '/api/user/self', token)
    if body.get('success') is not True or not isinstance(body.get('data'), dict):
        raise WalletError('unavailable')
    return body['data']


def _positive(value):
    if type(value) not in (int, Decimal) or not Decimal(value).is_finite() or not 0 < value <= 10**12:
        raise WalletError('unitUnknown')
    return Decimal(value)


def _meter():
    config = _get()
    currency = config.get('quota_display_type')
    if config.get('display_in_currency') is not True or currency not in ('CNY', 'USD'):
        raise WalletError('unitUnknown')
    return config, currency


def balance(token, *, permitted=lambda: True):
    if not isinstance(token, str) or not TOKEN.fullmatch(token):
        raise WalletError('unauthorized')
    config, currency = _meter()
    unit = _positive(config.get('quota_per_unit'))
    rate = _positive(config.get('usd_exchange_rate')) if currency == 'CNY' else Decimal(1)
    # Authorization may have changed while the public metering read was in flight.
    if not permitted():
        raise WalletError('unbound')
    quota = _get(token).get('quota')
    if type(quota) is not int or abs(quota) > 2**63:
        raise WalletError('unavailable')
    try:
        return _money(Decimal(quota) * rate / unit, currency)
    except ArithmeticError:
        raise WalletError('unitUnknown') from None


def _money(value, currency):
    try:
        # Preserve small and negative balances. Never round a debt down to zero.
        precision = max(2, min(12, -value.normalize().as_tuple().exponent))
        rounded = value.quantize(Decimal(1).scaleb(-precision), rounding=ROUND_HALF_UP)
        if (value and not rounded) or abs(rounded) >= 10**16:
            raise WalletError('unitUnknown')
        return dict(amount=format(rounded, 'f'), currency=currency, precision=precision)
    except ArithmeticError:
        raise WalletError('unitUnknown') from None


def _billing_number(body, field):
    value = body.get(field)
    if type(value) not in (int, Decimal) or not Decimal(value).is_finite() or not 0 <= value < 10**18:
        raise WalletError('unavailable')
    return Decimal(value)


def key_quota(endpoint, key, *, permitted):
    # Only use the same reviewed origin as the active model, never a supplied usage URL.
    base = endpoint.removesuffix('/')
    if base not in BASES or not re.fullmatch(r'sk-[A-Za-z0-9_.-]{8,512}', key):
        raise WalletError('unavailable')
    host = base.removeprefix('https://').removesuffix('/v1')

    def billing(resource, field):
        if not permitted():
            raise WalletError('unbound')
        return _billing_number(_request(host, '/v1/dashboard/billing/' + resource, key), field)

    limit = billing('subscription', 'hard_limit_usd')
    if limit == 100_000_000:  # Wegoo's sentinel, not a monetary amount.
        return {'unlimited': True}
    _, currency = _meter()
    # Billing uses the console currency already. Only usage is scaled by 100.
    used = billing('usage', 'total_usage')
    return _money(limit - used / 100, currency)
