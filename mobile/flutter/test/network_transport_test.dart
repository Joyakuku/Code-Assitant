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
  for (final level in NetworkLevel.values) {
    test(
      'auth and write preserve private routing, credentials and sample opt-in ${level.name}',
      () async {
        log.select(level);
        await auth();
        final authReq = client.calls.single;
        expect(authReq.followRedirects, isFalse);
        expect(authReq.uri.origin, 'https://$host');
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
      expect(client.calls.last.buffer, data);
      expect(log.requests.single.bytes, 2);
    },
  );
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
    await sub.cancel().timeout(const Duration(seconds: 2));
    expect(cancelled.isCompleted, isTrue);
    expect(log.requests.single.end, TransferEnd.cancelled);
    expect(log.requests.single.bytes, heartbeat.length);
    await source.close();
  });
}
