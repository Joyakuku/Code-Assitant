import 'package:flutter/foundation.dart' show compute;
import 'network_timing.dart';
import 'reading_journal.dart';
import 'dart:async';
import 'update_frames.dart';
import 'draft_usage.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';

typedef Json = Map<String, dynamic>;
Json obj(dynamic value) => value is Json ? value : {};
List<Json> rows(dynamic value) =>
    value is List ? value.whereType<Json>().toList() : [];
String str(dynamic v) => v is String ? v : '';
String encode(String value) => Uri.encodeQueryComponent(value);

String serveHost(String address) {
  final m = RegExp(
    r'^https://([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.ts\.net)(?::443)?/?$',
  ).firstMatch(address.trim().toLowerCase());
  if (m == null) throw const FormatException('请输入 Tailscale Serve 的 HTTPS 根地址');
  return m[1]!;
}

// Compare the entire verified wire projection, including capability and
// request fields. A message version alone is not a permission/cache key.
bool samePayload(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (!samePayload(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !samePayload(a[key], b[key])) return false;
    }
    return true;
  }
  return a == b;
}

abstract class Transport {
  Future<void> connect(String host, void Function(String) report);
  Future<void> close();
  Future<void> forget(String host);
  Future<String?> read(String name);
  Future<void> save(String name, String? value);

  /// Compare the encrypted local records and commit all draft changes at once.
  Future<bool> replaceDraft(
    Map<String, String?> expected,
    Map<String, String?> changes,
  );
  Future<Json> request(String path, [Json? body]);
  Stream<void> updates(List<Json> specs);
}

abstract interface class FrameTransport {
  Stream<Set<int>> observedUpdates(List<Json> specs, void Function() observed);
}

abstract interface class SuspendableTransport {
  Future<void> park();
}

class PrivateFailure implements Exception {
  const PrivateFailure(this.reason, {this.retryable = false});
  final String reason;
  final bool retryable;

  factory PrivateFailure.fromPhase(String phase) => PrivateFailure(
    switch (phase) {
      'storage' => '无法读取本机私网身份，请检查存储或重置授权',
      'missing' => '私网中找不到这台电脑，请核对地址和设备授权',
      'changed' => '网络已改变，请重新连接电脑',
      'parked' => '私网节点已暂停，请重试',
      'closing' || 'closed' => '私网连接已关闭，请重试',
      'failed' => '私网节点启动或代理连接失败，请重试',
      'offline' => '电脑暂时无法访问，请检查私网和电脑在线状态',
      'timeout' => '私网连接超时，请检查网络和设备授权',
      _ => '私网未就绪，请检查网络和设备授权',
    },
    retryable: const {
      // Native lifecycle and proxy failures carry no authorization verdict.
      'parked',
      'closing',
      'closed',
      'failed',
      'changed',
      'offline',
      'timeout',
      'dialing',
      'starting',
    }.contains(phase),
  );
}

abstract interface class BinaryTransport {
  Future<Json> upload(String path, Uint8List data);
  Future<BinaryResponse> download(
    String path, {
    String? range,
    String? ifRange,
  });
}

abstract interface class PreviewTransport {
  Future<BinaryResponse> previewImage(String path, String? validator);
}

enum AuthFailure { protocol, version, incomplete, expired, entry, changed }

class GatewayIdentityRejected extends StateError {
  final AuthFailure reason;
  GatewayIdentityRejected([this.reason = AuthFailure.changed])
    : super(
        reason == AuthFailure.version
            ? '网关版本不匹配，请手动更新电脑网关和手机应用后重新连接'
            : '身份核验失败，请重新连接电脑',
      );
}

class GatewayHttpFailure extends HttpException {
  GatewayHttpFailure(this.status) : super('网关请求失败 ($status)');
  final int status;
  bool get denied => status == 401 || status == 403;
}

// Only positively identified connectivity failures may keep a reader.
// Unknown schema, identity and permission errors fail closed.
bool transientReadFailure(Object failure) =>
    failure is TimeoutException ||
    failure is SocketException ||
    failure is GatewayHttpFailure &&
        (failure.status >= 500 ||
            failure.status == 408 ||
            failure.status == 429) ||
    failure is PrivateFailure && failure.retryable;

