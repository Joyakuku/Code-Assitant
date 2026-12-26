import 'dart:async';
import 'dart:io';

import 'package:code_assistant/settings_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

class _Probes extends Fixture {
  final responses = <Object>[];
  int count = 0;

  @override
  Future<Json> request(String path, [Json? body]) async {
    if (path != '/api/network/probe') return super.request(path, body);
    if (body != null) throw StateError('探测不允许写入');
    count++;
    if (responses.isEmpty) return {'ok': true};
    final value = responses.removeAt(0);
    if (value is Json) return value;
    if (value is Completer<Json>) return value.future;
    throw value;
  }
}

void main() {
  test(
    'quality uses successful RTTs and their adjacent absolute differences',
    () {
      final good = NetworkProbeResult([125, 175, 125, 175, 150]);
      expect(good.average, 150);
      expect(good.variation, 43.75);
      expect(good.quality, '流畅');
      expect(NetworkProbeResult([125, 175, 125, 175, 125]).quality, '流畅');
      expect(NetworkProbeResult([125, 176, 125, 176, 125]).quality, '一般');
      expect(NetworkProbeResult([400, 400, 400, 400, 400]).quality, '一般');
      expect(NetworkProbeResult([300, 420, 300, 420, 300]).quality, '一般');
      for (final times in <List<double>>[
        [300, 421, 300, 421, 300],
        [401, 401, 401, 401, 401],
        [1, 2, 3, 4],
        [1],
      ]) {
        expect(NetworkProbeResult(times).quality, '不稳定或较慢');
      }
      expect(NetworkProbeResult([1]).variation, isNull);
      expect(NetworkProbeResult([]).average, isNull);
      expect(NetworkProbeResult([]).quality, '无法连通');
    },
  );

  late _Probes io;
  late Workbench work;
  Future<void> connect() async {
    WidgetsBindingState.foreground = true;
    io = _Probes();
    work = Workbench(io);
    await work.connect(machine);
    io.calls.clear();
    addTearDown(() async {
      work.dispose();
      await io.events.close();
    });
  }

  const interval = Duration(milliseconds: 150);
  testWidgets(
    'settings only samples on tap and never sends or reauthenticates',
    (t) async {
      await connect();
      await t.pumpWidget(
        MaterialApp(home: SettingsPage(work, work.connection)),
      );
      await t.tap(find.text('电脑与连接'));
      await t.pumpAndSettle();
      expect(io.count, 0);
      await t.tap(find.text('测试当前网络'));
      await t.pump();
      await t.pump();
      expect(io.count, 1);
      expect(find.textContaining('测试中'), findsOneWidget);
      for (var i = 1; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 149));
        expect(io.count, i);
        await t.pump(const Duration(milliseconds: 1));
      }
      await t.pump();
      expect(io.count, 5);
      expect(find.text('成功 5/5'), findsOneWidget);
      expect(find.textContaining('平均延迟'), findsOneWidget);
      expect(find.textContaining('波动'), findsOneWidget);
      expect(io.calls, isEmpty);
      expect(io.writes, isEmpty);
      await t.pump(const Duration(seconds: 3));
      expect(io.count, 5);
      await t.pumpWidget(const SizedBox());
      await work.disconnect();
    },
  );
  testWidgets('degraded route retests explicitly and stops on back', (t) async {
    await connect();
    io.responses.add(const SocketException('secret'));
    await t.pumpWidget(MaterialApp(home: SettingsPage(work, work.connection)));
    await t.tap(find.text('电脑与连接'));
    await t.pumpAndSettle();
    await t.tap(find.text('私网连接'));
    await t.pumpAndSettle();
    expect(find.textContaining('系统 Serve'), findsOneWidget);
    expect(io.count, 0);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.tap(find.text('测试当前网络'));
    await t.pump();
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 150));
    }
    await t.pumpAndSettle();
    expect(find.text('网络测试异常'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    expect(io.count, 5);
    await t.tap(find.text('重新测试'));
    await t.pump();
    expect(io.count, 6);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
    expect(io.count, 6);
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
    await work.disconnect();
  });

  testWidgets('timeouts and packet loss are bounded and distinguishable', (
    t,
  ) async {
    await connect();
    final gate = Completer<Json>();
    io.responses.addAll([
      gate,
      const SocketException('offline'),
      GatewayHttpFailure(503),
      TimeoutException('offline'),
    ]);
    final probe = NetworkProbeController(work);
    probe.start();
    probe.start();
    await t.pump(const Duration(milliseconds: 1999));
    expect(io.count, 1);
    await t.pump(const Duration(milliseconds: 1));
    expect(probe.completed, 1);
    for (int i = 0; i < 4; i++) {
      await t.pump(interval);
      expect(
        probe.completed,
        i + 2,
        reason: 'requests=${io.count} ${probe.issue}',
      );
    }
    expect(probe.result?.successes, 1);
    expect(probe.result?.variation, isNull);
    expect(probe.result?.quality, '不稳定或较慢');
    gate.complete({'ok': true});
    await t.pump();
    expect(probe.result?.successes, 1);
    io.responses.addAll(List.filled(5, const SocketException('offline')));
    probe.start();
    await t.pump();
    for (int i = 0; i < 4; i++) {
      await t.pump(interval);
    }
    expect(probe.result?.quality, '无法连通');
    probe.dispose();
    await work.disconnect();
  });
  for (final code in [401, 403, 404, 426, 302]) {
    testWidgets('$code ends the series without a misleading network grade', (
      t,
    ) async {
      await connect();
      io.responses.add(GatewayHttpFailure(code));
      final probe = NetworkProbeController(work)..start();
      await t.pump();
      await t.pump(const Duration(seconds: 2));
      expect(io.count, 1);
      expect(probe.result, isNull);
      expect(probe.busy, isFalse);
      if ([401, 403].contains(code)) {
        expect(work.connected, isFalse);
        expect(work.error, contains('访问已失效'));
      } else {
        expect(work.connected, isTrue);
        expect(probe.issue, contains('核对手机和电脑版本'));
      }
      probe.dispose();
      await work.disconnect();
    });
  }
  testWidgets(
    'unexpected response is rejected without displaying its contents',
    (t) async {
      await connect();
      io.responses.add(<String, dynamic>{'ok': true, 'extra': 'private'});
      final probe = NetworkProbeController(work)..start();
      await t.pump();
      expect(probe.issue, contains('响应不匹配'));
      expect(probe.issue, isNot(contains('private')));
      expect(probe.result, isNull);
      probe.dispose();
      await work.disconnect();
    },
  );
  for (final action in ['pause', 'account', 'dispose']) {
    testWidgets('$action cancels remaining probes and ignores a late denial', (
      t,
    ) async {
      await connect();
      final gate = Completer<Json>();
      io.responses.add(gate);
      final probe = NetworkProbeController(work)..start();
      await t.pump();
      switch (action) {
        case 'pause':
          await work.disconnect(pause: true);
        case 'account':
          work.api.identity = 'replacement';
        case 'dispose':
          probe.dispose();
      }
      gate.completeError(GatewayHttpFailure(403));
      await t.pump();
      await t.pump(const Duration(seconds: 3));
      expect(work.accessRevision, 0);
      expect(io.count, 1);
      expect(probe.result, isNull);
      if (action != 'dispose') probe.dispose();
      await work.disconnect();
    });
  }
}
