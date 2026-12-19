import 'dart:async';
import 'dart:convert';

import 'package:code_assistant/main.dart';
import 'package:code_assistant/preferences.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';

class PrefFixture extends ControlFixture {
  String identity = 'i';
  Completer<void>? barrier;
  bool drop = false;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final result = await super.request(path, body);
    if (path == '/api/auth') {
      result['sessionSync'] = {
        ...obj(result['sessionSync']),
        'identity': identity,
      };
    }
    return result;
  }

  @override
  Future<void> save(String name, String? value) async {
    if (name.startsWith('preferences:')) {
      await barrier?.future;
      if (drop) return;
    }
    await super.save(name, value);
  }
}

void main() {
  late Workbench w;
  late PrefFixture io;
  late ProviderContainer store;
  setUp(() async {
    io = PrefFixture();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
  });
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });
  Future<void> apply(DisplayPreferences next) =>
      w.savePreferences(w.connection, w.preferences, next);
  Future<void> restart() async {
    await w.disconnect();
    io.calls.clear();
    await w.connect(machine);
  }

  test(
    'reader options survive restart but stay with computer and account',
    () async {
      await apply(w.preferences.change(wrapCode: true, expandGroups: true));
      await restart();
      expect(w.preferences.wrapCode, isTrue);
      expect(w.preferences.expandGroups, isTrue);
      await w.disconnect();
      io.identity = 'new-account';
      await w.connect(machine);
      expect(w.preferences.wrapCode, isFalse);
      expect(w.preferences.expandGroups, isFalse);
      final legacy = obj(jsonDecode(w.preferences.encoded))
        ..remove('wrapCode')
        ..remove('expandGroups');
      expect(DisplayPreferences.decode(jsonEncode(legacy)).wrapCode, isFalse);
      expect(
        () => DisplayPreferences.decode(jsonEncode({...legacy, 'wrapCode': 1})),
        throwsFormatException,
      );
    },
  );

  test(
    'tool input and output defaults preserve old records and isolate identities',
    () async {
      final legacy = obj(jsonDecode(w.preferences.encoded))
        ..remove('expandInput')
        ..remove('expandOutput');
      final decoded = DisplayPreferences.decode(jsonEncode(legacy));
      expect(decoded.expandInput && decoded.expandOutput, isTrue);
      for (final key in ['expandInput', 'expandOutput']) {
        expect(
          () => DisplayPreferences.decode(jsonEncode({...legacy, key: 0})),
          throwsFormatException,
        );
      }
      await apply(w.preferences.change(expandInput: false));
      await restart();
      expect(w.preferences.expandInput, isFalse);
      expect(w.preferences.expandOutput, isTrue);
      await apply(w.preferences.change(expandOutput: false));
      await restart();
      expect(w.preferences.expandInput || w.preferences.expandOutput, isFalse);
      await w.disconnect();
      io.identity = 'other';
      await w.connect(machine);
      expect(w.preferences.expandInput && w.preferences.expandOutput, isTrue);
    },
  );

  test(
    'empty launch only loads directory while resume keeps the explicit chat',
    () async {
      await apply(w.preferences.change(startup: 'empty'));
      await restart();
      expect(w.chats, isNotEmpty);
      expect(w.view, isNull);
      expect(io.calls.where((p) => p.contains('/sync')), isEmpty);
      await w.open(w.chats[1]);
      await w.edit('保留草稿');
      await w.disconnect(pause: true);
      await w.connect(machine, resuming: true);
      expect(w.selected?.id, second);
      expect(w.draft, '保留草稿');
      await restart();
      expect(w.view, isNull);
      await apply(w.preferences.change(startup: 'recent'));
      await restart();
      expect(w.selected?.id, second);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'display values remain local to the verified identity and computer',
    () async {
      await apply(
        w.preferences.change(theme: 'dark', fontSize: 20, hidden: {cli}),
      );
      await w.markUnread(w.chats[1], true);
      await restart();
      expect(w.preferences.fontSize, 20);
      expect(w.preferences.theme, 'dark');
      expect(w.visibleEntries, hasLength(2));
      expect(w.preferences.unread, hasLength(1));
      await w.disconnect();
      await w.connect('https://other.demo.ts.net');
      expect(w.preferences.hidden, isEmpty);
      await w.disconnect();
      io.identity = 'account-2';
      await w.connect(machine);
      expect(w.preferences.theme, 'system');
      expect(w.preferences.unread, isEmpty);
      expect(w.visibleEntries, hasLength(3));
      expect(io.writes, isEmpty);
    },
  );
  test(
    'corrupt settings fail to blank, require explicit reset, preserve pending and draft',
    () async {
      final key = 'preferences:${w.scope}';
      await w.edit('保留');
      io.vault['pending:${w.draftKey}'] = 'unknown';
      io.vault[key] = 'broken';
      await restart();
      expect(w.view, isNull);
      expect(w.preferencesInvalid, isTrue);
      await expectLater(
        apply(w.preferences.change(theme: 'dark')),
        throwsStateError,
      );
      expect(io.vault[key], 'broken');
      await w.savePreferences(
        w.connection,
        w.preferences,
        DisplayPreferences.fallback,
        reset: true,
      );
      await w.open(w.chats.first);
      expect(w.draft, '保留');
      expect(w.pending, 'unknown');
    },
  );
  test(
    'invalid last target cannot attach to a fallback conversation',
    () async {
      for (final saved in ['invalid', '[]', '["codex","other","$first"]']) {
        io.vault['last:${w.scope}'] = saved;
        await restart();
        expect(w.view, isNull);
        expect(io.calls.where((p) => p.contains('/sync')), isEmpty);
      }
    },
  );
  test(
    'a stale or missing save receipt requires a fresh read before another edit',
    () async {
      final key = 'preferences:${w.scope}';
      io.vault[key] = const DisplayPreferences(extra: {'future': 123}).encoded;
      await expectLater(
        apply(w.preferences.change(theme: 'light')),
        throwsStateError,
      );
      await w.reloadPreferences(w.connection);
      io.drop = true;
      await expectLater(
        apply(w.preferences.change(theme: 'dark')),
        throwsStateError,
      );
      expect(w.preferencesInvalid, isTrue);
      expect(w.preferences.theme, 'system');
      io.drop = false;
      await w.reloadPreferences(w.connection);
      await apply(w.preferences.change(theme: 'dark'));
      expect(jsonDecode(io.vault[key]!)['future'], 123);
    },
  );
  test(
    'in-flight save remains scoped after switch and rejects simultaneous edit',
    () async {
      final old = w.connection, previous = w.preferences;
      io.barrier = Completer<void>();
      final saving = apply(previous.change(fontSize: 15));
      await Future<void>.delayed(Duration.zero);
      await expectLater(apply(previous.change(fontSize: 20)), throwsStateError);
      io.identity = 'other';
      await restart();
      io.barrier!.complete();
      await expectLater(saving, throwsStateError);
      await expectLater(
        w.savePreferences(old, previous, previous.change(theme: 'dark')),
        throwsStateError,
      );
      expect(w.preferences.fontSize, 17);
      expect(w.preferencesInvalid, isFalse);
      expect(w.savingPreferences, isFalse);
    },
  );
  test(
    'manual unread does not fetch the target, explicit opening clears only its own mark',
    () async {
      final chat = w.chats[1], alt = w.chats.last;
      io.calls.clear();
      await w.markUnread(chat, true);
      await w.markUnread(alt, true);
      expect(io.calls, isEmpty);
      expect(w.selected?.id, first);
      await w.open(chat);
      expect(w.preferences.unread, {alt.key});
      expect(io.writes, isEmpty);
    },
  );
  test(
    'hidden clients cannot become a startup target or hide the selected entry',
    () async {
      await expectLater(
        apply(w.preferences.change(hidden: {w.entry!.id})),
        throwsStateError,
      );
      await apply(w.preferences.change(hidden: {cli}));
      io.vault['last:${w.scope}'] = jsonEncode([cli, cli, second]);
      await restart();
      expect(w.view, isNull);
      expect(w.visibleEntries.any((e) => e.id == cli), isFalse);
      expect(io.calls.where((p) => p.contains('/sync')), isEmpty);
    },
  );
  test('transfer summary is authenticated, GET only and bounded', () async {
    io.calls.clear();
    final usage = await w.usage(w.connection);
    expect(io.calls, [
      '/api/auth',
      '/api/session-transfers/summary',
      '/api/auth',
    ]);
    expect(sizeLabel(usage.bytes), '32.0 KiB');
    expect(sizeLabel(usage.reused), '16.0 KiB');
    expect(
      () => TransferUsage({
        'sessionCount': 0,
        'totalBytes': -1,
        'totalReusedBytes': 0,
      }),
      throwsStateError,
    );
    expect(
      () => TransferUsage({'sessionCount': 0, 'totalBytes': '1'}),
      throwsStateError,
    );
    expect(io.writes, isEmpty);
  });
  Future<void> mount(WidgetTester t) async {
    t.view.physicalSize = const Size(360, 780);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder finder) async {
    await t.ensureVisible(finder);
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  testWidgets(
    'general settings keep the selected background mode separate from alerts',
    (t) async {
      await mount(t);
      await tap(t, find.byTooltip('对话列表'));
      await tap(t, find.byTooltip('设置'));
      await tap(t, find.text('通用'));
      expect(find.text('后台保持'), findsOneWidget);
      expect(w.preferences.background, 'smart');
      expect(find.text('智能保持'), findsOneWidget);
      expect(find.textContaining('当前网关不支持后台同步'), findsOneWidget);
      for (final item in [('持久在线', 'always'), ('关闭', 'off')]) {
        await tap(
          t,
          find.descendant(
            of: find.byType(ChoiceChip),
            matching: find.text(item.$1),
          ),
        );
        expect(w.preferences.background, item.$2);
        expect(w.preferences.alerts, isFalse);
      }
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await restart();
      expect(w.preferences.background, 'off');
      await w.disconnect();
      io.identity = 'other';
      await w.connect(machine);
      expect(w.preferences.background, 'smart');
      expect(io.writes, isEmpty);
      await w.disconnect();
    },
  );

  testWidgets(
    'settings change live theme and font, handle 200 percent text, split only on tablet',
    (t) async {
      await mount(t);
      await tap(t, find.byTooltip('对话列表'));
      await tap(t, find.byTooltip('设置'));
      await tap(t, find.text('外观'));
      await tap(t, find.text('深色'));
      await tap(t, find.text('大'));
      expect(w.preferences.fontSize, 20);
      expect(
        t.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.dark,
      );
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('通用'), findsOneWidget);
      t.platformDispatcher.textScaleFactorTestValue = 1;
      t.view.physicalSize = const Size(1100, 760);
      await t.pumpAndSettle();
      expect(find.text('启动时'), findsOneWidget);
      await tap(t, find.text('数据与存储'));
      expect(find.text('32.0 KiB'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'sidebar marks a non-current chat, filters by unread and opens it',
    (t) async {
      await mount(t);
      await tap(t, find.byTooltip('对话列表'));
      await t.longPress(find.text(w.chats[1].title));
      await t.pumpAndSettle();
      await tap(t, find.text('标为未读'));
      await tap(t, find.byTooltip('筛选对话'));
      await tap(t, find.text('仅未读'));
      await tap(t, find.text('应用筛选'));
      expect(find.text('整理接口文档'), findsNothing);
      await tap(t, find.text(w.chats[1].title));
      expect(w.selected!.id, second);
      expect(w.preferences.unread, isEmpty);
      expect(io.writes, isEmpty);
      await w.disconnect();
    },
  );
  testWidgets(
    'short viewport with keyboard and large text keeps the drawer usable',
    (t) async {
      await mount(t);
      await tap(t, find.byTooltip('对话列表'));
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      t.view.physicalSize = const Size(320, 600);
      t.view.viewInsets = const FakeViewPadding(bottom: 325);
      await t.pumpAndSettle();
      await t.enterText(find.widgetWithText(TextField, '搜索项目或对话'), '接口');
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        find.text('整理接口文档'),
        100,
        scrollable: find
            .descendant(
              of: find.byType(Drawer),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.pumpAndSettle();
      expect(find.text('整理接口文档').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
