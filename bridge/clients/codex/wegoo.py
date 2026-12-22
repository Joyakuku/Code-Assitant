"""Wegoo account wallet. The model credential is never an HTTP credential here."""
import http.client
import json
import re
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP

from bridge.features.auth.tls import client_context

HOST = 'ai.wegoo.site'
BASES = ('https://' + HOST, 'https://' + HOST + '/v1')
TOKEN = re.compile(r'nap_[A-Za-z0-9_-]{8,512}')
MAX_BYTES = 256 * 1024


class WalletError(Exception):
    """A safe status code, never an upstream message or profile."""


def _get(token=None):
    # HTTPSConnection never follows redirects, shares cookies or reads .netrc.
    path = '/api/status' if token is None else '/api/user/self'
    headers = {'Accept': 'application/json'}
    if token is not None:
        headers['Authorization'] = 'Bearer ' + token
    connection = None
    try:
        connection = http.client.HTTPSConnection(HOST, timeout=5, context=client_context())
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
        if not isinstance(body, dict) or body.get('success') is not True or not isinstance(body.get('data'), dict):
            raise WalletError('unavailable')
        return body['data']
    except (OSError, http.client.HTTPException, ValueError, RecursionError, InvalidOperation):
        raise WalletError('unavailable') from None
    finally:
        if connection is not None:
            connection.close()


def _positive(value):
    if type(value) not in (int, Decimal) or not Decimal(value).is_finite() or not 0 < value <= 10**12:
        raise WalletError('unitUnknown')
    return Decimal(value)


def balance(token, *, permitted=lambda: True):
    if not isinstance(token, str) or not TOKEN.fullmatch(token):
        raise WalletError('unauthorized')
    config = _get()
    currency = config.get('quota_display_type')
    if config.get('display_in_currency') is not True or currency not in ('CNY', 'USD'):
        raise WalletError('unitUnknown')
    unit = _positive(config.get('quota_per_unit'))
    rate = _positive(config.get('usd_exchange_rate')) if currency == 'CNY' else Decimal(1)
    # Authorization may have changed while the public metering read was in flight.
    if not permitted():
        raise WalletError('unbound')
    quota = _get(token).get('quota')
    if type(quota) is not int or abs(quota) > 2**63:
        raise WalletError('unavailable')
    try:
        value = Decimal(quota) * rate / unit
        # Preserve small and negative balances. Never round a debt down to zero.
        precision = max(2, min(12, -value.normalize().as_tuple().exponent))
        rounded = value.quantize(Decimal(1).scaleb(-precision), rounding=ROUND_HALF_UP)
        if (quota and not rounded) or abs(rounded) >= 10**16:
            raise WalletError('unitUnknown')
        return dict(amount=format(rounded, 'f'), currency=currency, precision=precision)
    except ArithmeticError:
        raise WalletError('unitUnknown') from None