class TerminalMissing implements Exception {}

class UploadNameConflict extends StateError {
  static const reason = '同名文件已存在，请修改上传文件名';
  UploadNameConflict() : super(reason);
}

class BinaryResponse {
  BinaryResponse(
    this.status,
    this.length,
    this.etag,
    this.contentRange,
    this.data, {
    this.chunkHash = "",
    this.cacheControl = '',
    this.mime = '',
  });
  final int status, length;
  final String etag, contentRange, chunkHash, cacheControl, mime;
  final Stream<List<int>> data;
}

abstract interface class DeviceVerification {
  Future<bool> verifyDevice();
}

abstract interface class ArchivePort {
  Future<Object?> archiveRequest(Json request);
}

Json _decodeJson(Uint8List bytes) => jsonDecode(utf8.decode(bytes)) as Json;

Future<Json> decodeResponse(Uint8List bytes) async => bytes.length < 128 * 1024
    ? _decodeJson(bytes)
    : compute(_decodeJson, bytes, debugLabel: 'gateway JSON');

/// Cancel just this read, never the client's other sockets or chat streams.
class NetworkProbeAttempt {
  static const path = '/api/network/probe';
  bool _closed = false;
  HttpClientRequest? _request;
  StreamIterator<List<int>>? _body;

  void cancel() {
    _closed = true;
    _request?.abort();
    _request = null;
    unawaited(_body?.cancel());
    _body = null;
  }

  Future<Json> read(Transport io) async {
    if (io is! PrivateTransport) return io.request(path);
    if (_closed || io._cookie.isEmpty || io._reader != null) {
      throw StateError('连接已变化');
    }
    final epoch = io.authenticationEpoch;
    final reply = await io._open(path, null, seconds: 2, probe: this);
    _request = null;
    if (_closed) {
      await reply.data.listen(null).cancel();
      throw StateError('测试已取消');
    }
    final chunks = _body = StreamIterator(reply.data);
    final bytes = BytesBuilder(copy: false);
    while (await chunks.moveNext()) {
      if (bytes.length + chunks.current.length > 256) {
        throw const FormatException('测试响应过大');
      }
      bytes.add(chunks.current);
    }
    if (_closed ||
        epoch != io.authenticationEpoch ||
        (await io._phase('status')).phase != 'ready:${io._port}' ||
        epoch != io.authenticationEpoch) {
      throw StateError('连接已变化');
    }
    return obj(jsonDecode(utf8.decode(bytes.takeBytes())));
  }
}

