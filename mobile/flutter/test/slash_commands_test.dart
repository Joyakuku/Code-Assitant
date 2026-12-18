import 'package:code_assistant/composer_controls.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/slash_input.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'deep_session_fixture.dart';
import 'fixture.dart';
import 'side_fixture.dart';

void main() {
  for (final source in [
    '/plan/src',
    '/side/chat',
    ' /delete',
    '/new.md',
    '//model',
    '/extension 参数',
    '请看 /archive',
    '/rename-foo',
  ]) {
    test('ordinary text remains available: $source', () {
      final input = SlashInput(source);
      expect(input.reserved, isFalse);
      expect(input.matches(slashLabels.keys), isEmpty);
    });
  }
  test('match localized label or token without suggesting disabled items', () {
    expect(SlashInput('/重命').matches(slashLabels.keys), ['rename']);
    expect(SlashInput('/MOD').matches(['model', 'reasoning']), ['model']);
    expect(SlashInput('/').matches(['reasoning']), ['reasoning']);
    expect(SlashInput('/NEW\n').command, 'new');
    expect(SlashInput('/pLaN  \n第一行\n第二行').argument, '第一行\n第二行');
    expect(SlashInput('/archive 内容').error('archive', ['archive']), isNotNull);
    expect(SlashInput('/archive').error('archive', []), isNotNull);
  });

  late Workbench w;
  late Fixture io;
  late ProviderContainer store;
  Future<void> setup({Fixture? fixture}) async {
    io = fixture ?? Fixture();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
    addTearDown(() async {
      store.dispose();
      await io.events.close();
      if (io is SideFixture) await (io as SideFixture).ledger.events.close();
    });
  }

  void commandWidget(String title, WidgetTesterCallback body) {
    testWidgets(title, (t) async {
      try {
        await body(t);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      }
    });
  }

  Future<void> mount(WidgetTester t, {bool large = false}) async {
    t.view.physicalSize = const Size(360, 740);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    if (large) {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    }
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> open(WidgetTester t, String op) async {
    await w.edit('/$op');
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('打开指令'));
  }

  for (final mode in ['send', 'queue', 'steer']) {
    test('$mode cannot transmit a reserved command or attached file', () async {
      await setup(fixture: SideFixture());
      await w.attachReference(w.view!, 'lib', true);
      io.active = mode != 'send';
      await w.refresh();
      for (final cmd in ['/', ...slashLabels.keys.map((name) => '/$name')]) {
        await w.edit(cmd);
        expect(w.canSubmit, isFalse);
        expect(await w.act(w.view!, mode), isFalse);
      }
      expect(w.files, hasLength(1));
      expect(io.writes, isEmpty);
    });
    test(
      'side $mode protects both child kinds, even if invoked directly',
      () async {
        final side = SideFixture()..live = mode != 'send';
        await setup(fixture: side);
        final space = SideSpace(w), listing = await space.directory();
        for (final id in [SideFixture.saved, SideFixture.temporary]) {
          final reader = SideReader(space, listing.find(id)!);
          await reader.refresh();
          for (final cmd in ['/', '/delete', '/reasoning arg', '/MoDel']) {
            await reader.edit(cmd);
            await expectLater(reader.act(reader.view!, mode), throwsStateError);
            expect(reader.draft, cmd);
          }
        }
        expect(io.writes, isEmpty);
      },
    );
  }
  commandWidget(
    'unsupported command and misplaced arguments keep draft at 200%',
    (t) async {
      await setup();
      await mount(t, large: true);
      for (final cmd in ['/delete 参数', '/side', '/goal 目标']) {
        await w.edit(cmd);
        await t.pumpAndSettle();
        expect(find.textContaining('输入已保留'), findsOneWidget);
        expect(find.byTooltip('发送'), findsNothing);
        expect(
          t
              .widget<IconButton>(
                find.byWidgetPredicate(
                  (v) => v is IconButton && v.tooltip == '打开指令',
                ),
              )
              .onPressed,
          isNull,
        );
        expect(w.draft, cmd);
        expect(t.takeException(), isNull);
      }
      expect(io.writes, isEmpty);
    },
  );
  commandWidget(
    'localized selection opens rename, cancel retains command, confirm sends title only',
    (t) async {
      await setup();
      await w.open(w.chats[1]);
      await mount(t);
      await w.edit('/重命');
      await t.pumpAndSettle();
      await tap(t, find.text('/rename · 重命名'));
      await tap(t, find.text('取消'));
      expect(w.draft, '/重命');
      await open(t, 'ReNaMe');
      await t.enterText(find.byType(TextFormField), '输入框操作');
      await t.pumpAndSettle();
      await tap(t, find.text('保存'));
      expect(io.bodies.single, {'title': '输入框操作'});
      expect(io.writes.single, contains('/$second/rename'));
      expect(w.draft, isEmpty);
      expect(w.selected?.title, '输入框操作');
    },
  );
  for (final change in [
    'switch',
    'cycle',
    'edit',
    'account',
    'running',
    'scope',
  ]) {
    commandWidget('delete refuses stale confirmation after $change', (t) async {
      await setup();
      await mount(t);
      await open(t, 'delete');
      expect(find.text('永久删除对话？'), findsOneWidget);
      switch (change) {
        case 'switch':
          await w.open(w.chats[1]);
          await w.edit('另一条草稿');
        case 'cycle':
          await w.open(w.chats[1]);
          await w.open(w.chats.first);
        case 'edit':
          await w.edit('新内容');
        case 'account':
          io.account = 'f' * 64;
        case 'running':
          io.active = true;
        case 'scope':
          io.scopeChanged = true;
      }
      await t.pumpAndSettle();
      await tap(t, find.text('永久删除'));
      expect(io.writes, isEmpty);
      expect(
        w.draft,
        change == 'switch'
            ? '另一条草稿'
            : change == 'edit'
            ? '新内容'
            : '/delete',
      );
    });
  }
  for (final op in ['archive', 'delete']) {
    commandWidget(
      '$op confirms once, clears only original command and returns to list',
      (t) async {
        await setup();
        await w.open(w.chats[1]);
        await w.edit('原有草稿');
        await w.open(w.chats.first);
        await mount(t);
        await open(t, op);
        await tap(t, find.text('取消'));
        expect(w.draft, '/$op');
        expect(io.writes, isEmpty);
        await open(t, op);
        await tap(t, find.text(op == 'archive' ? '归档' : '永久删除'));
        expect(io.writes.single, contains('/$first/$op'));
        expect(w.selected, isNull);
        await w.open(w.chats[1]);
        expect(w.draft, '原有草稿');
      },
    );
  }
  commandWidget('unknown archive receipt can only be acknowledged', (t) async {
    await setup();
    await mount(t);
    await open(t, 'archive');
    io.lose = true;
    await tap(t, find.text('归档'));
    expect(w.draft, '/archive');
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    io.lose = false;
    await open(t, 'archive');
    await tap(t, find.text('已核对'));
    expect(io.writes, hasLength(1));
    expect(
      io.vault.keys.where((k) => k.startsWith('session-action:')),
      isEmpty,
    );
  });
  for (final op in ['new', 'fork']) {
    commandWidget('$op opens new target with existing target draft untouched', (
      t,
    ) async {
      await setup();
      io.messages.add({
        'key': '${'c' * 24}-0',
        'turnId': 'turn',
        'version': io.version,
        'role': 'assistant',
        'forkable': true,
        'text': '分支起点',
      });
      await w.open(w.chats[1]);
      await w.edit('目标原草稿');
      await w.open(w.chats.first);
      await mount(t);
      await open(t, op);
      if (op == 'new') await tap(t, find.text('独立对话'));
      if (op == 'fork') await tap(t, find.widgetWithText(ListTile, '分支起点'));
      expect(io.writes, isEmpty);
      await tap(t, find.text(op == 'new' ? '创建' : '确认'));
      expect(w.selected?.id, second);
      expect(w.draft, '目标原草稿');
      expect(io.writes, hasLength(1));
      await w.open(w.chats.first);
      expect(w.draft, isEmpty);
    });
  }
  commandWidget('new refuses changed editor after selecting project', (
    t,
  ) async {
    await setup();
    await mount(t);
    await open(t, 'new');
    await tap(t, find.text('独立对话'));
    await w.edit('新输入');
    await tap(t, find.text('创建'));
    expect(io.writes, isEmpty);
    expect(w.draft, '新输入');
  });
  commandWidget(
    'DeepSeek supports native rename and rejects permanent delete',
    (t) async {
      final deep = DeepSessionFixture()..deepSample();
      await setup(fixture: deep);
      await w.choose(w.api.entries.last);
      await w.open(w.chats[1]);
      await mount(t);
      final names = ComposerControls(w).commands.keys;
      expect(names, containsAll(['archive', 'rename', 'fork']));
      expect(names, isNot(contains('delete')));
      await open(t, 'rename');
      await t.enterText(find.byType(TextFormField), '新标题');
      await t.pumpAndSettle();
      await tap(t, find.text('保存'));
      expect(io.bodies.single['sessionId'], DeepSessionFixture.other);
      expect(io.bodies.single['title'], '新标题');
      expect(w.draft, isEmpty);
    },
  );
  for (final op in ['model', 'reasoning']) {
    commandWidget('side $op keeps cancelled input and updates only child', (
      t,
    ) async {
      final side = SideFixture();
      await setup(fixture: side);
      await mount(t);
      await open(t, 'side');
      await tap(t, find.text('对比两种缓存策略'));
      await w.edit('主聊输入');
      final input = find.byType(TextField).last;
      await t.enterText(input, '/delete');
      await t.pumpAndSettle();
      expect(find.byTooltip('发送到侧聊'), findsNothing);
      expect(find.textContaining('输入已保留'), findsOneWidget);
      await t.enterText(input, '/$op');
      await t.pumpAndSettle();
      await tap(t, find.byTooltip('打开侧聊指令'));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(t.widget<TextField>(input).controller!.text, '/$op');
      await tap(t, find.text('/$op · ${slashLabels[op]}'));
      if (op == 'model') {
        await tap(t, find.widgetWithText(ListTile, 'GPT-5').last);
      }
      await tap(t, find.text('low'));
      expect(io.writes, isEmpty);
      await tap(t, find.text('应用'));
      expect(side.effort, 'low');
      expect(io.bodies.single['action'], 'model-choice');
      expect(io.bodies.single['id'], SideFixture.saved);
      expect(w.draft, '主聊输入');
      expect(t.widget<TextField>(input).controller!.text, isEmpty);
      await t.pumpWidget(const SizedBox());
    });
  }
}
