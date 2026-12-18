import 'dart:async';
import 'package:code_assistant/network_timing.dart';
import 'package:code_assistant/timing.dart';
import 'package:code_assistant/timing_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const path = '/api/sessions/secret/sync?host=private&mode=body&version=123';
  late NetworkTiming net;
  late int clock;
  NetworkSample begin() => net.begin(path, post: false)!;
  setUp(() {
    clock = 4000;
    net = NetworkTiming(milliseconds: () => clock)
      ..select(NetworkLevel.detailed);
  });

  test(
    'workbench and gateway share one opt-in log with no sampling by default',
    () {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(PrivateTransport.channel, (
        call,
      ) async {
        expect(call.method, 'stop');
        return true;
      });
      addTearDown(
        () =>
            messenger.setMockMethodCallHandler(PrivateTransport.channel, null),
      );
      final io = PrivateTransport();
      final w = Workbench(io);
      expect(w.timing.network, same(io.networkTiming));
      expect(w.timing.network.begin(path, post: false), isNull);
      expect(w.timing.network.hasData, isFalse);
      w.dispose();
    },
  );
  test(
    'light observes status and length without request id, phase times or bins',
    () {
      net.select(NetworkLevel.light);
      final x = begin();
      expect(x.id, isNull);
      x.headers(202);
      x.received(125);
      clock += 1520;
      x.finish(TransferEnd.complete);
      final r = net.requests.single;
      expect(
        (r.kind, r.status, r.bytes, r.elapsed),
        (RequestKind.body, 202, 125, 1520),
      );
      expect([r.id, r.headersMs, r.firstMs, r.gateway], everyElement(isNull));
      expect(net.traffic, isEmpty);
      expect(r.toString(), isNot(contains('secret')));
    },
  );
  test('parallel requests keep separate timings and random ids', () {
    final a = begin();
    clock += 5;
    final b = begin();
    expect(a.id, matches(r'^[0-9a-f]{16}$'));
    expect(a.id, isNot(b.id));
    clock += 5;
    b.headers(
      200,
      samples: ['${b.id},8,1008,2008,800,320'],
      connections: ['0000000000000000,2'],
    );
    clock += 10;
    b.received(800);
    a.headers(206);
    b.finish(TransferEnd.complete);
    clock += 3;
    a.received(100);
    a.finish(TransferEnd.complete);
    final r = net.requests.first;
    expect((r.headersMs, r.firstMs, r.elapsed), (5, 15, 15));
    expect((net.requests.last.headersMs, net.requests.last.firstMs), (20, 23));
    expect(r.gateway, (
      verifyUs: 1000,
      prepareUs: 1000,
      rawBytes: 800,
      sentBytes: 320,
      connection: '0000000000000000,2',
    ));
    expect(net.requests.last.gateway, isNull);
  });
  test(
    'old in-flight events and completions cannot repopulate cleared reports',
    () {
      final x = begin();
      x.received(300);
      net.clear();
      x.headers(200);
      x.received(40);
      x.finish(TransferEnd.complete);
      expect(net.hasData, isFalse);
      expect(x.id, isNull);
      expect(net.level, NetworkLevel.detailed);
    },
  );
  test(
    'switching modes revokes all live counters but leaves operation timings',
    () {
      final log = TimingLog(net);
      log.start(Stage.connect);
      final x = begin();
      x.received(4);
      net.select(NetworkLevel.light);
      net.select(NetworkLevel.detailed);
      x.received(5);
      x.finish(TransferEnd.complete);
      expect(net.hasData, isFalse);
      expect(log.events.single.stage, Stage.connect);
      begin().finish(TransferEnd.failed);
      log.clear();
      expect(net.hasData, isFalse);
      expect(log.events, isEmpty);
    },
  );
  test(
    'requests limited to 96; duplicate callbacks do not change an ended request',
    () {
      for (int i = 0; i < 120; i++) {
        final x = begin();
        x.received(i);
        x.finish(TransferEnd.failed);
        x.received(20);
        x.finish(TransferEnd.complete);
      }
      expect(net.requests, hasLength(96));
      expect(net.requests.first.bytes, 24);
      expect(net.requests.last.bytes, 119);
      expect(net.requests.last.end, TransferEnd.failed);
    },
  );
  test(
    'active event stream reports only full seconds and includes silent seconds',
    () {
      final x = begin();
      x.received(10);
      clock += 999;
      x.received(2);
      expect(net.traffic, isEmpty);
      clock++;
      final snapshot = net.traffic;
      x.received(5);
      expect(snapshot.single.bytes, 12);
      expect(net.traffic.single.groups.values.single, 12);
      clock += 2000;
      expect(net.traffic.map((e) => e.bytes), [12, 5, 0]);
      expect(net.requests, isEmpty);
      clock += 30000;
      expect(net.traffic.length, 30);
      expect(net.traffic.first.second, 4);
      expect(net.traffic.map((e) => e.bytes), everyElement(0));
      x.received(23);
      clock += 1000;
      expect(net.traffic.last.bytes, 23);
    },
  );
  test(
    'ninth and later requests share a bucket without losing original counters',
    () {
      final a = begin();
      a.received(1);
      for (var i = 0; i < 11; i++) {
        begin().received(3);
      }
      a.received(7);
      clock += 1000;
      final second = net.traffic.single;
      expect(second.bytes, 41);
      expect(second.groups, hasLength(9));
      expect(second.groups['其余请求'], 12);
      expect(second.groups.values.first, 8);
      expect(second.groups.toString(), isNot(contains('secret')));
    },
  );
  for (final bad in [
    'other,1,2,3,4,5',
    'id,4,3,5,6,7',
    'id,1,4,3,0,0',
    'id,1,2,9000000,4,5',
    'id,1,2,3,-1,0',
    'id,1,2,3,4,9007199254740992',
    'id,1,2,3,4,5,a',
    'id,1,2,3,4,5\n',
    'id,1,2,3,4,5,',
    'id,1,2,3,4',
    'duplicate',
  ]) {
    test('untrusted server metadata is discarded $bad', () {
      final x = begin();
      x.headers(
        200,
        samples: bad == 'duplicate'
            ? ['${x.id},1,2,3,4,5', '${x.id},1,2,3,4,5']
            : [bad.replaceFirst('id', x.id!)],
      );
      x.finish(TransferEnd.complete);
      expect(net.requests.single.gateway, isNull);
      expect(net.requests.single.status, 200);
    });
  }
  for (final conn in [
    'host-name,1',
    '1234567890abcdef,0',
    '1234567890abcdef,1000000000',
    '1234567890abcdef,2,3',
  ]) {
    test('bad connection ignored independently $conn', () {
      final x = begin();
      x.headers(200, samples: ['${x.id},1,2,3,4,5'], connections: [conn]);
      x.finish(TransferEnd.complete);
      expect(net.requests.single.gateway!.connection, isNull);
    });
  }
  test('route categories never retain caller-controlled text', () {
    for (final entry in {
      '/api/auth': RequestKind.auth,
      '/api/x/sync?mode=recent': RequestKind.recent,
      '/api/y/sync?mode=bodysecret': RequestKind.other,
      '/api/y/sync?mode=watch': RequestKind.watch,
      '/api/z/sync?mode=older': RequestKind.older,
      '/api/list?mode=body': RequestKind.sessions,
      '/api/z/files/send': RequestKind.asset,
      '/api/updates': RequestKind.updates,
      '/api/x/secret': RequestKind.other,
    }.entries) {
      expect(RequestKind.classify(entry.key), entry.value);
    }
  });
  test('preserves binary chunks, counts once and stays lazy', () async {
    final block = [1, 2, 3];
    final x = begin();
    final stream = x.observe(Stream.value(block));
    expect(net.hasData, isFalse);
    expect(await stream.single, same(block));
    expect(net.requests.single.bytes, 3);
    expect(net.requests.single.end, TransferEnd.complete);
  });
  test(
    'cancelling a live stream immediately cancels its paused source',
    () async {
      bool paused = false, cancelled = false;
      final source = StreamController<List<int>>(
        sync: true,
        onPause: () => paused = true,
        onResume: () => paused = false,
        onCancel: () => cancelled = true,
      );
      final subscription = begin().observe(source.stream).listen((_) {});
      source.add([1, 2]);
      subscription.pause();
      expect(paused, isTrue);
      subscription.resume();
      expect(paused, isFalse);
      subscription.pause();
      source.add([3]);
      await subscription.cancel();
      expect(cancelled, isTrue);
      expect(net.requests.single.bytes, 2);
      expect(net.requests.single.end, TransferEnd.cancelled);
      await source.close();
    },
  );
  test(
    'source exception reaches the same consumer, report excludes exception text',
    () async {
      final error = StateError('sensitive text');
      await expectLater(
        begin().observe(Stream.error(error)).drain<void>(),
        throwsA(same(error)),
      );
      expect(net.requests.single.end, TransferEnd.failed);
      expect(net.requests.toString(), isNot(contains('sensitive')));
    },
  );
  test('broken monotonic probe cannot affect body bytes', () async {
    bool fail = false;
    final bad = NetworkTiming(
      milliseconds: () => fail ? throw StateError('probe') : 12,
    )..select(NetworkLevel.detailed);
    final x = bad.begin(path, post: false)!;
    fail = true;
    expect(bad.begin(path, post: false), isNull);
    expect(await x.observe(Stream.value([1, 2])).single, [1, 2]);
    expect(bad.requests, isEmpty);
  });
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'diagnostic levels, details, privacy and reset at scale $scale',
      (t) async {
        t.view.physicalSize = const Size(360, 800);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final log = TimingLog(net);
        net.select(NetworkLevel.off);
        await t.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: TimingPage(log),
            ),
          ),
        );
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap(find.text('详细'));
        final x = begin();
        x.headers(200, samples: ['${x.id},1,2,3,4,5']);
        x.received(54);
        x.finish(TransferEnd.complete);
        clock += 1000;
        await tap(find.byTooltip('刷新耗时'));
        await tap(find.text('GET · 消息正文 · 200'));
        expect(find.textContaining('网关核验', findRichText: true), findsWidgets);
        expect(find.textContaining('secret', findRichText: true), findsNothing);
        await tap(find.text('接收量 · 54 B'));
        await tap(find.text('第 1 秒 · 54 B'));
        expect(find.textContaining('消息正文 · '), findsWidgets);
        await tap(find.text('轻量'));
        expect(net.hasData, isFalse);
        await tap(find.text('关闭并清空'));
        expect(net.level, NetworkLevel.off);
        expect(t.takeException(), isNull);
      },
    );
  }
}
