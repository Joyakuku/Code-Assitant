part of 'transport.dart';

/// Login and credential adoption must interpret contradictory proofs alike.
/// Older gateways omit authStatus on success.
AuthFailure? invalidAuthentication(Json data) {
  if (data['authStatus'] == 'revoked' || data['authenticated'] == false) {
    return AuthFailure.expired;
  }
  if (data['authenticated'] != true ||
      data.containsKey('authStatus') && data['authStatus'] != 'authenticated') {
    return AuthFailure.protocol;
  }
  return null;
}

/// Keep only protocol flags. Gateway error text must never become part of a
/// log or an authorization decision.
class GatewayHttpFailure extends HttpException {
  GatewayHttpFailure(this.status, {this.code, this.revoked = false})
    : super('网关请求失败 ($status)');
  final int status;
  final String? code;
  final bool revoked;
  bool get denied => status == 401 || status == 403 || revoked;
  bool get sessionDenied =>
      status == 403 && !revoked && code == 'session_denied';
  bool get cursorChanged =>
      status == 409 && !revoked && code == 'sync_cursor_changed';

  static Future<GatewayHttpFailure> fromResponse(
    HttpClientResponse response,
    NetworkSample? sample, {
    required bool identity,
  }) async {
    final status = response.statusCode;
    if (status < 400 || status >= 600 || status == 401) {
      unawaited(response.listen(null).cancel());
      return GatewayHttpFailure(status);
    }
    // A proxy error can coexist with explicit revocation. Only inspect a
    // complete small body, under one deadline even for trickled responses.
    final bytes = BytesBuilder(copy: false);
    final stream = StreamIterator<List<int>>(response);
    final elapsed = Stopwatch()..start();
    try {
      while (true) {
        final left = const Duration(seconds: 2) - elapsed.elapsed;
        if (left <= Duration.zero) return GatewayHttpFailure(status);
        if (!await stream.moveNext().timeout(left)) break;
        final chunk = stream.current;
        if (bytes.length + chunk.length > 4096) {
          return GatewayHttpFailure(status);
        }
        sample?.received(chunk.length);
        bytes.add(chunk);
      }
      final data = obj(jsonDecode(utf8.decode(bytes.takeBytes())));
      if (data.containsKey('authStatus') &&
              data['authStatus'] != 'authenticated' ||
          data['authenticated'] == false) {
        return GatewayHttpFailure(status, revoked: true);
      }
      if (!identity && !data.containsKey('authStatus')) {
        final code = data['code'];
        if (status == 403 && code == 'session_denied' ||
            status == 409 &&
                const {
                  'desktop_unavailable',
                  'background_unavailable',
                  'sync_cursor_changed',
                }.contains(code)) {
          return GatewayHttpFailure(status, code: code);
        }
      }
    } catch (_) {
      // Even a truncated error is still a rejection.
    } finally {
      unawaited(stream.cancel().catchError((Object _) {}));
    }
    return GatewayHttpFailure(status);
  }
}

// Only promote an HttpException issued by the socket itself. A protocol
// rejection or a local validation error may also use HttpException.
final class _NetworkInterruption extends HttpException {
  const _NetworkInterruption() : super('网关连接中断');
}

bool _networkHttpError(Object? error) =>
    error is HttpException && error is! GatewayHttpFailure;

Future<T> _readHeaders<T>(Future<T> operation) async {
  try {
    return await operation;
  } on HttpException catch (error) {
    if (!_networkHttpError(error)) rethrow;
    throw const _NetworkInterruption();
  }
}

bool interruptedNetwork(Object failure) =>
    failure is SocketException ||
    failure is _NetworkInterruption ||
    failure is PrivateFailure && failure.retryable;

/// Only positively identified connectivity failures may retain a reader.
/// Use for passive reads only. No write is ever retried here.
bool transientReadFailure(Object failure) =>
    failure is TimeoutException ||
    interruptedNetwork(failure) ||
    failure is GatewayHttpFailure &&
        !failure.denied &&
        (failure.status >= 500 ||
            failure.status == 408 ||
            failure.status == 429 ||
            failure.status == 409 &&
                const {
                  'desktop_unavailable',
                  'background_unavailable',
                }.contains(failure.code));

/// Timeout or cancellation may release only the affected request.
class _OpeningRequest {
  HttpClientRequest? _request;
  bool _closed = false;
  void cancel() {
    _closed = true;
    _request?.abort();
    _request = null;
  }
}
