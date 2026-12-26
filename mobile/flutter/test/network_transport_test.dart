import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:code_assistant/network_timing.dart';
import 'package:code_assistant/transport.dart';
import 'package:flutter_test/flutter_test.dart';

// Substitute the Dart HTTP client and Android channel at their boundaries.
// No socket, device credentials or native node are involved.
class _Headers implements HttpHeaders {
  final data = <String, List<String>>{};
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    data[name.toLowerCase()] = [value.toString()];
  }

  @override
  List<String>? operator [](String name) => data[name.toLowerCase()];
  @override
  String? value(String name) => this[name]?.singleOrNull;
  @override
  ContentType? contentType;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Reply extends Stream<List<int>> implements HttpClientResponse {
  _Reply(this.statusCode, this.body);
  final Stream<List<int>> body;
  @override
  final int statusCode;
  @override
  final headers = _Headers();
  @override
  final cookies = <Cookie>[];
  @override
  int get contentLength => -1;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => body.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Call implements HttpClientRequest {
  _Call(this.reply, this.method, this.uri);
  final Future<HttpClientResponse> Function(_Call) reply;
  @override
  final Uri uri;
  @override
  final String method;
  @override
  final headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  int contentLength = -1;
  bool aborted = false;
  @override
  void abort([Object? exception, StackTrace? stackTrace]) => aborted = true;
  final buffer = <int>[];
  @override
  void add(List<int> bytes) => buffer.addAll(bytes);
  @override
  Future<HttpClientResponse> close() => reply(this);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Http implements HttpClient {
  final calls = <_Call>[];
  late Future<HttpClientResponse> Function(_Call) respond;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final req = _Call(respond, method, url);
    calls.add(req);
    return req;
  }

  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.isSetter) return null;
    return super.noSuchMethod(invocation);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const host = 'synth.demo.ts.net';
  late _Http client;
  late PrivateTransport io;
  late NetworkTiming log;
  late List<String> commands;
  Future<void> auth() async {
    client.respond = (req) async {
      final reply = _Reply(
        200,
        Stream.value(
          utf8.encode(
            '{"authenticated":true,"cookieName":"sid","csrf":"test-value"}',
          ),
        ),
      );
      reply.cookies.add(Cookie('sid', 'test-cookie'));
      final id = req.headers.value('X-Bridge-Sample');
      if (id != null) reply.headers.set('X-Bridge-Sample', '$id,1,2,3,120,61');
      return reply;
    };
    await io.request('/api/auth');
  }

  setUp(() async {
    commands = [];
    client = _Http();
    io = PrivateTransport();
    log = io.networkTiming;
    messenger.setMockMethodCallHandler(PrivateTransport.channel, (call) async {
      commands.add(call.method);
      return switch (call.method) {
        'load' => 'closed',
        'start' || 'stop' || 'save' => true,
        'status' => 'ready:12345',
        'read' => null,
        _ => throw StateError(call.method),
      };
    });
    await HttpOverrides.runZoned(
      () => io.connect(host, (_) {}),
      createHttpClient: (_) => client,
    );
  });
  tearDown(() async {
    await io.close();
    messenger.setMockMethodCallHandler(PrivateTransport.channel, null);
  });
  test(
    'interrupted feed blocks mutations but not auth or receipt reads',
    () async {
      io.pauseWrites(true);
      await auth();
      client.respond = (req) async =>
          _Reply(200, Stream.value(utf8.encode('{"ok":true}')));
      for (final action in ['send', 'reply-request', 'interrupt-turn']) {
        await expectLater(
          io.request('/api/sessions/private/$action', {'id': 'held'}),
          throwsStateError,
        );
      }
      await io.request('/api/sessions/private/delivery?id=held');
      expect(client.calls.map((call) => call.method), ['GET', 'GET']);
      io.pauseWrites(false);
      await io.request('/api/sessions/private/send', {'id': 'new'});
      expect(client.calls.where((call) => call.method == 'POST'), hasLength(1));
    },
  );
  for (final level in NetworkLevel.values) {
    test(
      'auth and write preserve private routing, credentials and sample opt-in ${level.name}',
      () async {
        log.select(level);
        await auth();
        final authReq = client.calls.single;
        expect(authReq.followRedirects, isFalse);
        expect(authReq.uri.origin, 'https://$host');
        expect(authReq.uri.path, '/api/v2/auth');
        expect(
          authReq.headers.value('X-Bridge-Sample') != null,
          level == NetworkLevel.detailed,
        );
        client.respond = (req) async =>
            _Reply(200, Stream.value(utf8.encode('{"ok":true}')));
        expect(
          await io.request('/api/sessions/private/send', {
            'text': 'do not log',
          }),
          {'ok': true},
        );
        final write = client.calls.last;
        expect(write.uri.path, '/api/v2/sessions/private/send');
        expect(write.method, 'POST');
        expect(write.headers.value('Origin'), 'https://$host');
        expect(write.headers.value('Cookie'), 'sid=test-cookie');
        expect(write.headers.value('X-CSRF-Token'), 'test-value');
        expect(write.followRedirects, isFalse);
        expect(jsonDecode(utf8.decode(write.buffer)), {'text': 'do not log'});
        expect(commands.where((c) => c == 'status'), hasLength(3));
        expect(client.calls, hasLength(2));
        if (level == NetworkLevel.off) {
          expect(log.hasData, isFalse);
        } else {
          expect(log.requests.map((r) => r.kind), [
            RequestKind.auth,
            RequestKind.send,
          ]);
          expect(log.requests.last.bytes, 11);
          expect(
            log.requests.first.gateway != null,
            level == NetworkLevel.detailed,
          );
          for (final secret in [
            host,
            'do not log',
            'test-value',
            'test-cookie',
            'private',
          ]) {
            expect(log.requests.toString(), isNot(contains(secret)));
          }
        }
      },
    );
  }
  test(
    'explicit image reads share revalidation intent on all history routes',
    () async {
      await auth();
      client.respond = (_) async => _Reply(200, const Stream.empty());
      final id = 'a' * 36, digest = 'b' * 64;
      final base = '/api/sessions/$id';
      for (final path in [
        '$base/files/$digest?host=local',
        '$base/desktop-images/$digest?host=local',
        '$base/uploads/$id/preview?host=local&variant=original',
      ]) {
        final response = await io.previewImage(path, null);
        await response.data.drain<void>();
        final call = client.calls.last;
        expect(
          call.uri.toString(),
          'https://$host/api/v2/${path.substring(5)}',
        );
        expect(call.method, 'GET');
        expect(call.headers.value('X-Bridge-Preview'), 'revalidate');
        expect(call.headers.value('Cookie'), 'sid=test-cookie');
        expect(call.followRedirects, isFalse);
      }
      final thumb = await io.download('$base/uploads/$id/preview?host=local');
      await thumb.data.drain<void>();
      expect(client.calls.last.headers.value('X-Bridge-Preview'), isNull);
    },
  );
  test(
    'streamed download preserves Range, If-Range and chunk boundaries',
    () async {
      log.select(NetworkLevel.detailed);
      client.respond = (_) async => _Reply(
        206,
        Stream.fromIterable([
          [1, 2],
          [3],
        ]),
      );
      final reply = await io.download(
        '/api/workspace/download',
        range: 'bytes=12-14',
        ifRange: '"etag"',
      );
      expect(client.calls.single.headers.value('Range'), 'bytes=12-14');
      expect(client.calls.single.uri.path, '/api/v2/workspace/download');
      expect(client.calls.single.headers.value('If-Range'), '"etag"');
      expect(log.requests, isEmpty);
      expect(await reply.data.toList(), [
        [1, 2],
        [3],
      ]);
      expect(log.requests.single.bytes, 3);
      expect(log.requests.single.status, 206);
    },
  );
  test(
    'lost write is never retried and error text stays out of report',
    () async {
      await auth();
      log.select(NetworkLevel.detailed);
      client.respond = (_) async => throw const SocketException('hidden error');
      await expectLater(
        io.request('/api/send', {'text': 'sample'}),
        throwsA(isA<SocketException>()),
      );
      expect(client.calls, hasLength(2));
      expect(log.requests.single.end, TransferEnd.failed);
      expect(log.requests.toString(), isNot(contains('hidden error')));
    },
  );
  test('refused redirect stays an error with no second request', () async {
    log.select(NetworkLevel.detailed);
    client.respond = (_) async => _Reply(302, const Stream.empty());
    await expectLater(
      io.request('/api/auth'),
      throwsA(isA<GatewayHttpFailure>()),
    );
    expect(client.calls.single.followRedirects, isFalse);
    expect(log.requests.single.status, 302);
    expect(log.requests.single.bytes, 0);
  });
  for (final (status, cookie, reason) in [
    (401, false, 'anonymous'),
    (401, true, 'anonymous'),
    (401, false, 'revoked'),
    (401, false, 'unknownRejected'),
    (403, false, 'anonymous'),
  ]) {
    test(
      'authentication $status $reason with cookie=$cookie does not retry',
      () async {
        if (cookie) await auth();
        client.respond = (_) async => _Reply(
          status,
          Stream.value(
            utf8.encode(
              '{"error":"请登录","code":"unauthenticated","authStatus":"$reason"}',
            ),
          ),
        );
        final legacy = !cookie && status == 401 && reason == 'anonymous';
        await expectLater(
          io.request('/api/auth'),
          throwsA(
            legacy
                ? isA<GatewayIdentityRejected>().having(
                    (e) => e.reason,
                    'reason',
                    AuthFailure.version,
                  )
                : isA<GatewayHttpFailure>().having(
                    (e) => e.denied,
                    'denied',
                    true,
                  ),
          ),
        );
        expect(client.calls, hasLength(cookie ? 2 : 1));
        expect(client.calls.last.uri.path, '/api/v2/auth');
        expect(
          commands.where((name) => name == 'save'),
          hasLength(cookie ? 1 : 0),
        );
      },
    );
  }
  test(
    'clearing after dispatch preserves returned content but drops late sample',
    () async {
      log.select(NetworkLevel.detailed);
      final gate = Completer<_Reply>();
      final started = Completer<void>();
      client.respond = (_) {
        started.complete();
        return gate.future;
      };
      final pending = io.request('/api/list');
      await started.future;
      log.clear();
      gate.complete(_Reply(200, Stream.value(utf8.encode('{"items":[]}'))));
      expect(await pending, {'items': []});
      expect(log.hasData, isFalse);
    },
  );
  test(
    'upload counts only the response and keeps binary body intact',
    () async {
      await auth();
      log.select(NetworkLevel.detailed);
      client.respond = (_) async =>
          _Reply(200, Stream.value(utf8.encode('{}')));
      final data = Uint8List.fromList([1, 2, 3, 4, 5]);
      await io.upload('/api/draft-upload', data);
      expect(client.calls.last.uri.path, '/api/v2/draft-upload');
      expect(client.calls.last.buffer, data);
      expect(log.requests.single.bytes, 2);
    },
  );
  for (final (path, code, raw, local, transient, reset) in [
    ('/api/auth', 403, '{"code":"session_denied"}', false, false, false),
    (
      '/api/sessions/x/sync',
      403,
      '{"code":"session_denied"}',
      true,
      false,
      false,
    ),
    (
      '/api/sessions/x/sync',
      403,
      '{"code":"session_denied","authStatus":"revoked"}',
      false,
      false,
      false,
    ),
    (
      '/api/sessions/x/sync',
      403,
      '{"code":"session_denied"',
      false,
      false,
      false,
    ),
    (
      '/api/sessions/x/sync',
      403,
      ' ' * 4097 + '{"code":"session_denied"}',
      false,
      false,
      false,
    ),
    (
      '/api/sessions/x/sync',
      409,
      '{"code":"desktop_unavailable"}',
      false,
      true,
      false,
    ),
    (
      '/api/sessions/x/sync',
      409,
      '{"code":"background_unavailable"}',
      false,
      true,
      false,
    ),
    (
      '/api/sessions/x/sync',
      409,
      '{"code":"sync_cursor_changed"}',
      false,
      false,
      true,
    ),
    (
      '/api/sessions/x/sync',
      409,
      '{"error":"desktop_unavailable"}',
      false,
      false,
      false,
    ),
    (
      '/api/sessions/x/sync',
      409,
      '{"code":"desktop_unavailable","authStatus":"revoked"}',
      false,
      false,
      false,
    ),
  ]) {
    test(
      'scoped rejection $path $code bytes=${raw.length} $local $transient $reset',
      () async {
        client.respond = (_) async =>
            _Reply(code, Stream.value(utf8.encode(raw)));
        await expectLater(
          io.request(path),
          throwsA(
            isA<GatewayHttpFailure>()
                .having((e) => e.sessionDenied, 'scoped denial', local)
                .having(transientReadFailure, 'read retry', transient)
                .having((e) => e.cursorChanged, 'window moved', reset),
          ),
        );
        expect(client.calls, hasLength(1));
      },
    );
  }

  for (final status in [200, 408, 429, 500, 503]) {
    test(
      'revoked overrides a successful or retryable response $status',
      () async {
        await auth();
        final epoch = io.authenticationEpoch;
        client.respond = (_) async => _Reply(
          status,
          Stream.value(
            utf8.encode(
              '{"authStatus":"revoked","authenticated":true,"cookieName":"sid","csrf":"bad"}',
            ),
          ),
        )..cookies.add(Cookie('sid', 'changed'));
        await expectLater(
          io.request('/api/auth'),
          throwsA(
            status == 200
                ? isA<GatewayIdentityRejected>().having(
                    (e) => e.reason,
                    'reason',
                    AuthFailure.expired,
                  )
                : isA<GatewayHttpFailure>()
                      .having((e) => e.denied, 'denied', isTrue)
                      .having(transientReadFailure, 'retry', isFalse),
          ),
        );
        expect(io.authenticationEpoch, epoch);
        expect(commands.where((name) => name == 'save'), hasLength(1));
      },
    );
  }

  test('late credentials and denials cannot replace newer proof', () async {
    for (final status in [200, 403]) {
      final gate = Completer<_Reply>();
      final ready = Completer<void>();
      client.respond = (_) {
        ready.complete();
        return gate.future;
      };
      final late = expectLater(io.request('/api/auth'), throwsStateError);
      await ready.future;
      await auth();
      final epoch = io.authenticationEpoch;
      gate.complete(
        _Reply(
          status,
          Stream.value(
            utf8.encode(
              '{"authenticated":true,"csrf":"old","cookieName":"sid"}',
            ),
          ),
        )..cookies.add(Cookie('sid', 'old')),
      );
      await late;
      expect(io.authenticationEpoch, epoch);
      client.respond = (_) async =>
          _Reply(200, Stream.value(utf8.encode('{}')));
      await io.request('/api/test', {});
      expect(client.calls.last.headers.value('Cookie'), 'sid=test-cookie');
      expect(client.calls.last.headers.value('X-CSRF-Token'), 'test-value');
    }
    expect(commands.where((c) => c == 'save'), hasLength(1));
  });

  test('a header timeout releases only the stalled request', () async {
    await auth();
    final gate = Completer<_Reply>();
    final started = Completer<void>();
    client.respond = (_) {
      started.complete();
      return gate.future;
    };
    late void Function() expire;
    final request = runZoned(
      () => io.request('/api/sessions'),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          final timer = parent.createTimer(zone, duration, callback);
          if (duration == const Duration(seconds: 35)) {
            expire = () {
              timer.cancel();
              zone.runGuarded(callback);
            };
          }
          return timer;
        },
      ),
    );
    final waiting = expectLater(request, throwsA(isA<TimeoutException>()));
    await started.future;
    final stalled = client.calls.last;
    expire();
    await waiting;
    expect(stalled.aborted, isTrue);
    gate.complete(_Reply(200, const Stream.empty()));
    await Future<void>.delayed(Duration.zero);
    await auth();
    expect(client.calls, hasLength(3));
    expect(client.calls.last.aborted, isFalse);
  });

  test('a cancelled subscription aborts only pending headers', () async {
    await auth();
    final started = Completer<void>(), gate = Completer<_Reply>();
    client.respond = (_) {
      started.complete();
      return gate.future;
    };
    final subscription = io
        .updates([
          {'kind': 'list'},
        ])
        .listen((_) => fail('late update'));
    await started.future;
    final request = client.calls.last;
    await subscription.cancel();
    expect(request.aborted, isTrue);
    gate.complete(_Reply(200, const Stream.empty()));
    await Future<void>.delayed(Duration.zero);
    await auth();
    expect(client.calls.last.aborted, isFalse);
    expect(client.calls, hasLength(3));
  });

  test('cancel a live update without waiting for another frame', () async {
    await auth();
    log.select(NetworkLevel.detailed);
    final cancelled = Completer<void>();
    final source = StreamController<List<int>>(
      onCancel: () => cancelled.complete(),
    );
    client.respond = (_) async {
      final r = _Reply(200, source.stream);
      r.headers.contentType = ContentType('text', 'event-stream');
      return r;
    };
    final seen = Completer<void>();
    final sub = io
        .observedUpdates([
          {'kind': 'list'},
        ], () => seen.complete())
        .listen((_) {});
    final heartbeat = utf8.encode(': heartbeat\n\n');
    source.add(heartbeat);
    await seen.future.timeout(const Duration(seconds: 2));
    expect(client.calls.last.uri.path, '/api/v2/updates');
    await sub.cancel().timeout(const Duration(seconds: 2));
    expect(cancelled.isCompleted, isTrue);
    expect(log.requests.single.end, TransferEnd.cancelled);
    expect(log.requests.single.bytes, heartbeat.length);
    await source.close();
  });
  test('background reads use v2 after validating the logical scope', () async {
    await auth();
    client.respond = (_) async => _Reply(200, Stream.value(utf8.encode('{}')));
    await HttpOverrides.runZoned(
      () => io.asBackgroundReader(() async {
        await io.request('/api/mobile/events?after=123');
        await expectLater(io.request('/api/clients'), throwsStateError);
        await expectLater(
          io.request('/api/mobile/tasks', {}),
          throwsStateError,
        );
      }),
      createHttpClient: (_) => client,
    );
    expect(client.calls, hasLength(2));
    expect(
      client.calls.last.uri.toString(),
      'https://$host/api/v2/mobile/events?after=123',
    );
  });
  test('internal paths cannot select another wire prefix', () async {
    for (final path in ['/api/v2/auth', '/api/../auth', '/api/%2e%2e/auth']) {
      await expectLater(io.request(path), throwsStateError);
    }
    expect(client.calls, isEmpty);
  });
  test(
    'a probe uses the selected private session without renewing it',
    () async {
      await auth();
      final credentials = io.authenticationEpoch;
      client.respond = (_) async =>
          _Reply(200, Stream.value(utf8.encode('{"ok":true}')))
            ..cookies.add(Cookie('sid', 'untrusted'));
      final attempt = NetworkProbeAttempt();
      expect(await attempt.read(io), {'ok': true});
      attempt.cancel();
      expect(client.calls, hasLength(2));
      expect(client.calls.last.method, 'GET');
      expect(
        client.calls.last.uri.toString(),
        'https://$host/api/v2/network/probe',
      );
      expect(client.calls.last.headers.value('Cookie'), 'sid=test-cookie');
      expect(client.calls.last.followRedirects, isFalse);
      expect(io.authenticationEpoch, credentials);
      expect(commands.where((name) => name == 'save'), hasLength(1));
    },
  );
  test('cancelling a stalled probe releases only its own response', () async {
    await auth();
    final reading = Completer<void>();
    final source = StreamController<List<int>>(onListen: reading.complete);
    client.respond = (_) async => _Reply(200, source.stream);
    final attempt = NetworkProbeAttempt();
    final stopped = expectLater(attempt.read(io), throwsStateError);
    await reading.future;
    attempt.cancel();
    await stopped;
    expect(source.hasListener, isFalse);
    await source.close();
    client.respond = (_) async => _Reply(200, Stream.value(utf8.encode('{}')));
    expect(await io.request('/api/clients'), isEmpty);
    expect(client.calls.last.headers.value('Cookie'), 'sid=test-cookie');
  });
  for (final body in [false, true]) {
    test(
      'socket interruption is typed at the transport boundary body=$body',
      () async {
        const opaque = HttpException('opaque');
        expect(transientReadFailure(opaque), isFalse);
        client.respond = (_) async {
          if (!body) throw opaque;
          return _Reply(200, Stream.error(opaque));
        };
        await expectLater(
          io.request('/api/sessions'),
          throwsA(predicate<Object>(interruptedNetwork)),
        );
        expect(client.calls, hasLength(1));
      },
    );
  }

  test('oversized or changed-route probes cannot report success', () async {
    int routeLosses = 0;
    io.onRouteChanged = () => routeLosses++;
    await auth();
    client.respond = (_) async =>
        _Reply(200, Stream.value(List.filled(257, 1)));
    final large = NetworkProbeAttempt();
    await expectLater(large.read(io), throwsFormatException);
    large.cancel();
    client.respond = (_) async {
      messenger.setMockMethodCallHandler(
        PrivateTransport.channel,
        (call) async => call.method == 'status' ? 'changed' : true,
      );
      return _Reply(200, Stream.value(utf8.encode('{"ok":true}')));
    };
    await expectLater(NetworkProbeAttempt().read(io), throwsStateError);
    final callsBeforeRetry = client.calls.length;
    await expectLater(
      io.request('/api/auth'),
      throwsA(isA<PrivateRouteChanged>()),
    );
    expect(client.calls, hasLength(callsBeforeRetry));
    expect(routeLosses, 1);
  });
}
