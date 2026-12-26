import 'package:code_assistant/passive_scope.dart';
import 'package:code_assistant/session_window.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'window_fixture.dart';
import 'side_fixture.dart';
import 'side_reply_fixture.dart';
import 'package:code_assistant/search_controls.dart';
import 'package:code_assistant/search_mark.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'reply_fixture.dart';

void main() {
  final rows = [
    for (int i = 1; i <= 3; i++)
      <String, dynamic>{
        'key': 'k$i',
        'version': 'v$i',
        'role': 'user',
        'text': 'Atlas $i',
      },
  ];
  final cursor = SearchCursor.at(findMessages(rows, 'atlas'), 0);
  test(
    'navigation uses original order with wraparound and stores only bookmark',
    () {
      expect(cursor.index, 0);
      expect(cursor.key, 'k3');
      final latest = [
        ...rows,
        {'key': 'extra', 'text': 'atlas'},
      ];
      expect(cursor.move(-1, latest)?.key, 'k1');
      expect(cursor.move(1, latest)?.key, 'k2');
      expect(cursor.move(-1, latest)?.move(1, latest)?.key, 'k3');
      expect(cursor.encoded, '["k3","v3",0.0]');
      expect(ReadingPosition.parse(cursor.encoded)?.term, isEmpty);
    },
  );
  for (final change in ['missing', 'duplicate', 'version', 'edited']) {
    test('reject $change target', () {
      final data = rows.map((r) => {...r}).toList();
      switch (change) {
        case 'missing':
          data.removeAt(1);
        case 'duplicate':
          data.add({...rows[1]});
        case 'version':
          data[1]['version'] = 'v9';
        case 'edited':
          data[1]['text'] = 'changed';
      }
      expect(cursor.move(1, data), isNull);
    });
  }
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets('stale buttons and stale result are inert at 200 percent', (
    t,
  ) async {
    t.view.physicalSize = const Size(320, 600);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    int actions = 0;
    Widget home(ReadingPosition? mark) => MaterialApp(
      home: Scaffold(
        body: SearchControls(
          mark,
          messages: () => [],
          onMove: (_) => actions++,
          onClose: () => actions++,
        ),
      ),
    );
    await t.pumpWidget(home(cursor));
    await tap(t, find.byTooltip('下一条匹配'));
    expect(find.text('匹配的消息已变化，请重新搜索。'), findsOneWidget);
    final old = t.widget<IconButton>(find.byType(IconButton).last).onPressed!;
    await t.pumpWidget(home(null));
    old();
    expect(actions, 0);
    expect(t.takeException(), isNull);
  });
  for (final offline in [false, true]) {
    testWidgets('search and cycle without replay offline $offline', (t) async {
      final io = ReplyFixture()..sample();
      io.messages.first['text'] = 'Atlas 早期';
      io.messages.last['text'] = 'Atlas 晚期';
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      final host = Uri.parse(machine).host;
      await w.connect(machine);
      await w.edit('保存这句话');
      final key = w.draftKey;
      if (offline) {
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.disconnect();
      }
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: offline
              ? MaterialApp(home: OfflinePage(w, host, null, w.connection))
              : const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      if (offline) {
        await tap(t, find.text('修复分支切换时的闪烁'));
        await tap(t, find.byTooltip('查找离线内容'));
      } else {
        await tap(t, find.byTooltip('搜索对话内容'));
      }
      await t.enterText(find.byType(TextField).last, 'atlas');
      await t.pumpAndSettle();
      await tap(t, find.text('Atlas 晚期', findRichText: true));
      final before = io.calls.length;
      for (final (control, count, label) in [
        ('上一条匹配', '2 / 2', 'Atlas 早期'),
        ('上一条匹配', '1 / 2', 'Atlas 晚期'),
        ('下一条匹配', '2 / 2', 'Atlas 早期'),
      ]) {
        await tap(t, find.byTooltip(control));
        expect(find.text(count), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(SearchMark),
            matching: find.text(label, findRichText: true),
          ),
          findsOneWidget,
        );
        expect(
          t.renderObject<SearchPaint>(find.byType(SearchMark)).highlights,
          isNotEmpty,
        );
      }
      await tap(t, find.byTooltip('结束查找'));
      expect(find.byType(SearchMark), findsNothing);
      expect(find.byTooltip('上一条匹配'), findsNothing);
      expect(io.calls.length, before);
      expect(io.writes, isEmpty);
      expect(await io.read('draft:$key'), '保存这句话');
      expect(io.vault['reading:$key'], isNot(contains('atlas')));
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
      store.dispose();
      await io.events.close();
    });
  }

  for (final mode in ['window', 'saved', 'temporary']) {
    testWidgets('separate result cursor and unchanged main chat in $mode', (
      t,
    ) async {
      final side = SideReplyFixture();
      final io = mode == 'window' ? WindowFixture() : side;
      final w = Workbench(io);
      await w.connect(machine);
      await w.edit('主聊保留');
      final root = w.view;
      late Widget home;
      if (mode == 'window') {
        home = SessionWindow(WindowReader(w, w.chats[1]), () {});
      } else {
        final scope = SideSpace(w);
        final id = mode == 'saved' ? SideFixture.saved : SideFixture.temporary;
        home = SideConversation(
          SideReader(scope, (await scope.directory()).find(id)!),
        );
      }
      await t.pumpWidget(MaterialApp(home: home));
      await t.pumpAndSettle();
      if (mode == 'window') {
        await tap(t, find.byTooltip('搜索窗口内容'));
      } else {
        await tap(t, find.text('侧聊操作'));
        await tap(t, find.text('搜索侧聊内容'));
      }
      await t.enterText(
        find.byType(TextField).last,
        mode == 'window' ? '保存' : '内存',
      );
      await t.pumpAndSettle();
      await tap(t, find.text('回复'));
      expect(find.text('1 / 2'), findsOneWidget);
      await tap(t, find.byTooltip('下一条匹配'));
      expect(find.text('2 / 2'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SearchMark),
          matching: find.text(
            mode == 'window' ? '草稿应该什么时候保存？' : '缓存放在内存还是磁盘里更合适？',
          ),
        ),
        findsOneWidget,
      );
      await tap(t, find.byTooltip('结束查找'));
      expect(find.byType(SearchMark), findsNothing);
      expect(w.view, same(root));
      expect(w.location, isNull);
      expect(w.draft, '主聊保留');
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
      w.dispose();
      await io.events.close();
      if (mode == 'window') await side.events.close();
      await side.ledger.events.close();
    });
  }
}
