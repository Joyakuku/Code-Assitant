import 'dart:async';
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/sidebar.dart';
import 'package:code_assistant/timing.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'startup_fixture.dart';

class _Session extends StartupFixture implements SuspendableTransport {
  int parks = 0;
  Completer<void>? directory;
  bool gone = false;
  String? nodeFailure;
  int? authFailure;
  bool malformedClients = false;
  @override
  Future<void> connect(String host, void Function(String) report) async {
    await super.connect(host, report);
    if (nodeFailure case final code?) throw PrivateFailure.fromPhase(code);
  }

  @override
  Future<void> park() async {
    parks++;
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final url = Uri.parse(path);
    if (url.path == '/api/sessions' && body == null) {
      final wait = directory;
      directory = null;
      await wait?.future;
    }
    if (gone && url.queryParameters['mode'] == 'recent') {
      throw GatewayHttpFailure(410);
    }
    if (url.path == '/api/auth' && authFailure != null) {
      throw GatewayHttpFailure(authFailure!);
    }
    final response = await super.request(path, body);
    if (url.path == '/api/auth' && malformedClients) {
      response['enabledClients'] = 'codex';
    }
    return response;
  }
}

void main() {
  late _Session io;
  late Workbench w;
  ProviderContainer? container;
  setUp(() async {
    WidgetsBindingState.foreground = true;
    io = _Session();
    io.messages
      ..clear()
      ..addAll([
        for (int i = 0; i < 42; i++)
          {'role': 'user', 'key': 'r$i', 'version': '1', 'text': '阅读行 $i'},
      ]);
    w = Workbench(io);
    await w.connect(machine);
    await w.edit(
      '保留输入',
      selection: const TextSelection(baseOffset: 1, extentOffset: 3),
    );
    io.attempts.clear();
  });
  tearDown(() async {
    if (container != null) {
      container!.dispose();
      container = null;
    } else {
      w.dispose();
    }
    await io.events.close();
    WidgetsBindingState.foreground = true;
  });

  Future<void> mount(WidgetTester t) async {
    container = ProviderContainer(
      overrides: [workbenchProvider.overrideWith((_) => w)],
    );
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
        child: const AssistantApp(),
      ),
    );
    await t.pumpAndSettle();
  }

  Finder readingList() => find
      .descendant(
        of: find.byType(Conversation),
        matching: find.byType(CustomScrollView),
      )
      .first;

  for (final kind in ['blank', 'gaps', 'empty', 'hasNewer']) {
    test('warm session does not require a cold excerpt: $kind', () async {
      if (kind == 'blank') {
        await w.savePreferences(
          w.connection,
          w.preferences,
          w.preferences.change(startup: 'empty'),
        );
      } else if (kind == 'empty') {
        io.messages.clear();
        await w.refresh();
      } else {
        w.view!.wire[kind] = true;
      }
      expect(w.saveScreen(), isNull);
      final key = w.draftKey;
      await w.disconnect(pause: true);
      final display = w.displayReading!;
      expect(display, isA<WarmReading>());
      expect(display.editorKey, key);
      expect(display.mountedRows, hasLength(io.messages.length));
      expect(display.input, '保留输入');
      expect(display.encoded, isNot(contains('保留输入')));
      expect(w.canSubmit, isFalse);
      await w.screenSaved;
      expect(io.vault['launch-reading:v1:${w.host}'], isNull);
      await w.resumeSession();
      expect(w.draftKey, key);
      expect(io.writes, isEmpty);
    });
  }

  for (final clear in [true, false]) {
    test(
      'explicit preview privacy survives warm pause: clear=$clear',
      () async {
        if (clear) {
          await w.clearLaunchReading();
        } else {
          await w.setLaunchReading(false);
        }
        await w.disconnect(pause: true);
        expect(w.displayReading, isNull);
        expect(w.canSubmit, isFalse);
        await w.resumeSession();
        expect(w.draft, '保留输入');
      },
    );
  }

  test(
    'a repeated pause during directory lookup keeps the exact target',
    () async {
      await w.open(w.chats.singleWhere((c) => c.id == second));
      await w.edit('第二个会话');
      final original = w.draftKey;
      await w.disconnect(pause: true);
      final local = w.displayReading!;
      final wait = io.directory = Completer<void>();
      final previous = w.resumeSession();
      await Future<void>.delayed(Duration.zero);
      expect(io.directory, isNull);
      expect(w.connected, isTrue);
      expect(w.view, isNull);
      w.typeLocally(local, '后来输入', const TextSelection.collapsed(offset: 2));
      await w.disconnect(pause: true);
      await w.resumeSession();
      final latest = w.view;
      wait.complete();
      await previous;
      expect(w.view, same(latest));
      expect(w.draftKey, original);
      expect(w.draft, '后来输入');
      expect(w.cursor!.extentOffset, 2);
      expect(io.writes, isEmpty);
    },
  );

  test(
    'changed local owner revokes the warm page before network returns',
    () async {
      await w.disconnect(pause: true);
      final gate = io.gate = Completer<void>();
      final name = 'offline-owner:${w.host}';
      final other = 'c' * 64;
      io.vault[name] = other;
      final resume = w.resumeSession();
      await Future<void>.delayed(Duration.zero);
      expect(w.displayReading, isNull);
      expect(w.connected, isFalse);
      expect(w.canSubmit, isFalse);
      gate.complete();
      await resume;
      expect(io.vault[name], other);
      expect(io.writes, isEmpty);
    },
  );

  for (final hide in [true, false]) {
    test(
      'cold local editor checks the owner again before reconnect, hide=$hide',
      () async {
        await w.disconnect(pause: true);
        await w.screenSaved;
        w.dispose();
        w = Workbench(io);
        io.offline = true;
        await w.startSavedComputer(() => true);
        await Future<void>.delayed(Duration.zero);
        final page = w.displayReading!;
        expect(page, isNot(isA<WarmReading>()));
        expect(page.editable, isTrue);
        w.typeLocally(
          page,
          '继续输入',
          const TextSelection(baseOffset: 3, extentOffset: 1),
        );
        if (hide) await w.disconnect(pause: true);
        final owner = 'offline-owner:${w.host}';
        final gate = io.ownerGate = Completer<void>();
        final network = io.gate = Completer<void>();
        final resume = hide ? w.resumeSession() : w.retryReading();
        await Future<void>.delayed(Duration.zero);
        expect(page.editable, isFalse);
        w.typeLocally(page, '不应接受', const TextSelection.collapsed(offset: 1));
        expect(page.input, '继续输入');
        io.vault[owner] = 'd' * 64;
        gate.complete();
        await Future<void>.delayed(Duration.zero);
        expect(w.displayReading, isNull);
        expect(w.canSubmit, isFalse);
        network.complete();
        await resume;
        expect(io.vault[owner], 'd' * 64);
        expect(io.writes, isEmpty);
      },
    );
  }

  for (final outcome in ['valid', 'denied', 'malformed']) {
    test('cold authentication unavailable then $outcome', () async {
      await w.disconnect(pause: true);
      await w.screenSaved;
      w.dispose();
      w = Workbench(io);
      io.authFailure = 503;
      await w.startSavedComputer(() => true);
      await Future<void>.delayed(Duration.zero);
      final page = w.displayReading!;
      expect(page.editable, isTrue);
      expect(w.canSubmit, isFalse);
      const range = TextSelection(baseOffset: 4, extentOffset: 1);
      w.typeLocally(page, '未联网时输入', range);
      await w.disconnect(pause: true);
      await w.resumeSession();
      expect(w.displayReading, same(page));
      expect(page.editable, isTrue);
      expect(page.selection, range);
      expect(w.canSubmit, isFalse);
      io.authFailure = outcome == 'denied' ? 403 : null;
      io.malformedClients = outcome == 'malformed';
      await w.retryReading();
      expect(w.displayReading, isNull);
      if (outcome == 'valid') {
        expect(w.view!.binding, page.binding);
        expect(w.draft, '未联网时输入');
        expect(w.cursor, range);
        expect(io.vault['draft:${w.draftKey}'], w.draft);
      } else {
        expect(w.view, isNull);
        expect(w.draft, isEmpty);
        expect(w.canSubmit, isFalse);
      }
      expect(io.writes, isEmpty);
    });
  }

  test(
    'offline picker retains only a retryable reader and no send grant',
    () async {
      w.picking = true;
      w.pausePicker();
      final page = w.displayReading!;
      io.offline = true;
      await w.resumePicker();
      expect(w.connected, isFalse);
      expect(w.displayReading, same(page));
      expect(w.canSubmit, isFalse);
      w.picking = false;
      w.typeLocally(page, '中途编辑', const TextSelection.collapsed(offset: 2));
      io.offline = false;
      await w.retryReading();
      expect(w.draft, '中途编辑');
      expect(io.writes, isEmpty);
    },
  );

  test(
    'picker never restores an old grant after local owner replacement',
    () async {
      w.picking = true;
      w.pausePicker();
      expect(w.displayReading, isNotNull);
      io.vault['offline-owner:${w.host}'] = 'c' * 64;
      await w.resumePicker();
      expect(w.displayReading, isNull);
      expect(w.canSubmit, isFalse);
      expect(w.connected, isFalse);
      expect(io.writes, isEmpty);
    },
  );

  test('offline identity and connectivity errors have separate policies', () {
    for (final code in ['changed', 'offline', 'timeout']) {
      expect(transientReadFailure(PrivateFailure.fromPhase(code)), isTrue);
    }
    for (final code in ['unknown', 'storage', 'login', 'missing']) {
      expect(transientReadFailure(PrivateFailure.fromPhase(code)), isFalse);
    }
    for (final status in [400, 401, 403, 404, 410]) {
      expect(transientReadFailure(GatewayHttpFailure(status)), isFalse);
    }
    expect(transientReadFailure(GatewayHttpFailure(503)), isTrue);
  });

  test('a vanished target withdraws the local screen and editor', () async {
    await w.disconnect(pause: true);
    io.gone = true;
    await w.resumeSession();
    expect(w.displayReading, isNull);
    expect(w.view, isNull);
    expect(w.draft, isEmpty);
    expect(w.canSubmit, isFalse);
    expect(io.writes, isEmpty);
  });

  Future<void> phone(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    await mount(t);
  }

  Future<void> returnToApp(WidgetTester t) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
      await t.pump();
    }
    await t.pump(const Duration(milliseconds: 1100));
  }

  testWidgets('old menu and tool hit targets never cancel a slow resume', (
    t,
  ) async {
    await phone(t);
    final menu = t.getCenter(find.byTooltip('对话列表'));
    final tool = t.getCenter(find.byTooltip('对话工具'));
    final field = find.byType(TextField).last;
    final editor = t.widget<TextField>(field).controller!;
    final title = w.selected!.title;
    final other = w.chats[1].title;
    final gate = io.gate = Completer<void>();
    final directory = io.directory = Completer<void>();
    await returnToApp(t);
    final page = w.displayReading!;
    final ticket = w.connection;
    final calls = io.calls.length;
    expect(t.getCenter(find.byKey(const ValueKey('composer-tools'))), tool);
    expect(find.byTooltip('项目工作台'), findsNothing);
    expect(find.byTooltip('搜索对话内容'), findsOneWidget);
    expect(find.byIcon(Icons.edit_square), findsNothing);
    expect(find.byTooltip('取消连接'), findsNothing);
    expect(find.text('取消连接'), findsNothing);
    await t.tapAt(tool);
    await t.pump();
    expect(w.displayReading, same(page));
    await t.enterText(field, '等待核验时继续写');
    await t.pump();
    await t.tapAt(menu);
    await t.pumpAndSettle();
    expect(find.byType(ConnectPage), findsNothing);
    expect(
      find.descendant(of: find.byType(Drawer), matching: find.text(title)),
      findsOneWidget,
    );
    expect(find.byType(Sidebar), findsNothing);
    expect(find.text(other), findsNothing);
    expect(find.byTooltip('刷新列表'), findsNothing);
    expect(w.connection, ticket);
    expect(io.calls, hasLength(calls));
    expect(w.canSubmit, isFalse);
    gate.complete();
    await t.pumpAndSettle();
    expect(w.connected, isTrue);
    expect(w.view, isNull);
    expect(find.text('正在恢复连接'), findsOneWidget);
    expect(find.byType(Sidebar), findsNothing);
    directory.complete();
    await t.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.byTooltip('刷新列表'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(t.widget<TextField>(field).controller, same(editor));
    expect(w.draft, '等待核验时继续写');
    expect(w.selected!.title, title);
    expect(w.connection, ticket);
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
    await w.disconnect();
  });

  for (final phase in ['parked', 'closing', 'closed', 'failed']) {
    testWidgets(
      'native $phase keeps the reader and retries on next foreground',
      (t) async {
        await phone(t);
        await w.open(w.chats.singleWhere((c) => c.id == second));
        await w.savePreferences(
          w.connection,
          w.preferences,
          w.preferences.change(startup: 'empty'),
        );
        await t.pumpAndSettle();
        final key = w.draftKey;
        final editor = find.byType(TextField).last;
        final controller = t.widget<TextField>(editor).controller;
        final position = t.getRect(editor);
        io.nodeFailure = phase;
        await returnToApp(t);
        await t.pumpAndSettle();
        expect(find.byType(ConnectPage), findsNothing);
        expect(find.text('重试'), findsOneWidget);
        expect(w.displayReading?.editorKey, key);
        expect(w.canSubmit, isFalse);
        expect(t.getRect(editor), position);
        await t.enterText(editor, '离线补充');
        io.nodeFailure = null;
        await returnToApp(t);
        await t.pumpAndSettle();
        expect(io.attempts, hasLength(2));
        expect(w.draftKey, key);
        expect(w.draft, '离线补充');
        expect(t.widget<TextField>(editor).controller, same(controller));
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox.shrink());
        await w.disconnect();
      },
    );
  }

  for (final phase in ['storage', 'login', 'missing', 'unknown']) {
    test(
      'native $phase withdraws the reader without automatic retry',
      () async {
        io.nodeFailure = phase;
        await w.disconnect(pause: true);
        await w.resumeSession();
        expect(w.displayReading, isNull);
        expect(w.canSubmit, isFalse);
        expect(io.attempts, hasLength(1));
        expect(io.writes, isEmpty);
      },
    );
  }

  for (final phase in ['offline', 'changed', 'failed']) {
    testWidgets(
      'disabled previews keep only the retry target on a node failure $phase',
      (t) async {
        await t.runAsync(() => w.setLaunchReading(false));
        await phone(t);
        final key = w.draftKey;
        io.nodeFailure = phase;
        await returnToApp(t);
        await t.pumpAndSettle();
        expect(w.displayReading, isNull);
        expect(find.byType(ConnectPage), findsNothing);
        expect(find.byType(RecoverySurface), findsOneWidget);
        expect(find.textContaining('阅读行'), findsNothing);
        expect(w.canSubmit, isFalse);
        io.nodeFailure = null;
        await t.tap(find.text('重试'));
        await t.pumpAndSettle();
        expect(w.draftKey, key);
        expect(w.draft, '保留输入');
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox.shrink());
        await w.disconnect();
      },
    );
  }
  testWidgets('explicit disconnect cancels the pending foreground retry', (
    t,
  ) async {
    await phone(t);
    io.nodeFailure = 'closed';
    await returnToApp(t);
    expect(w.awaitingResume, isTrue);
    await w.disconnect();
    io.nodeFailure = null;
    await returnToApp(t);
    await t.pumpAndSettle();
    expect(w.awaitingResume, isFalse);
    expect(find.byType(ConnectPage), findsOneWidget);
    expect(io.attempts, hasLength(1));
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('offline drawer can be closed or retried without losing edits', (
    t,
  ) async {
    await phone(t);
    final tool = t.getCenter(find.byTooltip('对话工具'));
    io.offline = true;
    await returnToApp(t);
    await t.pumpAndSettle();
    expect(w.connected, isFalse);
    final page = w.displayReading!;
    expect(find.text('重试'), findsOneWidget);
    expect(t.getCenter(find.byKey(const ValueKey('composer-tools'))), tool);
    await t.tapAt(tool);
    await t.pump();
    expect(io.attempts, hasLength(1));
    await t.enterText(find.byType(TextField).last, '断网期间保留');
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    await t.tap(find.text('切换电脑'));
    await t.pumpAndSettle();
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(w.displayReading, same(page));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(ConnectPage), findsNothing);
    await t.dragFrom(const Offset(2, 320), const Offset(310, 0));
    await t.pumpAndSettle();
    io.offline = false;
    await t.tap(find.text('重试连接'));
    await t.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);
    expect(io.attempts, hasLength(2));
    expect(w.draft, '断网期间保留');
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
    await w.disconnect();
  });

  for (final completed in [false, true]) {
    testWidgets(
      'switch confirmation is scoped to the reader, completed=$completed',
      (t) async {
        await phone(t);
        final gate = io.gate = Completer<void>();
        await returnToApp(t);
        await t.tap(find.byTooltip('对话列表'));
        await t.pumpAndSettle();
        await t.tap(find.text('切换电脑'));
        await t.pumpAndSettle();
        if (completed) {
          gate.complete();
          await t.pumpAndSettle();
        }
        await t.tap(find.text('返回电脑列表'));
        await t.pumpAndSettle();
        if (!completed) {
          gate.complete();
          await t.pumpAndSettle();
        }
        expect(w.connected, completed);
        expect(
          find.byType(ConnectPage),
          completed ? findsNothing : findsOneWidget,
        );
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox.shrink());
        await w.disconnect();
      },
    );
  }

  testWidgets('an open drawer cannot retain the reader after access denial', (
    t,
  ) async {
    await phone(t);
    final title = w.selected!.title;
    final gate = io.gate = Completer<void>();
    await returnToApp(t);
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    gate.completeError(GatewayIdentityRejected());
    await t.pumpAndSettle();
    expect(find.byType(ConnectPage), findsOneWidget);
    expect(find.byType(Drawer), findsNothing);
    expect(find.text(title), findsNothing);
    expect(w.displayReading, isNull);
    expect(w.canSubmit, isFalse);
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'detached window rebinds only local controls before verification',
    (t) async {
      await phone(t);
      final field = find.byType(TextField).last;
      final former = t.widget<TextField>(field).controller!;
      const range = TextSelection(baseOffset: 3, extentOffset: 1);
      former.selection = range;
      await t.pumpAndSettle();
      final state = t.binding.handleAppLifecycleStateChanged;
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.hidden);
      state(AppLifecycleState.paused);
      state(AppLifecycleState.detached);
      expect(w.canSubmit, isFalse);
      final held = w.displayReading;
      final gate = io.gate = Completer<void>();
      state(AppLifecycleState.resumed);
      await t.pumpWidget(const SizedBox());
      expect(find.byType(TextField), findsNothing);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: container!,
          child: const AssistantApp(),
        ),
      );
      await t.pump();
      expect(held, isA<WarmReading>());
      expect(w.displayReading, same(held));
      expect(w.canSubmit, isFalse);
      final editor = t.widget<TextField>(field).controller!;
      expect(editor, isNot(same(former)));
      expect(editor.text, '保留输入');
      expect(editor.selection, range);
      gate.complete();
      await t.pumpAndSettle();
      expect(w.view?.chat.id, first);
      expect(t.widget<TextField>(field).controller, same(editor));
      expect(editor.selection, range);
      expect(io.attempts, hasLength(1));
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    },
  );

  testWidgets('focus loss, hidden, stopped and resumed have one owner', (
    t,
  ) async {
    await mount(t);
    final state = t.binding.handleAppLifecycleStateChanged;
    final field = find.byType(TextField).last;
    final controller = t.widget<TextField>(field).controller!;
    final position = t.getRect(field);
    final list = readingList();
    final reader = t.widget<CustomScrollView>(list).controller!;
    state(AppLifecycleState.inactive);
    state(AppLifecycleState.resumed);
    await t.pump();
    expect(io.parks, 0);
    expect(io.attempts, isEmpty);
    io.gate = Completer<void>();
    state(AppLifecycleState.inactive);
    state(AppLifecycleState.hidden);
    expect(w.suspended, isTrue);
    expect(w.canSubmit, isFalse);
    state(AppLifecycleState.paused);
    state(AppLifecycleState.hidden);
    state(AppLifecycleState.inactive);
    state(AppLifecycleState.resumed);
    state(AppLifecycleState.resumed);
    await t.pump();
    expect(io.parks, 1);
    expect(io.attempts, hasLength(1));
    expect(t.widget<CustomScrollView>(list).controller, same(reader));
    expect(t.widget<TextField>(field).controller, same(controller));
    expect(t.getRect(field), position);
    expect(
      controller.selection,
      const TextSelection(baseOffset: 1, extentOffset: 3),
    );
    await t.enterText(field, '重连时的输入');
    await t.pump();
    io.gate!.complete();
    await t.pumpAndSettle();
    expect(w.draft, '重连时的输入');
    expect(t.widget<TextField>(field).controller, same(controller));
    expect(t.widget<CustomScrollView>(list).controller, same(reader));
    final sample = w.timing.events.lastWhere((e) => e.stage == Stage.resume);
    expect(
      w.timing.events.where((e) => e.id == sample.id).map((e) => e.stage),
      containsAllInOrder([
        Stage.displayed,
        Stage.sessionVerified,
        Stage.sendReady,
      ]),
    );
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
    await w.disconnect();
  });

  testWidgets(
    'system Back preserves a dismissed keyboard across the locked owner frame',
    (t) async {
      t.view.physicalSize = const Size(412, 820);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await mount(t);
      final field = find.byType(TextField).last;
      final editor = t.widget<TextField>(field).controller!;
      final editable = find.descendant(
        of: field,
        matching: find.byType(EditableText),
      );
      final node = t.widget<EditableText>(editable).focusNode;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.showKeyboard(field);
      t.view.viewInsets = const FakeViewPadding(bottom: 260);
      await t.pumpAndSettle();
      await t.tap(field);
      editor.selection = const TextSelection(baseOffset: 3, extentOffset: 1);
      await t.pumpAndSettle();
      // Back dismisses the IME while the native editing client stays focused.
      t.testTextInput.hide();
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      expect(node.hasPrimaryFocus, isTrue);
      final before = t.getRect(field);
      final gate = io.ownerGate = Completer<void>();
      final state = t.binding.handleAppLifecycleStateChanged;
      t.testTextInput.log.clear();
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.hidden);
      state(AppLifecycleState.paused);
      state(AppLifecycleState.hidden);
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.resumed);
      await t.pump();
      expect(node.hasPrimaryFocus, isFalse);
      expect(t.widget<TextField>(field).readOnly, isTrue);
      expect(w.canSubmit, isFalse);
      gate.complete();
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field).readOnly, isFalse);
      expect(t.widget<TextField>(field).controller, same(editor));
      expect(t.widget<EditableText>(editable).focusNode, same(node));
      expect(
        editor.selection,
        const TextSelection(baseOffset: 3, extentOffset: 1),
      );
      expect(t.getRect(field), before);
      expect(
        t.testTextInput.log.map((e) => e.method),
        isNot(contains('TextInput.show')),
      );
      expect(t.testTextInput.isVisible, isFalse);
      await t.tap(field);
      await t.pump();
      expect(t.testTextInput.isVisible, isTrue);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    },
  );

  testWidgets(
    'keyboard dismissal cannot survive renewed editing or ambiguous Home events',
    (t) async {
      t.view.physicalSize = const Size(412, 820);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final state = t.binding.handleAppLifecycleStateChanged;
      state(AppLifecycleState.resumed);
      await mount(t);
      final field = find.byType(TextField).last;
      final editor = t.widget<TextField>(field).controller!;
      final node = t.widget<TextField>(field).focusNode!;
      await t.showKeyboard(field);
      for (final action in ['hardware', 'home', 'tap', 'edit', 'transfer']) {
        if (action != 'hardware') {
          t.view.viewInsets = const FakeViewPadding(bottom: 260);
          await t.pumpAndSettle();
        }
        t.testTextInput.hide();
        t.view.resetViewInsets();
        // During Home the inset may disappear in the very same transition.
        if (action != 'home') await t.pumpAndSettle();
        if (action == 'tap') {
          await t.tap(field);
          await t.pump();
        } else if (action == 'edit') {
          await t.enterText(field, '键盘输入');
          await t.pump();
        } else if (action == 'transfer') {
          node.unfocus();
          await t.pump();
          await t.showKeyboard(field);
        }
        final selection = editor.selection;
        final gate = io.ownerGate = Completer<void>();
        state(AppLifecycleState.inactive);
        state(AppLifecycleState.hidden);
        state(AppLifecycleState.paused);
        state(AppLifecycleState.hidden);
        state(AppLifecycleState.inactive);
        state(AppLifecycleState.resumed);
        await t.pump();
        expect(t.widget<TextField>(field).readOnly, isTrue, reason: action);
        gate.complete();
        await t.pumpAndSettle();
        expect(node.hasPrimaryFocus, isTrue, reason: action);
        expect(t.widget<TextField>(field).focusNode, same(node));
        expect(editor.selection, selection, reason: action);
      }
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    },
  );

  testWidgets(
    'keyboard hide and return preserve selection and the visible line',
    (t) async {
      t.view.physicalSize = const Size(412, 820);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await mount(t);
      final field = find.byType(TextField).last;
      final editor = t.widget<TextField>(field).controller!;
      await t.showKeyboard(field);
      t.view.viewInsets = const FakeViewPadding(bottom: 260);
      editor.selection = const TextSelection(baseOffset: 3, extentOffset: 1);
      await t.pumpAndSettle();
      await t.drag(readingList(), const Offset(0, 870));
      await t.pumpAndSettle();
      final line = find.textContaining('阅读行').hitTestable().first;
      final text = t.widget<EditableText>(line).controller.text;
      final y = t.getTopLeft(line).dy;
      final input = t.getRect(field);
      final state = t.binding.handleAppLifecycleStateChanged;
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.hidden);
      state(AppLifecycleState.paused);
      t.view.resetViewInsets();
      final wait = io.gate = Completer<void>();
      state(AppLifecycleState.hidden);
      state(AppLifecycleState.inactive);
      state(AppLifecycleState.resumed);
      await t.pump();
      expect(t.getTopLeft(find.text(text)).dy, closeTo(y, .5));
      for (final inset in [80.0, 175.0, 260.0]) {
        t.view.viewInsets = FakeViewPadding(bottom: inset);
        await t.pump(const Duration(milliseconds: 16));
        expect(t.getTopLeft(find.text(text)).dy, closeTo(y, .5));
      }
      wait.complete();
      await t.pumpAndSettle();
      expect(t.getRect(field), input);
      expect(t.widget<TextField>(field).controller, same(editor));
      expect(
        editor.selection,
        const TextSelection(baseOffset: 3, extentOffset: 1),
      );
      expect(t.getTopLeft(find.text(text)).dy, closeTo(y, .5));
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    },
  );

  testWidgets(
    'a same-key height change above a reader leaves its line in place',
    (t) async {
      await mount(t);
      final list = readingList();
      await t.drag(list, const Offset(0, 760));
      await t.pumpAndSettle();
      final line = find.textContaining('阅读行').hitTestable().first;
      final text = t.widget<EditableText>(line).controller.text;
      final y = t.getTopLeft(line).dy;
      final index = int.parse(text.split(' ').last) - 1;
      io.messages[index] = {
        ...io.messages[index],
        'text': '长正文补齐 ' * 140,
        'version': '2',
      };
      await w.refresh();
      for (int i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(t.getTopLeft(find.text(text)).dy, closeTo(y, .5));
      }
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    },
  );

  test(
    'picker re-entry cancels stale verification and preserves the editor',
    () async {
      w.picking = true;
      w.pausePicker();
      final local = w.displayReading!;
      expect(local.input, '保留输入');
      expect(w.canSubmit, isFalse);
      final wait = io.gate = Completer<void>();
      final old = w.resumePicker();
      await Future<void>.delayed(Duration.zero);
      w.pausePicker();
      expect(w.displayReading, same(local));
      io.gate = null;
      await w.resumePicker();
      final count = io.calls.length;
      wait.complete();
      await old;
      expect(io.parks, 2);
      expect(io.calls.length, count);
      expect(w.pickerPaused, isFalse);
      expect(w.draft, '保留输入');
      expect(io.writes, isEmpty);
    },
  );
}
