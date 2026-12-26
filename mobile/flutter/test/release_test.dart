import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/release_package.dart';
import 'package:code_assistant/release_controller.dart';
import 'package:code_assistant/release_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/gateway.dart';
import 'package:cryptography/cryptography.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

const public =
    '673fe0b48847a15c9d20fb6d4fd442a9f7f191e09af6decf1f106e5fcab991df';
final bytes = utf8.encode('synthetic package');
final digest = sha256.convert(bytes).toString();
Json asset(String channel) => {
  'version': '0.2.0',
  'build': 4,
  'platform': 'android',
  'channel': channel,
  'package': 'io.github.try2love.code_assistant',
  'targets': ['arm64-v8a', 'x86_64'],
  'minProtocol': 1,
  'maxProtocol': 1,
  'size': bytes.length,
  'sha256': digest,
};
Json manifest(String channel) => {
  'seq': 100,
  'schema': 1,
  'keyId': 'v1',
  'notes': '新增升级',
  'assets': [asset(channel)],
};
Json info(String channel) => {
  ...asset(channel),
  'seq': 100,
  'notes': '新增升级',
  'device': '0' * 16,
  'state': 'idle',
  'authorized': true,
  'compatible': true,
};

class TestVerifier extends ReleaseVerifier {
  @override
  Future<Release> verify(
    Json data,
    String channel, {
    String platform = 'android',
  }) async => Release.checked(
    data,
    {
      ...manifest(channel),
      if (platform == 'gateway')
        'assets': [
          {
            ...asset('public'),
            'platform': 'gateway',
            'package': 'Code-Assitant',
            'targets': ['darwin', 'win32', 'linux'],
          },
        ],
    },
    channel,
    platform: platform,
  );
}

class Releases extends Fixture implements BinaryTransport {
  var canceled = false,
      invalidRange = false,
      changedEtag = false,
      corrupt = false,
      fallBack = false;
  var ready = false, missingResult = false, authorized = true;
  String? attempt;
  bool loseDownload = false, failedDownload = false;
  final requests = <String>[];
  final positions = <String?>[];
  Completer<void>? held;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final action = path.split('/').last;
    requests.add(action);
    await held?.future;
    if (action == 'download') {
      if (loseDownload) throw TimeoutException('download');
      ready = !failedDownload;
    }
    if (action == 'install') {
      attempt = body!['operation'];
      if (missingResult) throw TimeoutException('missing');
    }
    final signed = attempt != null && body?['operation'] == attempt;
    return {
      ...info(body!['channel']),
      'gatewayBuild': 3,
      'gatewayVersion': '0.1.0',
      'authorized': authorized,
      'state': signed
          ? missingResult
                ? 'unknown'
                : 'installed'
          : ready
          ? 'ready'
          : failedDownload
          ? 'failed'
          : 'idle',
      if (signed) ...{'signedSha256': digest, 'signedSize': bytes.length},
    };
  }

  @override
  Future<BinaryResponse> download(
    String path, {
    String? range,
    String? ifRange,
  }) async {
    expect(path, startsWith('/api/releases/file?seq=100&channel='));
    positions.add(range);
    if (range != null) expect(ifRange, '"$digest"');
    final start = range == null || fallBack
        ? 0
        : int.parse(range.replaceAll(RegExp('[^0-9]'), ''));
    final payload = bytes.sublist(start);
    if (corrupt) payload[0] ^= 1;
    return BinaryResponse(
      start == 0 ? 200 : 206,
      payload.length,
      changedEtag ? 'bad' : '"$digest"',
      invalidRange
          ? 'invalid'
          : 'bytes $start-${bytes.length - 1}/${bytes.length}',
      Stream.value(payload),
    );
  }

  @override
  Future<Json> upload(String path, Uint8List data) =>
      throw UnimplementedError();
}

