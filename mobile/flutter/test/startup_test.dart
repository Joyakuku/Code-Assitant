import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/preferences.dart';
import 'package:code_assistant/task_alerts.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'startup_fixture.dart';

class LaunchAlerts implements AlertPort {
  Json? route;
  void Function()? received;
  Completer<void>? gate;
  bool fail = false;
  @override
  Future<bool> available({bool request = false}) async => true;
  @override
  Future<void> clear(String host) async {}
  @override
  void listen(void Function()? callback) => received = callback;
  @override
  Future<bool> post(Json route, String title, String body) async => true;
  @override
  Future<Json?> take() async {
    await gate?.future;
    if (fail) throw StateError('unreadable');
    final target = route;
    route = null;
    return target;
  }
}

void main() {
  late StartupFixture io;
  late Workbench w;
  ProviderContainer? active;
  late String scope, key;
  final host = Uri.parse(machine).host;
  const mode = 'local:connect-on-launch:v1';
  const other = 'https://office.demo.ts.net';
  setUp(() async {
    io = StartupFixture();
    final seed = Workbench(io);
    await seed.connect(other);
    await seed.disconnect();
    await seed.connect(machine);
    await seed.open(seed.chats.firstWhere((e) => e.id == second));
    scope = seed.scope;
    key = seed.draftKey;
    await seed.edit('核对列表');
    seed.dispose();
    io.calls.clear();
    io.attempts.clear();
    w = Workbench(io);
  });
  tearDown(() async {
    if (active == null) {
      w.dispose();
    } else {
      active!.dispose();
      active = null;
    }
    await io.events.close();
    WidgetsBindingState.foreground = true;
  });
  Future<void> launch() => w.startSavedComputer(() => true);
  test(
    'last authenticated computer restores its own chat and draft only once',
    () async {
      await Future.wait([launch(), launch()]);
      expect(io.attempts, [host]);
      expect(w.view!.chat.id, second);
      expect(w.draftKey, key);
      expect(w.draft, '核对列表');
      expect(io.writes, isEmpty);
      await w.disconnect();
      await launch();
      expect(io.attempts, [host]);
    },
  );
  for (final reason in [
    'disabled',
    'broken mode',
    'read error',
    'detached',
    'missing owner',
    'malformed owner',
    'rejected',
    'recovery',
    'empty',
    'new install',
  ]) {
    test('skip startup when $reason', () async {
      switch (reason) {
        case 'disabled':
          io.vault[mode] = 'off';
        case 'broken mode':
          io.vault[mode] = '?';
        case 'read error':
          io.failOwner = true;
        case 'detached':
          io.vault['offline-owner:$host'] = 'detached-v1';
        case 'missing owner':
          io.vault.remove('offline-owner:$host');
        case 'malformed owner':
          io.vault['offline-owner:$host'] = 'x' * 64;
        case 'rejected':
          io.vault['offline-owner:$host'] = 'rejected-v1';
        case 'recovery':
          io.vault[RecoverySettings.key] = '{}';
        case 'empty':
          io.vault['computers'] = '["127.0.0.1","https://invalid"]';
        case 'new install':
          io.vault.clear();
      }
      await launch();
      expect(io.attempts, isEmpty);
      expect(io.calls, isEmpty);
      expect(w.connected, isFalse);
      expect(w.view, isNull);
    });
  }
  for (final reason in [
    'blank',
    'missing chat',
    'absent key',
    'bad key',
    'hidden',
    'bad preferences',
  ]) {
    test('$reason never opens another chat on cold start', () async {
      switch (reason) {
        case 'blank':
          io.vault[preferenceKey(scope)] = const DisplayPreferences(
            startup: 'empty',
          ).encoded;
        case 'missing chat':
          io.vault['last:$scope'] = jsonEncode([
            'codex',
            'local',
            '99999999-9999-4999-8999-999999999999',
          ]);
        case 'absent key':
          io.vault.remove('last:$scope');
        case 'bad key':
          io.vault['last:$scope'] = 'bad';
        case 'hidden':
          io.vault[preferenceKey(scope)] = const DisplayPreferences(
            hidden: {'codex'},
          ).encoded;
        case 'bad preferences':
          io.vault[preferenceKey(scope)] = '{}';
      }
      await launch();
      expect(w.connected, isTrue);
      expect(w.view, isNull);
      expect(w.selected, isNull);
      expect(io.calls.where((p) => p.contains('mode=recent')), isEmpty);
      expect(io.writes, isEmpty);
    });
  }
  test(
    'changed identity never opens a directory or rebinds offline records',
    () async {
      io.nextIdentity = 'different';
      await launch();
      await Future<void>.delayed(Duration.zero);
      expect(w.connected, isFalse);
      expect(w.error, contains('访问已失效'));
      expect(w.view, isNull);
      expect(io.calls.where((p) => p.contains('/api/sessions')), isEmpty);
      expect(io.vault['draft:$key'], '核对列表');
      await expectLater(
        w.library.shelf(host),
        throwsA(isA<OfflineAccessDenied>()),
      );
      expect(io.writes, isEmpty);
    },
  );
  test('reauthorization never tries another saved computer', () async {
    io.needsLogin = true;
    await launch();
    expect(w.error, contains('重新授权'));
    expect(w.connected, isFalse);
    await launch();
    expect(io.attempts, [host]);
    io.needsLogin = false;
    await w.connect(machine);
    expect(w.connected, isTrue);
    expect(w.draft, '核对列表');
  });
  test('user selection wins a delayed local read', () async {
    await w.init();
    io.ownerGate = Completer();
    final pending = launch();
    await Future<void>.delayed(Duration.zero);
    final manual = w.connect(other);
    await Future<void>.delayed(Duration.zero);
    io.ownerGate!.complete();
    await Future.wait([manual, pending]);
    expect(io.attempts, ['office.demo.ts.net']);
    expect(w.host, 'office.demo.ts.net');
    expect(w.draft, isEmpty);
  });
  test('failed settings write is visible and retry persists', () async {
    await w.init();
    io.loseSetting = true;
    await w.setConnectOnLaunch(false);
    expect(w.startupIssue, isNotEmpty);
    expect(w.connectOnLaunch, isTrue);
    io.loseSetting = false;
    await w.setConnectOnLaunch(false);
    expect(w.startupIssue, isEmpty);
    expect(io.vault[mode], 'off');
    await launch();
    expect(io.attempts, isEmpty);
  });
  Future<void> show(WidgetTester t, {LaunchAlerts? alerts}) async {
    w.dispose();
    w = Workbench(io, alertPort: alerts);
    final container = ProviderContainer(
      overrides: [workbenchProvider.overrideWith((_) => w)],
    );
    active = container;

    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const AssistantApp(),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
  }

  testWidgets(
    'resume while checking the grant never drops or duplicates startup',
    (t) async {
      io.ownerGate = Completer();
      await show(t, alerts: LaunchAlerts());
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      io.ownerGate!.complete();
      await t.pumpAndSettle();
      expect(io.attempts, [host]);
      expect(w.draft, '核对列表');
      await w.disconnect();
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final stage in ['read', 'dial']) {
    testWidgets('background during $stage cancels automatic entry', (t) async {
      final gate = Completer<void>();
      if (stage == 'read') {
        io.ownerGate = gate;
      } else {
        io.gate = gate;
      }
      await show(t);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      gate.complete();
      await t.pumpAndSettle();
      expect(io.attempts, stage == 'read' ? [] : [host]);
      expect(w.connected, isFalse);
      expect(io.calls, isEmpty);
      expect(io.writes, isEmpty);
    });
  }

  testWidgets('typing after launch cancels delayed notification navigation', (
    t,
  ) async {
    final port = LaunchAlerts()
      ..gate = Completer()
      ..route = {'host': host, 'scope': scope, 'entry': 'codex', 'id': second};
    await show(t, alerts: port);
    await t.tap(find.byTooltip('返回连接页'));
    await t.pump();
    await t.tap(find.text('添加电脑'));
    await t.pump();
    await t.enterText(find.byType(TextField), other);
    port.gate!.complete();
    await t.pumpAndSettle();
    expect(io.attempts, isEmpty);
    expect(find.text(other), findsOneWidget);
  });

  testWidgets(
    'a narrow keyboard never submits an invalid add address or changes saved computers',
    (t) async {
      io.vault[mode] = 'off';
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 640);
      t.platformDispatcher.textScaleFactorTestValue = 1.55;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await show(t);
      await t.pumpAndSettle();
      final before = List.of(w.computers);
      final button = find.text('添加电脑').first;
      await t.ensureVisible(button);
      await t.tap(button);
      await t.pumpAndSettle();
      t.view.viewInsets = const FakeViewPadding(bottom: 280);
      await t.pumpAndSettle();
      final field = find.byType(TextField);
      const bad = 'http://demo.invalid/path';
      await t.enterText(field, bad);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.text('请填写完整的 Tailscale HTTPS 根地址'), findsOneWidget);
      expect(io.attempts, isEmpty);
      expect(io.calls, isEmpty);
      await t.enterText(field, other);
      await t.pumpAndSettle();
      expect(find.text('请填写完整的 Tailscale HTTPS 根地址'), findsNothing);
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      await t.ensureVisible(find.byTooltip('关闭'));
      await t.tap(find.byTooltip('关闭'));
      await t.pumpAndSettle();
      expect(field, findsNothing);
      expect(w.computers, before);
      expect(io.attempts, isEmpty);
      expect(io.writes, isEmpty);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('confirmed local defaults keep computers, identity and drafts', (
    t,
  ) async {
    io.vault[mode] = 'off';
    const initial = RecoverySettings(
      preview: true,
      delta: false,
      compose: false,
    );
    io.vault[RecoverySettings.key] = initial.encoded;
    await show(t);
    await t.pumpAndSettle();
    final before = Map.of(io.vault)..remove(RecoverySettings.key);
    before['local:launch-reading:v1'] = 'off';
    final saved = List.of(w.computers);
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.byTooltip('故障排查'));
    await tap(find.text('恢复默认设置'));
    expect(find.text('恢复默认设置？'), findsOneWidget);
    await tap(find.text('取消'));
    expect(w.recovery.encoded, initial.encoded);
    await tap(find.text('恢复默认设置'));
    await tap(find.text('恢复默认'));
    expect(w.recovery.encoded, const RecoverySettings().encoded);
    expect(Map.of(io.vault)..remove(RecoverySettings.key), before);
    expect(w.computers, saved);
    expect(io.attempts, isEmpty);
    expect(io.writes, isEmpty);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('manual typing takes precedence over delayed startup', (t) async {
    io.ownerGate = Completer();
    await show(t);
    await t.tap(find.byTooltip('返回连接页'));
    await t.pump();
    await t.tap(find.text('添加电脑'));
    await t.pump();
    await t.enterText(find.byType(TextField), 'https://other.demo.ts.net');
    io.ownerGate!.complete();
    await t.pumpAndSettle();
    expect(io.attempts, isEmpty);
    expect(find.text('https://other.demo.ts.net'), findsOneWidget);
  });
  testWidgets('cancel and ignore late startup until manual retry', (t) async {
    io.gate = Completer();
    await show(t);
    expect(find.text('正在恢复上次连接'), findsNothing);
    await t.pump(const Duration(milliseconds: 800));
    expect(find.text('正在恢复上次连接'), findsOneWidget);
    expect(find.text(host), findsOneWidget);
    await t.tap(find.text('取消连接'));
    io.gate!.complete();
    await t.pumpAndSettle();
    expect(w.connected, isFalse);
    expect(io.calls, isEmpty);
    await t.tap(find.text(host));
    await t.pumpAndSettle();
    expect(find.text('核对列表'), findsOneWidget);
    expect(io.attempts, [host, host]);
    await w.disconnect();
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('cold startup respects app-wide setting from recovery panel', (
    t,
  ) async {
    io.vault[mode] = 'off';
    await show(t);
    await t.pumpAndSettle();
    await t.ensureVisible(find.byTooltip('故障排查'));
    await t.tap(find.byTooltip('故障排查'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('启动时连接上次的电脑'));
    await t.pumpAndSettle();
    await t.tap(find.text('启动时连接上次的电脑'));
    await t.pumpAndSettle();
    expect(io.vault[mode], 'on');
    expect(io.attempts, isEmpty);
  });
  for (final situation in ['invalid', 'failed', 'delayed', 'during restore']) {
    testWidgets('notification $situation has priority over last computer', (
      t,
    ) async {
      final port = LaunchAlerts();
      if (situation == 'during restore') {
        io.gate = Completer();
      } else if (situation == 'failed') {
        port.fail = true;
      } else {
        port.route = {'host': 'gone.demo.ts.net'};
        if (situation == 'delayed') port.gate = Completer();
      }
      await show(t, alerts: port);
      if (situation == 'during restore') {
        expect(w.restoringComputer, isTrue);
        port.route = {'host': 'gone.demo.ts.net'};
        port.received!();
        await t.pump();
        await t.pump();
        io.gate!.complete();
      } else {
        expect(io.attempts, isEmpty);
        port.gate?.complete();
      }
      await t.pumpAndSettle();
      expect(w.connected, isFalse);
      expect(io.calls, isEmpty);
      expect(io.writes, isEmpty);
    });
  }
}
