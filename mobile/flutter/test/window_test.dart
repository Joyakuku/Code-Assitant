import 'package:code_assistant/timing.dart';
import 'dart:async';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/catalog.dart';
import 'package:code_assistant/session_window.dart';
import 'package:code_assistant/passive_scope.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'window_fixture.dart';

void main() {
  late Workbench w;
  late WindowFixture io;
  late ProviderContainer store;
  setUp(() async {
    io = WindowFixture();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
    io.calls.clear();
  });
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });
  test('unassigned groups never expose the directory in the subtitle', () {
    final groups = catalog([
      for (final cwd in ['/work/alpha', '/other/beta'])
        Chat(w.entry!, {
          'cwd': cwd,
          'projectName': '未归类',
          'projectKey': 'local|unassigned',
        }),
    ], (_) => Activity.none);
    expect(groups, hasLength(2));
    expect(
      groups.every((group) => group.name == '未归类' && group.subtitle.isEmpty),
      isTrue,
    );
  });
  test(
    'full paths, backend, explicit project, unassigned and pinned identities',
    () {
      Chat row(String cwd, [Map<String, dynamic> other = const {}]) =>
          Chat(w.entry!, {'cwd': cwd, ...other});
      final input = [
        row('/work/Atlas/'),
        row('/work/Atlas', {'projectKey': 'local|unassigned'}),
        row('/tmp/Atlas'),
        row(r'C:\work\Atlas\'),
        row('/work/Atlas', {'backend': 'cli'}),
        row('/work/Atlas', {'projectId': 'x'}),
        row('/other', {'projectId': 'x'}),
        row('/tmp/置顶'),
        row('/pinned', {'bridgePinned': true}),
      ];
      final groups = catalog(input, (_) => Activity.none);
      expect(groups.map((g) => g.key).toSet(), hasLength(7));
      expect(groups.first.pinned, isTrue);
      expect(groups[1].chats, input.take(2));
      expect(groups[2].subtitle, '/tmp/Atlas');
      expect(groups[3].name, 'Atlas');
      expect(groups[4].subtitle, '/work/Atlas · cli');
      expect(groups[5].subtitle, '/work/Atlas · x');
      expect(groups[5].chats, hasLength(2));
      expect(groups.last.subtitle, '/tmp/置顶');
    },
  );
  test(
    'pending requests override active, offline or read-only clears activity',
    () {
      expect(
        activityOf({
          'status': 'active',
          'requests': [
            {'id': 'x'},
          ],
        }),
        Activity.awaiting,
      );
      expect(activityOf({'turnStatus': 'inProgress'}), Activity.running);
      expect(
        activityOf({'turnStatus': 'inProgress', 'status': 'idle'}),
        Activity.none,
      );
      for (final row in [
        {'readOnly': true},
        {'connected': false},
        {
          'access': {'readOnly': true},
        },
      ]) {
        expect(
          activityOf({...row, 'awaitingResponse': true, 'status': 'active'}),
          Activity.none,
        );
      }
    },
  );
  test(
    'authenticated Codex batches stay on original host, never open chats',
    () async {
      await w.choose(w.api.entries[1]);
      io.calls.clear();
      final ids = [first, second, for (int i = 0; i < 999; i++) 'id$i'];
      final states = await readActivity(w.api, w.entry!, ids, () => true);
      expect(io.batches.map((r) => r['hosts'][cli].length), [500, 500, 1]);
      expect(states[first], Activity.running);
      expect(states[second], Activity.awaiting);
      expect(io.calls.where((p) => p.contains('sync')), isEmpty);
      expect(io.writes, isEmpty);
    },
  );
  test('ignore foreign host and reject duplicate rows', () async {
    io.foreign = true;
    expect(await readActivity(w.api, w.entry!, [first], () => true), isEmpty);
    io.foreign = false;
    io.duplicate = true;
    await expectLater(
      readActivity(w.api, w.entry!, [first], () => true),
      throwsStateError,
    );
  });
  test('discard cancelled batch without fetching further hosts', () async {
    final gate = io.barrier = Completer<void>();
    var current = true;
    final call = readActivity(w.api, w.entry!, [
      for (int i = 0; i < 501; i++) '$i',
    ], () => current);
    await Future<void>.delayed(Duration.zero);
    current = false;
    gate.complete();
    await expectLater(call, throwsStateError);
    expect(io.batches, hasLength(1));
  });
  test(
    'copy preserves exact title and path, Codex links only on supported entries',
    () {
      Map<String, String> choices(String entry) => copyChoices(
        Chat(Entry(entry, '', false), {
          'title': ' A\nB ',
          'id': first,
          'cwd': '/a b/',
        }),
      );
      expect(choices('codex'), {
        '会话链接': 'codex://threads/$first',
        '会话 ID': first,
        '会话标题': ' A\nB ',
        '工作目录': '/a b/',
      });
      expect(
        choices(cli)['会话链接'],
        'codex://threads/$first?hostId=${Uri.encodeComponent(cli)}',
      );
      for (final e in ['deepseek', 'wsl:1']) {
        expect(choices(e).containsKey('会话链接'), isFalse);
      }
    },
  );
  for (final index in [0, 1, 2]) {
    test(
      'passive reader entry $index preserves draft, position, unread, last and subscription',
      () async {
        if (index != 0) await w.choose(w.api.entries[index]);
        final target = w.chats[1];
        await w.edit('保留输入');
        await w.markUnread(target, true);
        final initial = Map.of(io.vault),
            sub = io.subscriptions,
            view = w.view,
            before = w.before;
        final reader = WindowReader(w, target);
        await reader.load();
        await reader.load(earlier: true);
        expect(reader.messages.first['key'], 'older');
        final detail = Reading.window(reader, reader.messages[2]);
        expect((await detail.process())['rows'], isNotEmpty);
        expect(io.calls.last, contains(second));
        expect(io.subscriptions, sub);
        expect(w.view, same(view));
        expect(w.before, before);
        expect(w.draft, '保留输入');
        expect(w.preferences.unread, contains(target.key));
        expect(io.vault, initial);
        expect(io.writes, isEmpty);
      },
    );
  }
  for (final key in [
    'owner',
    'provider',
    'auth',
    'cwd',
    'draftAccountIdentity',
    'temporary',
    'sideChat',
    'archived',
    'readable',
  ]) {
    test('recheck target $key before paging', () async {
      final reader = WindowReader(w, w.chats[1]);
      await reader.load();
      io.metadata[key] = key == 'readable' ? false : true;
      await expectLater(reader.load(earlier: true), throwsStateError);
      expect(io.calls.where((p) => p.contains('mode=older')), isEmpty);
      expect(reader.messages, hasLength(3));
    });
  }
  test('reject repeated cursor, duplicate keys and foreign metadata', () async {
    final reader = WindowReader(w, w.chats[1]);
    await reader.load();
    for (final bad in [
      {'before': 'older-key'},
      {
        'rows': [
          {'key': 'b'},
        ],
      },
      {
        'meta': {'id': first},
      },
      {
        'session': {'readable': false},
      },
      {'draftAccountIdentity': 'other'},
    ]) {
      io.older = bad;
      await expectLater(reader.load(earlier: true), throwsStateError);
      expect(reader.messages, hasLength(3));
    }
  });
  test('navigation invalidates pending response and detail', () async {
    final reader = WindowReader(w, w.chats[1]);
    await reader.load();
    final detail = Reading.window(reader, reader.messages[1]);
    final gate = io.hold = Completer<void>();
    final pending = reader.load(earlier: true);
    await Future<void>.delayed(Duration.zero);
    await w.open(w.chats[1]);
    gate.complete();
    await expectLater(pending, throwsStateError);
    expect(detail.current, isFalse);
    expect(reader.messages, hasLength(3));
  });
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> drawer(WidgetTester t) async {
    t.view.physicalSize = const Size(375, 810);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    expect(io.batches, isEmpty);
    await tap(t, find.byTooltip('对话列表'));
  }

  Future<void> menu(WidgetTester t) async {
    await t.longPress(find.text(w.chats[1].title));
    await t.pumpAndSettle();
  }

  testWidgets('window has its own process stack, paging and back navigation', (
    t,
  ) async {
    await drawer(t);
    await menu(t);
    await tap(t, find.text('在只读窗口中打开'));
    final window = find.byType(SessionWindow);
    expect(window, findsOneWidget);
    expect(
      find.descendant(of: window, matching: find.byType(TextField)),
      findsNothing,
    );
    expect(
      find.descendant(of: window, matching: find.byTooltip('引用到草稿')),
      findsNothing,
    );
    await tap(t, find.text('读取更早消息'));
    expect(find.text('较早的消息'), findsOneWidget);
    await tap(
      t,
      find.descendant(
        of: find.byType(SessionWindow),
        matching: find.byTooltip('展开过程预览'),
      ),
    );
    await tap(
      t,
      find.descendant(
        of: find.byType(SessionWindow),
        matching: find.text('完整详情'),
      ),
    );
    expect(find.text('flutter test'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(window, findsOneWidget);
    await tap(t, find.byTooltip('关闭只读窗口'));
    expect(window, findsNothing);
    expect(w.selected?.id, first);
    expect(io.writes, isEmpty);
  });
  testWidgets('disconnect removes all nested routes, including process page', (
    t,
  ) async {
    await drawer(t);
    await menu(t);
    await tap(t, find.text('在只读窗口中打开'));
    await tap(
      t,
      find.descendant(
        of: find.byType(SessionWindow),
        matching: find.byTooltip('展开过程预览'),
      ),
    );
    await tap(
      t,
      find.descendant(
        of: find.byType(SessionWindow),
        matching: find.text('完整详情'),
      ),
    );
    await w.disconnect(pause: true);
    await t.pumpAndSettle();
    expect(find.text('flutter test'), findsNothing);
    expect(find.byType(SessionWindow, skipOffstage: false), findsNothing);
    expect(t.takeException(), isNull);
  });
  testWidgets('collapsed totals, awaiting filter and restore with 180% text', (
    t,
  ) async {
    await drawer(t);
    await tap(
      t,
      find.descendant(of: find.byType(Drawer), matching: find.text('Atlas')),
    );
    expect(find.text('1 待回应 · 1 运行中'), findsOneWidget);
    await tap(t, find.byTooltip('筛选对话'));
    await tap(t, find.text('仅待回应'));
    await tap(t, find.text('应用筛选'));
    expect(find.text(w.chats[1].title), findsOneWidget);
    expect(find.text(w.chats.last.title), findsNothing);
    t.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
  testWidgets('clipboard errors show feedback and stale choices are ignored', (
    t,
  ) async {
    var copies = 0;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copies++;
        throw PlatformException(code: 'denied');
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await drawer(t);
    await menu(t);
    await tap(t, find.text('复制会话信息'));
    await tap(t, find.text('会话 ID'));
    expect(find.text('无法访问剪贴板'), findsOneWidget);
    await menu(t);
    await tap(t, find.text('复制会话信息'));
    final stale = t
        .widget<ListTile>(find.widgetWithText(ListTile, '会话 ID'))
        .onTap!;
    await w.open(w.chats[1]);
    await t.pumpAndSettle();
    expect(find.text('会话 ID'), findsNothing);
    expect(find.text('会话已变化，请重新打开菜单'), findsOneWidget);
    stale();
    await t.pumpAndSettle();
    expect(copies, 1);
    await w.disconnect();
  });

  for (final field in [
    'cwd',
    'owner',
    'auth',
    'provider',
    'draftAccountIdentity',
    'projectId',
    'title',
    'access',
    'available',
    'bridgePinned',
    'running',
  ]) {
    testWidgets('directory change withdraws open copy menu $field', (t) async {
      var copied = false;
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = true;
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await drawer(t);
      await menu(t);
      await tap(t, find.text('复制会话信息'));
      final stale = t
          .widget<ListTile>(find.widgetWithText(ListTile, '会话 ID'))
          .onTap!;
      io.directory[field] = switch (field) {
        'access' => {'readable': false},
        'available' => false,
        'running' || 'bridgePinned' => true,
        _ => 'changed',
      };
      await w.refresh();
      await t.pumpAndSettle();
      expect(find.text('会话已变化，请重新打开菜单'), findsOneWidget);
      expect(find.text('会话 ID'), findsNothing);
      stale();
      await t.pumpAndSettle();
      expect(copied, false);
      expect(w.selected!.id, first);
      expect(io.writes, isEmpty);
      await w.disconnect();
    });
  }
  for (final scale in [1.0, 2.0]) {
    for (final gesture in [true, false]) {
      testWidgets(
        'return from copy keeps menu and original target $scale $gesture',
        (t) async {
          await drawer(t);
          await menu(t);
          t.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          await t.pumpAndSettle();
          await tap(t, find.text('复制会话信息'));
          expect(find.text('会话 ID'), findsOneWidget);
          io.directory['updatedAt'] = 123;
          await w.refresh();
          await t.pumpAndSettle();
          expect(find.text('会话 ID'), findsOneWidget);
          if (gesture) {
            await t.binding.handlePopRoute();
            await t.pumpAndSettle();
          } else {
            await tap(t, find.byType(BackButton));
          }
          expect(find.text('会话 ID'), findsNothing);
          expect(find.text('在只读窗口中打开'), findsOneWidget);
          await tap(t, find.text('标为未读'));
          expect(w.preferences.unread, {w.chats[1].key});
          expect(w.selected!.id, first);
          expect(io.writes, isEmpty);
          expect(t.takeException(), isNull);
          await w.disconnect();
        },
      );
    }
  }
  testWidgets(
    'a changed unread mark invalidates an old menu without toggling it back',
    (t) async {
      await drawer(t);
      await menu(t);
      final stale = t
          .widget<ListTile>(find.widgetWithText(ListTile, '标为未读'))
          .onTap!;
      await w.markUnread(w.chats[1], true);
      await t.pumpAndSettle();
      expect(find.text('会话已变化，请重新打开菜单'), findsOneWidget);
      stale();
      await t.pumpAndSettle();
      expect(w.preferences.unread, {w.chats[1].key});
      expect(find.text('会话已变化，请重新打开菜单'), findsOneWidget);
      expect(io.writes, isEmpty);
      await w.disconnect();
    },
  );

  test(
    'timings exclude data, isolate samples and forget callbacks after clear',
    () async {
      final log = w.timing;
      final entries = log.events;
      expect(
        entries.map((e) => e.stage),
        containsAllInOrder([
          Stage.connect,
          Stage.ready,
          Stage.authenticated,
          Stage.listed,
          Stage.merged,
          Stage.subscribed,
        ]),
      );
      expect(entries.map((e) => e.id).toSet(), hasLength(1));
      expect(entries.toString(), isNot(contains(first)));
      expect(entries.toString(), isNot(contains(w.host)));
      final mark = log.start(Stage.chat);
      for (int i = 0; i < 100; i++) {
        mark(Stage.merged);
      }
      expect(log.events.length, entries.length + 2);
      for (int i = 0; i < 100; i++) {
        log.start(Stage.window);
      }
      expect(log.events, hasLength(96));
      log.clear();
      mark(Stage.firstEvent);
      expect(log.events, isEmpty);
      await w.open(w.chats[1]);
      expect(log.events.first.stage, Stage.chat);
      expect(log.events.first.ms, 0);
      expect(io.writes, isEmpty);
    },
  );
  test('member loss prevents a new request to read history', () async {
    final reader = WindowReader(w, w.chats[1]);
    io.directory = {'readable': false};
    await expectLater(reader.load(), throwsStateError);
    expect(io.calls.where((p) => p.contains('mode=recent')), isEmpty);
  });
  testWidgets(
    'timings available after failed connection, reset without storage',
    (t) async {
      await w.disconnect();
      io.offline = true;
      await w.connect(machine);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.byTooltip('故障排查'));
      await tap(t, find.text('本次运行耗时'));
      expect(find.text('操作失败'), findsOneWidget);
      await tap(t, find.byTooltip('清除耗时'));
      expect(find.text('暂无运行耗时记录'), findsOneWidget);
      expect(w.timing.events, isEmpty);
    },
  );
}