class PrivateTransport
    with AndroidReadingPort
    implements
        Transport,
        BinaryTransport,
        PreviewTransport,
        ArchivePort,
        DeviceVerification,
        DraftUsagePort,
        DraftDirectoryPort,
        FrameTransport,
        SuspendableTransport {
  @override
  Future<Object?> archiveRequest(Json request) =>
      channel.invokeMethod<Object>('offline', request);
  @override
  Future<bool> verifyDevice() async =>
      await channel.invokeMethod<bool>('verifyDevice') == true;
  final networkTiming = NetworkTiming();

  // Only transient keystrokes may be combined. Every other operation first
  // submits these writes on the same FIFO channel, including CAS and erasure.
  final _edits = <String, ({String? text, Completer<void> done})>{};
  Timer? _timer;
  Future<void> queueEdit(String name, String? text) {
    assert(name.startsWith('draft:') || name.startsWith('cursor:'));
    final done = _edits[name]?.done ?? Completer<void>();
    _edits[name] = (text: text, done: done);
    _timer ??= Timer(const Duration(milliseconds: 80), flushEdits);
    return done.future;
  }

  void flushEdits() {
    _timer?.cancel();
    _timer = null;
    if (_edits.isEmpty) return;
    final pending = Map.of(_edits);
    _edits.clear();
    for (final e in pending.entries) {
      e.value.done.complete(_save(e.key, e.value.text));
    }
  }

  Future<Map<String, String?>> readEditor(List<String> keys) async {
    flushEdits();
    final data = await channel.invokeMapMethod<String, String?>('readEditor', {
      'keys': keys,
      'fields': {for (final k in keys) k: ?_field(k)},
    });
    if (data == null ||
        data.length != keys.length ||
        !keys.every(data.containsKey)) {
      throw StateError('草稿记录不完整');
    }
    return data;
  }

  static const channel = MethodChannel('code_assistant/private');
  String _host = '', _cookie = '', _csrf = '';
  int _credentialRevision = 0;
  // Scope in-flight reads without exposing either credential to the workbench.
  (int, int) get authenticationEpoch => (_epoch, _credentialRevision);
  HttpClient? _client;
  // Invalidate all foreground requests (including ones awaiting headers) at
  // handoff. Only the new passive reader may use the replacement client.
  static final _readerKey = Object();
  Object? _reader;
  T asBackgroundReader<T>(T Function() operation) {
    if (_client == null || _port <= 0 || _reader != null) {
      throw StateError('连接已变化');
    }
    _epoch++;
    _client!.close(force: true);
    _client = _newClient(_port);
    _reader = Object();
    return runZoned(operation, zoneValues: {_readerKey: _reader});
  }

  static bool passiveRequest(String path, Object? body) {
    if (path == '/api/updates' && body is Json) {
      final specs = rows(body['specs']);
      return body.length == 1 &&
          specs.isNotEmpty &&
          specs.first['kind'] == 'tasks' &&
          specs.where((s) => s['kind'] == 'session').length <= 2 &&
          specs.where((s) => s['kind'] == 'tasks').length == 1 &&
          specs.where((s) => s['kind'] == 'notifications').length <= 1 &&
          specs.length <= 4 &&
          specs.length == (body['specs'] as List).length &&
          specs.every(
            (s) =>
                s.length == 1 &&
                    (s['kind'] == 'tasks' || s['kind'] == 'notifications') ||
                s['kind'] == 'session' && s['background'] == true,
          );
    }
    if (body != null ||
        !path.startsWith('/api/') ||
        path.contains('#') ||
        path.contains('\\')) {
      return false;
    }
    final uri = Uri.tryParse(path);
    if (uri == null) return false;
    if (path == '/api/auth' ||
        path == '/api/mobile/tasks' ||
        RegExp(r'^/api/mobile/events\?after=[0-9]+$').hasMatch(path)) {
      return true;
    }
    return RegExp(
          r'^/api/(sessions/[0-9a-f-]{36}|desktop-sessions/deepseek)/sync$',
        ).hasMatch(uri.path) &&
        uri.queryParameters['background'] == '1' &&
        uri.queryParametersAll.values.every((v) => v.length == 1) &&
        !uri.hasFragment &&
        !uri.hasAuthority &&
        const {'recent', 'watch', 'body'}.contains(uri.queryParameters['mode']);
  }

  int _epoch = 0, _port = 0;
  Future<({String phase, int? revision})> _phase(String method) async {
    final value =
        await channel.invokeMethod<String>(method, {
          'host': _host,
          'observe': true,
        }) ??
        '';
    final cut = value.indexOf('|');
    final revision = cut > 0 ? int.tryParse(value.substring(0, cut)) : null;
    return (
      phase: revision == null ? value : value.substring(cut + 1),
      revision: revision,
    );
  }

  Future<void> _waitNode(
    int? revision,
    int fallback,
    Duration remaining,
  ) async {
    if (remaining.inMilliseconds <= 0) return;
    if (revision != null) {
      final ms = remaining.inMilliseconds.clamp(1, 800);
      try {
        if (await channel
                .invokeMethod<bool>('waitNode', {
                  'revision': revision,
                  'millis': ms,
                })
                .timeout(Duration(milliseconds: ms)) ==
            true) {
          return;
        }
      } on TimeoutException {
        return;
      } on MissingPluginException {
        // Older native components expose only a plain phase.
      } on PlatformException {
        // Re-read authoritative status after a bounded compatibility wait.
      }
    }
    await Future<void>.delayed(
      Duration(milliseconds: remaining.inMilliseconds.clamp(1, fallback)),
    );
  }

  final _descriptions = <String, String>{};

  @override
  void describeDraft(String key, String title, String project, String app) {
    _descriptions.remove(key);
    _descriptions[key] = jsonEncode([key, title, project, app]);
    if (_descriptions.length > 8) {
      _descriptions.remove(_descriptions.keys.first);
    }
  }

  Map<String, Object>? _field(String name) {
    final data = DraftUsage.field(name);
    if (data == null) return null;
    final labels = _descriptions[name.substring(name.indexOf(':') + 1)];
    if (labels != null) data['description'] = labels;
    return data;
  }

  @override
  Future<List<dynamic>> draftDirectory(String owner) async {
    flushEdits();
    return jsonDecode(
          (await channel.invokeMethod<String>('draftDirectory', {
            'owner': owner,
          }))!,
        )
        as List;
  }

  @override
  Future<String?> read(String name) {
    flushEdits();
    return channel.invokeMethod<String>('read', {
      'name': name,
      'field': ?_field(name),
    });
  }

  @override
  Future<DraftUsage> draftUsage(String scope) async {
    flushEdits();
    return DraftUsage.decode(
      await channel.invokeMethod<Object>('draftUsage', {
        'owner': DraftUsage.owner(scope),
      }),
    );
  }

  @override
  Future<void> save(String name, String? value) {
    flushEdits();
    return _save(name, value);
  }

  Future<void> _save(String name, String? value) async {
    await channel.invokeMethod('save', {
      'name': name,
      'value': value,
      'field': ?_field(name),
    });
  }

  @override
  Future<bool> replaceDraft(
    Map<String, String?> expected,
    Map<String, String?> changes,
  ) async {
    flushEdits();
    return await channel.invokeMethod<bool>('replaceDraft', {
          'expected': expected,
          'changes': changes,
          'fields': {for (final k in changes.keys) k: ?_field(k)},
        }) ==
        true;
  }

  String? _parked;
  int? _authorization;
  Completer<void>? _browserReturn;

  // Only the current native login may span an external browser. The Activity
  // parks the node and enforces the original deadline even with no Dart timer.
  bool suspendAuthorization() {
    if (_authorization != _epoch) return false;
    _browserReturn ??= Completer<void>();
    return true;
  }

  void resumeAuthorization() {
    _browserReturn?.complete();
    _browserReturn = null;
  }

  void _withdraw() {
    _reader = null;
    _authorization = null;
    resumeAuthorization();
    flushEdits();
    _epoch++;
    _client?.close(force: true);
    _client = null;
    _port = 0;
    _cookie = _csrf = '';
    _descriptions.clear();
    _parked = null;
  }

  @override
  Future<void> park() async {
    final eligible = _client != null || _parked == _host;
    _withdraw();
    final ticket = _epoch;
    try {
      final kept = await channel.invokeMethod<bool>('park');
      if (ticket != _epoch) return;
      if (eligible && kept == true) {
        _parked = _host;
        return;
      }
    } on MissingPluginException {
      // Android removes this handler and closes its node on engine cleanup.
      if (ticket == _epoch && WidgetsBindingState.foreground) rethrow;
      return;
    } on PlatformException {
      if (ticket != _epoch) return;
    }
    await close();
  }

  @override
  Future<void> close() async {
    _withdraw();
    try {
      await channel.invokeMethod('stop');
    } on MissingPluginException {
      // The host may already have disposed the channel during detach.
      if (WidgetsBindingState.foreground) rethrow;
    }
  }

  @override
  Future<void> forget(String host) async {
    if (serveHost('https://$host') != host || _client != null) {
      throw StateError('请先断开电脑');
    }
    final ticket = _epoch;
    final timer = Stopwatch()..start();
    while (await channel.invokeMethod<String>('load') == 'closing') {
      if (_epoch != ticket || timer.elapsed > const Duration(seconds: 10)) {
        throw StateError('私网仍在关闭，请稍后重试');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (_epoch != ticket || _client != null) throw StateError('连接已变化');
    await save('cookie:$host', null);
    if (_epoch != ticket ||
        await read('cookie:$host') != null ||
        _epoch != ticket ||
        _client != null) {
      throw StateError('无法确认登录信息已清除');
    }
    await channel.invokeMethod('forget', {'host': host});
  }

  @override
  Future<void> connect(
    String host,
    void Function(String) report, {
    bool restoreOnly = false,
    void Function(bool timedOut)? onRebuild,
    void Function()? onProbe,
  }) async {
    _authorization = null;
    resumeAuthorization();
    final ticket = ++_epoch;
    _host = serveHost('https://$host');
    final watch = Stopwatch()..start();
    var started = false;
    final retained = _parked;
    if (retained != null) {
      // This is the only retry boundary. No gateway HTTP has been issued.
      var ready = '';
      if (retained == _host && WidgetsBindingState.foreground) {
        report('正在复核私网节点');
        const limit = Duration(milliseconds: 3500);
        try {
          if (await channel
                  .invokeMethod<bool>('wake', {'host': host})
                  .timeout(limit) ==
              true) {
            if (ticket == _epoch) onProbe?.call();
            while (ticket == _epoch && watch.elapsed < limit) {
              final observed = await _phase(
                'status',
              ).timeout(limit - watch.elapsed);
              final state = observed.phase;
              if (ticket != _epoch || watch.elapsed >= limit) break;
              if (state.startsWith('ready:')) {
                ready = state;
                break;
              }
              if (state != 'resuming' &&
                  state != 'dialing' &&
                  state != 'starting' &&
                  state != 'parked') {
                break;
              }
              await _waitNode(observed.revision, 100, limit - watch.elapsed);
            }
          }
        } on TimeoutException {
          // Only the native probe can time out here, never an HTTP operation.
        } on PlatformException {
          // A disappeared route must be discarded before a fresh start.
        }
      }
      if (ticket != _epoch || !WidgetsBindingState.foreground) {
        throw StateError('连接已取消');
      }
      _parked = null;
      if (ready.isNotEmpty) {
        report('已复用私网节点');
        return _attach(ready, ticket, report);
      }
      onRebuild?.call(watch.elapsed >= const Duration(milliseconds: 3500));
      report('正在重新建立私网');
      await channel.invokeMethod('stop');
      if (ticket != _epoch) throw StateError('连接已取消');
    }
    report('正在启动私网');
    var dialing = false;
    Duration? parkedSince;
    while (ticket == _epoch && watch.elapsed < const Duration(minutes: 5)) {
      final waiting = _browserReturn;
      if (waiting != null) {
        await waiting.future;
        continue;
      }
      final observed = await _phase(started ? 'status' : 'load');
      if (ticket != _epoch) break;
      if (_browserReturn != null) continue;
      if (!started) {
        final phase = observed.phase;
        if (ticket != _epoch) break;
        if (phase != 'closing') {
          final result = await channel.invokeMethod<Object>('start', {
            'host': _host,
            if (restoreOnly) 'restoreOnly': true,
          });
          if (ticket != _epoch) break;
          if (restoreOnly && result != true) {
            throw const PrivateFailure('请点按已保存的电脑重新授权');
          }
          started = true;
          continue;
        }
      } else {
        final state = observed.phase;
        if (ticket != _epoch) break;
        if (state != 'parked') parkedSince = null;
        if (state == 'login' && _authorization != ticket) {
          if (restoreOnly) throw const PrivateFailure('请点按已保存的电脑重新授权');
          _authorization = ticket;
          report('请在浏览器中授权后返回');
          await channel.invokeMethod('login', {'host': host});
        } else if (state.startsWith('ready:') &&
            WidgetsBindingState.foreground) {
          return _attach(state, ticket, report);
        } else if (state == 'parked') {
          // onPause can precede Flutter's hidden event. Allow a brief focus
          // change to settle without attaching a proxy or restarting login.
          // The browser flow has its own longer authorization deadline.
          if (_authorization != ticket) {
            parkedSince ??= watch.elapsed;
            if (watch.elapsed - parkedSince >= const Duration(seconds: 2)) {
              throw PrivateFailure.fromPhase(state);
            }
          }
        } else if (state == 'dialing') {
          if (!dialing) report('正在连接电脑');
        } else if (!['starting', 'login', 'dialing'].contains(state) &&
            !state.startsWith('ready:')) {
          throw PrivateFailure.fromPhase(state);
        }
        dialing = state == 'dialing';
      }
      if (_browserReturn != null) continue;
      final until = parkedSince == null
          ? const Duration(minutes: 5)
          : parkedSince + const Duration(seconds: 2);
      await _waitNode(
        observed.revision,
        dialing ? 100 : 350,
        until - watch.elapsed,
      );
    }
    if (ticket != _epoch) throw StateError('连接已取消');
    throw PrivateFailure.fromPhase('timeout');
  }

  Future<void> _attach(
    String state,
    int ticket,
    void Function(String) report,
  ) async {
    final port = int.tryParse(state.substring(6));
    if (port == null || port < 1024 || port > 65535) throw StateError('私网端口无效');
    final cookie = await read('cookie:$_host');
    if (ticket != _epoch || !WidgetsBindingState.foreground) {
      throw StateError('连接已取消');
    }
    _authorization = null;
    _port = port;
    _cookie = cookie ?? '';
    _client = _newClient(port);
    report('正在核验电脑');
  }

  HttpClient _newClient(int port) => HttpClient()
    ..findProxy = ((_) => 'PROXY 127.0.0.1:$port')
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = 'BridgeMobile/0.1.0-Android CodeAssistant/0.1.0';

  Future<({HttpClientResponse response, Stream<List<int>> data})> _open(
    String path,
    Object? body, {
    required int seconds,
    String? range,
    String? ifRange,
    bool image = false,
    String? validator,
    NetworkProbeAttempt? probe,
  }) async {
    final sample = networkTiming.begin(path, post: body != null);
    try {
      final response = await _requestHeaders(
        path,
        body,
        sample,
        range: range,
        ifRange: ifRange,
        image: image,
        validator: validator,
        probe: probe,
      ).timeout(Duration(seconds: seconds));
      return (response: response, data: sample?.observe(response) ?? response);
    } catch (_) {
      sample?.finish(TransferEnd.failed);
      rethrow;
    }
  }

  Future<HttpClientResponse> _requestHeaders(
    String path,
    Object? body,
    NetworkSample? sample, {
    String? range,
    String? ifRange,
    bool image = false,
    String? validator,
    NetworkProbeAttempt? probe,
  }) async {
    final client = _client;
    if (client == null ||
        !identical(Zone.current[_readerKey], _reader) ||
        _reader != null && !passiveRequest(path, body) ||
        !path.startsWith('/api/') ||
        path.startsWith('/api/v2/') ||
        path.contains('#') ||
        path.contains('\\')) {
      throw StateError('连接无效');
    }
    // Keep local paths stable for scope checks, transfer accounting and saved
    // references. All transports, including streams and binary data, meet here.
    final uri = Uri.parse('https://$_host/api/v2/${path.substring(5)}');
    if (uri.host != _host ||
        uri.port != 443 ||
        !uri.path.startsWith('/api/v2/') ||
        (await _phase('status')).phase != 'ready:$_port' ||
        probe?._closed == true ||
        client != _client) {
      throw StateError('路由已变化');
    }
    final req = await client.openUrl(body == null ? 'GET' : 'POST', uri);
    req.followRedirects = false;
    if (client != _client || probe?._closed == true) {
      req.abort();
      throw StateError('连接已切换');
    }
    probe?._request = req;
    final sentCookie = _cookie.isNotEmpty;
    if (sentCookie) req.headers.set('Cookie', _cookie);
    // Cached history attachments also open through this authenticated route.
    // Without the intent the gateway applies the automatic thumbnail limit.
    if (image) {
      req.headers.set('X-Bridge-Preview', 'revalidate');
    }
    if (validator != null) req.headers.set('If-None-Match', validator);
    if (range != null) req.headers.set('Range', range);
    if (ifRange != null) req.headers.set('If-Range', ifRange);
    if (body != null) {
      if (_csrf.isEmpty || client != _client) {
        req.abort();
        throw StateError('请重新认证');
      }
      final data = body is Uint8List ? body : utf8.encode(jsonEncode(body));
      req.headers
        ..set('Origin', uri.origin)
        ..set('X-CSRF-Token', _csrf)
        ..contentType = body is Uint8List
            ? ContentType.binary
            : ContentType.json;
      req.contentLength = data.length;
      req.add(data);
    }
    final id = sample?.id;
    if (id != null) req.headers.set('X-Bridge-Sample', id);
    final res = await req.close();
    probe?._request = null;
    if (sample != null) {
      sample.headers(
        res.statusCode,
        samples: res.headers['x-bridge-sample'],
        connections: res.headers['x-bridge-connection'],
      );
    }
    // Older gateways check login before recognizing an unknown API path.
    // Only the explicit anonymous reply to a credential-free handshake
    // indicates a version mismatch. Never reinterpret a revoked session.
    if (client == _client &&
        path == '/api/auth' &&
        body == null &&
        !sentCookie &&
        res.statusCode == 401) {
      final bytes = BytesBuilder(copy: false);
      Json wire = const {};
      try {
        await for (final block in res.timeout(const Duration(seconds: 2))) {
          if (bytes.length + block.length > 1024) throw const FormatException();
          sample?.received(block.length);
          bytes.add(block);
        }
        wire = obj(jsonDecode(utf8.decode(bytes.takeBytes())));
      } catch (_) {
        // A missing or malformed error body leaves the 401 in force.
      }
      if (client == _client &&
          wire['code'] == 'unauthenticated' &&
          wire['authStatus'] == 'anonymous') {
        throw GatewayIdentityRejected(AuthFailure.version);
      }
      throw GatewayHttpFailure(401);
    }
    if (client == _client &&
        body is Uint8List &&
        res.statusCode == 400 &&
        uri.path.endsWith('/workspace/upload') &&
        uri.queryParameters['uploadAction'] == 'finish') {
      final rejected = BytesBuilder(copy: false);
      await for (final chunk in res.timeout(const Duration(seconds: 10))) {
        if (client != _client || rejected.length + chunk.length > 4096) {
          throw StateError('上传回执无效');
        }
        sample?.received(chunk.length);
        rejected.add(chunk);
      }
      final failure = obj(jsonDecode(utf8.decode(rejected.takeBytes())));
      if (client == _client && failure['error'] == UploadNameConflict.reason) {
        throw UploadNameConflict();
      }
      throw const HttpException('无法核对上传结果');
    }
    if (client == _client &&
        res.statusCode == 404 &&
        body == null &&
        uri.path.endsWith('/terminal') &&
        uri.queryParameters['mode'] == 'pty' &&
        uri.queryParameters.containsKey('id')) {
      final reply = BytesBuilder(copy: false);
      await for (final chunk in res.timeout(const Duration(seconds: 10))) {
        if (client != _client || reply.length + chunk.length > 4096) {
          throw StateError('无法核对原终端');
        }
        sample?.received(chunk.length);
        reply.add(chunk);
      }
      if (client == _client &&
          obj(jsonDecode(utf8.decode(reply.takeBytes())))['code'] ==
              'terminal_missing') {
        throw TerminalMissing();
      }
      throw const HttpException('会话不可用');
    }
    final manifest = path == '/api/history-transfer/manifest' && body is Json;
    final part =
        body == null &&
        RegExp(
          r'^/api/history-transfer/content[?]id=[a-f0-9]{32}&item=[a-f0-9]{64}&offset=[0-9]{1,15}&length=[0-9]{1,6}$',
        ).hasMatch(path);
    final accepted = manifest
        ? res.statusCode == 202
        : part
        ? res.statusCode == 206
        : res.statusCode == 200 ||
              range != null && res.statusCode == 206 ||
              image && validator != null && res.statusCode == 304;
    if (!accepted || client != _client) {
      unawaited(res.listen(null).cancel());
      throw GatewayHttpFailure(res.statusCode);
    }
    return res;
  }

  @override
  Future<Json> upload(String path, Uint8List data) async {
    final epoch = _epoch;
    final reply = await _open(path, data, seconds: 120);
    final bytes = BytesBuilder(copy: false);
    await for (final block in reply.data.timeout(const Duration(seconds: 25))) {
      if (epoch != _epoch || bytes.length + block.length > 32768) {
        throw StateError('上传回执无效');
      }
      bytes.add(block);
    }
    if (epoch != _epoch) throw StateError('已切换电脑');
    return jsonDecode(utf8.decode(bytes.takeBytes())) as Json;
  }

  @override
  Future<BinaryResponse> download(
    String path, {
    String? range,
    String? ifRange,
  }) async {
    return _binary(path, range: range, ifRange: ifRange);
  }

  @override
  Future<BinaryResponse> previewImage(String path, String? validator) {
    final uri = Uri.parse(path);
    final file = uri.path.contains('/files/');
    if (!RegExp(
          r'^/api/sessions/[0-9a-f-]{36}/(?:(?:desktop-images|files)/[a-f0-9]{64}|uploads/[0-9a-f-]{36}/preview)$',
        ).hasMatch(uri.path) ||
        uri.hasFragment ||
        uri.hasAuthority ||
        uri.hasScheme ||
        uri.queryParametersAll['host']?.singleOrNull == null ||
        (uri.path.endsWith('/preview')
            ? uri.queryParametersAll.length != 2 ||
                  uri.queryParametersAll['variant']?.singleOrNull != 'original'
            : uri.queryParametersAll.length != 1) ||
        validator != null &&
            !(file
                    ? RegExp(r'^"sha256-[a-f0-9]{64}"$')
                    : RegExp(r'^"[a-f0-9]{64}"$'))
                .hasMatch(validator)) {
      throw StateError('图片预览参数无效');
    }
    return _binary(path, image: true, validator: validator);
  }

  Future<BinaryResponse> _binary(
    String path, {
    String? range,
    String? ifRange,
    bool image = false,
    String? validator,
  }) async {
    final epoch = _epoch;
    final reply = await _open(
      path,
      null,
      seconds: 120,
      image: image,
      validator: validator,
      range: range,
      ifRange: ifRange,
    );
    final res = reply.response;
    final data = reply.data.timeout(const Duration(seconds: 45)).map((block) {
      if (epoch != _epoch) throw StateError('已切换电脑');
      return block;
    });
    return BinaryResponse(
      res.statusCode,
      res.contentLength,
      res.headers.value('etag') ?? '',
      res.headers.value('content-range') ?? '',
      data,
      chunkHash: res.headers.value('x-chunk-sha256') ?? '',
      cacheControl: image ? res.headers['cache-control']?.join(',') ?? '' : '',
      mime: image ? res.headers.contentType?.mimeType ?? '' : '',
    );
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final epoch = _epoch;
    final limit = path.startsWith('/api/releases/')
        ? 512 * 1024
        : Uri.parse(path).path.endsWith("/terminal")
        ? 2097152
        : 16777216;
    final reply = await _open(path, body, seconds: 35);
    final res = reply.response;
    final bytes = BytesBuilder(copy: false);
    await for (final block in reply.data.timeout(const Duration(seconds: 25))) {
      if (bytes.length + block.length > limit) {
        throw const FormatException('响应过大');
      }
      bytes.add(block);
    }
    if (epoch != _epoch) throw StateError('会话已切换');
    final data = await decodeResponse(bytes.takeBytes());
    if (epoch != _epoch) throw StateError('会话已切换');
    if (path == '/api/auth') {
      final csrf = str(data['csrf']);
      if (csrf != _csrf) _credentialRevision++;
      _csrf = csrf;
      for (final c in res.cookies) {
        if (c.name == data['cookieName'] && c.value.isNotEmpty) {
          final cookie = '${c.name}=${c.value}';
          if (cookie != _cookie) _credentialRevision++;
          _cookie = cookie;
          await save('cookie:$_host', _cookie);
        }
      }
      if (data['authenticated'] != true) {
        throw GatewayIdentityRejected(
          data['authenticated'] == false
              ? AuthFailure.expired
              : AuthFailure.protocol,
        );
      }
      if (_cookie.isEmpty || _csrf.isEmpty) {
        throw GatewayIdentityRejected(AuthFailure.incomplete);
      }
    }
    return data;
  }

  @override
  Stream<void> updates(List<Json> specs) => observedUpdates(specs, () {});

  @override
  Stream<Set<int>> observedUpdates(List<Json> specs, void Function() observed) {
    final epoch = _epoch;
    final parser = UpdateFrames(specs.length);
    return watchUpdates(
      parser,
      () async {
        final reply = await _open('/api/updates', {
          'specs': specs,
        }, seconds: 25);
        final res = reply.response;
        if (epoch != _epoch ||
            res.headers.contentType?.mimeType != 'text/event-stream') {
          await reply.data.listen(null).cancel();
          throw const FormatException('更新订阅不可用');
        }
        return reply.data;
      },
      () => epoch == _epoch,
      includeUnavailable: specs.any((s) => s['kind'] == 'tasks'),
      observed: observed,
    );
  }
}

class WidgetsBindingState {
  static bool foreground = true;
}