Future<void> settle(ReleaseController c) async {
  if (!c.busy) return;
  final idle = Completer<void>();
  void done() {
    if (!c.busy && !idle.isCompleted) idle.complete();
  }

  c.addListener(done);
  await idle.future.timeout(const Duration(seconds: 5));
  c.removeListener(done);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late Releases io;
  late ReleaseController c;
  String signer = public;
  var package = 'io.github.try2love.code_assistant';
  var launches = 0;
  var handoff = 'installer', installed = false;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('releases');
    io = Releases();
    signer = public;
    package = 'io.github.try2love.code_assistant';
    launches = 0;
    handoff = 'installer';
    installed = false;
    c = ReleaseController(io, verifier: TestVerifier());
    messenger.setMockMethodCallHandler(PrivateTransport.channel, (call) async {
      switch (call.method) {
        case 'releaseInfo':
          return {
            'version': installed ? '0.2.0' : '0.1.0',
            'build': installed ? 4 : 3,
            'signer': signer,
            'package': package,
            'cache': tmp.path,
          };
        case 'verifyRelease':
          expect(call.arguments['sha256'], digest);
          expect(call.arguments['build'], 4);
          return 'once';
        case 'openRelease':
          expect(call.arguments['token'], 'once');
          launches++;
          return handoff;
        default:
          throw MissingPluginException();
      }
    });
  });
  test(
    'official channel binds the local test5 package and its exact signing certificate',
    () async {
      package = 'io.github.try2love.code_assistant.preview';
      expect((await InstalledApp.read()).official, isFalse);
      signer =
          'bfc9633b56bdca566bab462b73e265eabe7fa919195329da0f350c819d8eef44';
      final installed = await InstalledApp.read();
      expect(installed.official, isTrue);
      expect(installed.channel, 'public');
      final updated = manifest('public');
      updated['assets'][0]['package'] = package;
      expect(
        Release.checked(info('public'), updated, 'public').package,
        installed.package,
      );
      expect(
        Release.checked(info('public'), manifest('public'), 'public').package,
        isNot(installed.package),
      );
      package = 'io.github.try2love.code_assistant';
      expect((await InstalledApp.read()).channel, 'local');
    },
  );

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
    messenger.setMockMethodCallHandler(PrivateTransport.channel, null);
  });
  Future<void> connect({bool safe = true}) async {
    c.attach('scope', () => true, () async => safe);
    await settle(c);
  }

  test(
    'old public inventory cannot be offered to the promoted installation',
    () async {
      package = 'io.github.try2love.code_assistant.preview';
      signer =
          'bfc9633b56bdca566bab462b73e265eabe7fa919195329da0f350c819d8eef44';
      await connect();
      await c.check();
      expect(c.latest, isNull);
      expect(c.failure, contains('另一安装包'));
      expect(launches, 0);
    },
  );

  test(
    'signed UTF-8 manifest rejects substitution, duplicate fields and test roots in production',
    () async {
      final alg = Ed25519(), pair = await alg.newKeyPair();
      final key = base64Encode((await pair.extractPublicKey()).bytes);
      final raw = jsonEncode(manifest('local'));
      Future<String> sign(String payload) async => base64Encode(
        (await alg.sign(utf8.encode(payload), keyPair: pair)).bytes,
      );
      final signed = await sign(raw);
      final encoded = base64Encode(utf8.encode(raw));
      expect((await verifyManifest(encoded, signed, key))['seq'], 100);
      await expectLater(
        ReleaseVerifier().verify({
          'manifest': encoded,
          'signature': signed,
        }, 'local'),
        throwsFormatException,
      );
      await expectLater(
        verifyManifest(base64Encode(utf8.encode('$raw ')), signed, key),
        throwsFormatException,
      );
      final dup = raw.replaceFirst('"seq":100', '"seq":99,"seq":100');
      await expectLater(
        verifyManifest(base64Encode(utf8.encode(dup)), await sign(dup), key),
        throwsFormatException,
      );
    },
  );

  test(
    'signed metadata, target, protocol and monotonic version are checked',
    () {
      final wire = info('public');
      for (final mutation in [
        {'version': '1.0.0'},
        {'notes': 'wrong'},
        {'build': 5},
        {'seq': 101},
        {'size': 0},
        {'sha256': '0' * 64},
      ]) {
        expect(
          () => Release.checked(
            {...wire, ...mutation},
            manifest('public'),
            'public',
          ),
          throwsFormatException,
        );
      }
      expect(
        () => Release.checked(wire, manifest('local'), 'public'),
        throwsFormatException,
      );
      final record = manifest('public');
      record['assets'][0]['minProtocol'] = 2;
      final r = Release.checked(wire, record, 'public');
      expect(r.compatible, isFalse);
      for (final seq in [100, 101]) {
        expect(
          () => r.checkWatermark({'seq': seq, 'build': 4, 'id': 'different'}),
          throwsFormatException,
        );
      }
      expect(r.file(tmp.path, 'a').path, isNot(r.file(tmp.path, 'b').path));
    },
  );

  test(
    'resumes exact range, accepts complete replacement, reuses only verified bytes',
    () async {
      final r = Release.checked(info('public'), manifest('public'), 'public');
      final target = r.file(tmp.path, 'x');
      Future<File> receive() => cacheApk(
        io: io,
        release: r,
        file: target,
        operation: null,
        guard: () {},
        progress: (_) {},
      );
      for (final restart in [false, true]) {
        io.fallBack = restart;
        await File('${target.path}.part').writeAsBytes(bytes.take(3).toList());
        expect(await (await receive()).readAsBytes(), bytes);
        await receive();
        await target.delete();
      }
      expect(io.positions, ['bytes=3-', 'bytes=3-']);
    },
  );

  test('bad range, etag and content cannot enter install cache', () async {
    final r = Release.checked(info('public'), manifest('public'), 'public');
    final target = r.file(tmp.path, 'x');
    for (final scenario in ['range', 'etag', 'content']) {
      io.invalidRange = scenario == 'range';
      io.changedEtag = scenario == 'etag';
      io.corrupt = scenario == 'content';
      await File('${target.path}.part').writeAsBytes(bytes.take(3).toList());
      await expectLater(
        cacheApk(
          io: io,
          release: r,
          file: target,
          operation: null,
          guard: () {},
          progress: (_) {},
        ),
        throwsFormatException,
      );
      expect(target.existsSync(), isFalse);
    }
  });

  test(
    'default checks download nothing, skip suppresses auto, install is explicit',
    () async {
      await connect();
      expect(c.notifyUpdate, isTrue);
      expect(io.requests, ['check']);
      await c.preferences(skip: true);
      await c.preferences(download: true);
      expect(io.positions, isEmpty);
      expect(c.notifyUpdate, isFalse);
      await c.preferences(skip: false);
      await c.check();
      expect(c.downloaded, isTrue);
      expect(launches, 0);
      await c.install(c.latest!, () => true);
      expect(launches, 1);
      expect(io.requests, isNot(contains('install')));
      await c.preferences(check: false);
      io.requests.clear();
      await connect();
      expect(io.requests, isEmpty);
    },
  );

  test(
    'local signature needs confirmation, idle app and current authorization',
    () async {
      signer = 'a' * 64;
      await connect(safe: false);
      await c.download();
      expect(io.requests, ['check', 'download']);
      expect(io.positions, isEmpty);
      await c.install(c.latest!, () => true);
      expect(io.attempt, isNull);
      await connect();
      io.authorized = false;
      await c.install(c.latest!, () => true);
      expect(io.attempt, isNull);
      io.authorized = true;
      await c.install(c.latest!, () => true);
      expect(io.attempt, isNotEmpty);
      expect(launches, 1);
      expect(io.positions.length, 1);
    },
  );

  test(
    'unknown signature result is reconciled and never replayed after reconnect',
    () async {
      signer = 'a' * 64;
      io.missingResult = true;
      await connect();
      await c.download();
      await c.install(c.latest!, () => true);
      final op = io.attempt;
      expect(op, isNotNull);
      await connect();
      await c.check();
      expect(io.requests.where((a) => a == 'install'), hasLength(1));
      expect(io.requests.last, 'status');
      expect(launches, 0);
      io.missingResult = false;
      await c.check();
      await c.install(c.latest!, () => true);
      expect(io.attempt, op);
      expect(io.requests.where((a) => a == 'install'), hasLength(1));
      expect(launches, 1);
    },
  );

  test(
    'paused or revoked foreground cannot continue a late download',
    () async {
      await connect();
      io.held = Completer<void>();
      final stale = c.download();
      c.pause();
      io.held!.complete();
      await stale;
      expect(io.positions, isEmpty);
      expect(c.latest, isNull);
      expect(c.notifyUpdate, isFalse);
    },
  );

  test(
    'gateway requests download only and have no phone install route',
    () async {
      await connect();
      await c.checkGateway();
      expect(c.gatewayNewer, isTrue);
      expect(() => c.gateway!.file(tmp.path, 'scope'), throwsFormatException);
      await c.downloadGateway();
      expect(c.gateway!.ready, isTrue);
      expect(io.requests, ['check', 'check', 'download']);
      expect(io.positions, isEmpty);
      expect(launches, 0);
    },
  );

  test(
    'review of missing signature receipt cannot issue another signing or install',
    () async {
      signer = 'a' * 64;
      io.missingResult = true;
      await connect();
      await c.download();
      await c.install(c.latest!, () => true);
      await c.check();
      expect(c.pendingSignature, isTrue);
      await c.retireSignature(c.latest!);
      expect(io.requests.where((a) => a == 'install'), hasLength(1));
      expect(c.pendingSignature, isFalse);
      expect(launches, 0);
    },
  );

  test(
    'signature reconciliation is read-only, preserves receipt and survives denied results',
    () async {
      signer = 'a' * 64;
      io.missingResult = true;
      await connect();
      await c.download();
      await c.install(c.latest!, () => true);
      final attempted = io.attempt;
      final marker = io.vault.entries.singleWhere(
        (e) => e.key.startsWith('release-operation:'),
      );
      expect(c.step(c.latest!), UpdateStep.signature);
      io.requests.clear();
      await c.install(c.latest!, () => true);
      await c.review(c.latest!);
      expect(io.requests, ['status']);
      expect(io.vault[marker.key], marker.value);
      expect(io.attempt, attempted);
      expect(c.pendingSignature, isTrue);
      expect(launches, 0);
      io.missingResult = false;
      await c.review(c.latest!);
      expect(c.step(c.latest!), UpdateStep.downloaded);
      expect(io.requests, ['status', 'status']);
      expect(launches, 0);
    },
  );

  test(
    'status never signs and authorization changes must be explicitly confirmed',
    () async {
      signer = 'a' * 64;
      io.authorized = false;
      await connect();
      await c.download();
      expect(c.step(c.latest!), UpdateStep.authorization);
      io.requests.clear();
      io.authorized = true;
      await c.review(c.latest!);
      expect(c.step(c.latest!), UpdateStep.downloaded);
      expect(io.requests, ['status']);
      expect(io.attempt, isNull);
      expect(launches, 0);
    },
  );

  test(
    'unknown download result is checked before a retry and gateway states are separate',
    () async {
      await connect();
      io.loseDownload = true;
      await c.download();
      expect(c.step(c.latest!), UpdateStep.verifying);
      await c.download();
      expect(io.requests.where((a) => a == 'download'), hasLength(1));
      io.loseDownload = false;
      io.failedDownload = true;
      await c.review(c.latest!);
      expect(c.step(c.latest!), UpdateStep.interrupted);
      await c.checkGateway();
      io.failedDownload = false;
      await c.downloadGateway();
      expect(c.step(c.gateway!), UpdateStep.downloaded);
      expect(c.step(c.latest!), UpdateStep.interrupted);
      expect(launches, 0);
    },
  );

  test(
    'paused download can end locally with no second server cancellation',
    () async {
      await connect();
      io.held = Completer<void>();
      final start = c.download();
      final stop = c.cancel();
      io.held!.complete();
      await Future.wait([start, stop]);
      expect(c.step(c.latest!), UpdateStep.paused);
      expect(io.requests.where((a) => a == 'cancel'), hasLength(1));
      await c.cancelPaused(c.latest!);
      expect(c.step(c.latest!), UpdateStep.available);
      expect(io.requests.where((a) => a == 'cancel'), hasLength(1));
      await connect();
      expect(c.step(c.latest!), UpdateStep.available);
      expect(io.positions, isEmpty);
    },
  );

  test(
    'installation permission and installer return only verify local package',
    () async {
      await connect();
      await c.download();
      handoff = 'permission';
      await c.install(c.latest!, () => true);
      expect(c.permissionPending, isTrue);
      expect(c.step(c.latest!), UpdateStep.permission);
      await connect();
      expect(c.step(c.latest!), UpdateStep.permission);
      io.requests.clear();
      await c.reviewInstallation();
      expect(io.requests, isEmpty);
      expect(launches, 1);
      expect(c.step(c.latest!), UpdateStep.downloaded);
      handoff = 'installer';
      await c.install(c.latest!, () => true);
      expect(c.step(c.latest!), UpdateStep.installation);
      installed = true;
      io.requests.clear();
      await c.reviewInstallation();
      expect(io.requests, isEmpty);
      expect(launches, 2);
      expect(c.step(c.latest!), UpdateStep.current);
      expect(c.installerPending, isFalse);
    },
  );

  testWidgets('version settings work at small widths and large font sizes', (
    tester,
  ) async {
    final w = Workbench(io)
      ..api = (Gateway(io)..supportsReleases = true)
      ..connected = true;
    addTearDown(w.dispose);
    w.releases.app = InstalledApp('0.1.0', 3, public, tmp.path);
    w.releases.latest = Release.checked(
      info('public'),
      manifest('public'),
      'public',
    );
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
          child: ReleasePage(w, w.scope),
        ),
      ),
    );
    expect(find.text('自动检查'), findsOneWidget);
    expect(find.text('自动下载'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('检查网关更新'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'old gateway shows local upgrade guidance without issuing release requests',
    (tester) async {
      final w = Workbench(io)
        ..api = Gateway(io)
        ..connected = true;
      addTearDown(w.dispose);
      await tester.pumpWidget(MaterialApp(home: ReleasePage(w, w.scope)));
      expect(find.textContaining('网关尚不支持'), findsOneWidget);
      expect(io.requests, isEmpty);
    },
  );
}
