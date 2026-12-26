import 'package:code_assistant/main.dart';
import 'package:code_assistant/message_search.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/passive_scope.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/search_controls.dart';
import 'package:code_assistant/search_mark.dart';
import 'package:code_assistant/session_window.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'reply_fixture.dart';
import 'side_fixture.dart';
import 'side_reply_fixture.dart';
import 'window_media_fixture.dart';

Future<void> tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  test('cycling keeps only the coordinates of the original bookmark', () {
    final hits = findMessages([
      {'key': 'a', 'text': 'here'},
      {'key': 'b', 'text': 'here'},
    ], 'here');
    const before = ReadingPosition('before', 'v2', 34, term: 'sensitive');
    final mark = SearchCursor.at(hits, 0, origin: before).move(1, [
      {'key': 'a', 'text': 'here'},
    ])!;
    expect(mark.origin?.term, isEmpty);
    expect(mark.origin?.encoded, before.encoded);
    expect(mark.encoded, '["a","",0.0]');
  });

  group('search in the main conversation', () {
    late ReplyFixture io;
    late Workbench w;
    late ProviderContainer store;
    setUp(() async {
      io = ReplyFixture()..sample();
      io.messages.insertAll(0, [
        for (int i = 0; i < 80; i++)
          {'key': 'm$i', 'role': 'user', 'text': '案例 $i 结束', 'version': '1'},
      ]);
      store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('不要改动');
    });
    tearDown(() async {
      expect(io.writes, isEmpty);
      store.dispose();
      await io.events.close();
    });
    Future<void> start(WidgetTester t, {bool fromMiddle = false}) async {
      if (fromMiddle) {
        w.locate(w.generation, ReadingPosition.at(w.messages[45], 19));
      }
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.byTooltip('搜索对话内容'));
    }

    final input = find.byType(TextField).last;
    Finder preview(String text) => find.descendant(
      of: find.byType(ListTile),
      matching: find.text(text, findRichText: true),
    );
    final result = preview('案例 3 结束');
    testWidgets(
      'a new query waits 120 ms and removes old actions immediately',
      (t) async {
        await start(t);
        await t.enterText(input, '案例 3 结束');
        await t.pump(const Duration(milliseconds: 119));
        expect(result, findsNothing);
        expect(find.text('已加载内容中没有匹配项'), findsNothing);
        await t.pump(const Duration(milliseconds: 1));
        expect(result, findsOneWidget);
        final stale = t
            .widget<ListTile>(
              find.ancestor(of: result, matching: find.byType(ListTile)),
            )
            .onTap!;
        await t.enterText(input, '案例 4 结束');
        await t.pump(const Duration(milliseconds: 90));
        await t.enterText(input, '案例 5 结束');
        await t.pump(const Duration(milliseconds: 75));
        expect(result, findsNothing);
        await t.pumpAndSettle();
        stale();
        await t.pumpAndSettle();
        expect(preview('案例 5 结束'), findsOneWidget);
        expect(w.location, isNull);
        expect(w.draft, '不要改动');
      },
    );
    testWidgets(
      'preview cycles without opening or overwriting the origin at 200 percent',
      (t) async {
        t.view.physicalSize = const Size(320, 760);
        t.view.devicePixelRatio = 1;
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await start(t, fromMiddle: true);
        final before = w.location?.encoded;
        expect(find.text('0 / 0'), findsOneWidget);
        await t.enterText(input, '案例');
        await t.pumpAndSettle();
        expect(find.text('1 / 80'), findsOneWidget);
        await t.tap(find.text('上一条'));
        await t.pumpAndSettle();
        expect(find.text('80 / 80'), findsOneWidget);
        expect(preview('案例 0 结束').hitTestable(), findsOneWidget);
        await t.tap(find.text('下一条'));
        await t.pumpAndSettle();
        expect(find.text('1 / 80'), findsOneWidget);
        expect(preview('案例 79 结束').hitTestable(), findsOneWidget);
        expect(w.location?.encoded, before);
        await tap(t, find.text('清空'));
        expect(find.text('0 / 0'), findsOneWidget);
        await tap(t, find.text('返回查找前的位置'));
        expect(w.location?.encoded, before);
        expect(w.draft, '不要改动');
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'stale result offers an explicit new search without auto-navigation',
      (t) async {
        await start(t);
        await t.enterText(input, '案例 3 结束');
        await t.pumpAndSettle();
        w.messages[3]['version'] = '2';
        await tap(t, result);
        expect(find.text('搜索结果已变化'), findsOneWidget);
        await tap(t, find.text('重新搜索'));
        expect(w.location, isNull);
        expect(result, findsOneWidget);
        await tap(t, result);
        expect(w.location?.key, 'm3');
        expect(w.location?.version, '2');
      },
    );

    testWidgets('submitting on the keyboard searches immediately', (t) async {
      await start(t);
      await t.enterText(input, '案例 3 结束');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pump();
      expect(result, findsOneWidget);
      await t.pumpAndSettle();
      await tap(t, result);
      expect(find.text('1 / 1'), findsOneWidget);
      expect(find.byTooltip('上一条匹配'), findsNothing);
      expect(find.byTooltip('下一条匹配'), findsNothing);
      await tap(t, find.byTooltip('结束查找'));
      expect(w.location?.key, 'm3');
      expect(w.location?.term, isEmpty);
      expect(find.byType(SearchMark), findsNothing);
    });
    for (final action in ['clear', 'pop', 'switch']) {
      testWidgets('pending search stops on $action', (t) async {
        await start(t);
        await t.enterText(input, '案例 3 结束');
        await t.pump();
        switch (action) {
          case 'clear':
            await t.tap(find.byTooltip('清空搜索'));
          case 'pop':
            await t.binding.handlePopRoute();
          case 'switch':
            await w.open(w.chats[1]);
        }
        await t.pumpAndSettle();
        expect(result, findsNothing);
        expect(w.location, isNull);
        expect(t.takeException(), isNull);
        await w.disconnect();
      });
    }
    for (final change in ['text', 'version', 'duplicate']) {
      testWidgets('initial result rejects changed $change', (t) async {
        await start(t);
        await t.enterText(input, '案例 3 结束');
        await t.pumpAndSettle();
        final stale = t
            .widget<ListTile>(
              find.ancestor(of: result, matching: find.byType(ListTile)),
            )
            .onTap!;
        switch (change) {
          case 'text':
            w.messages[3]['text'] = '已被撤回';
          case 'version':
            w.messages[3]['version'] = '2';
          case 'duplicate':
            w.messages = [
              ...w.messages,
              {...w.messages[3]},
            ];
        }
        stale();
        await t.pumpAndSettle();
        expect(find.text('消息已变化，请重新搜索'), findsOneWidget);
        expect(w.location, isNull);
        expect(find.byType(MessageSearch), findsOneWidget);
      });
    }
    for (final from in ['scroll', 'tail', 'changed']) {
      testWidgets('return after cycling from $from', (t) async {
        await start(t, fromMiddle: from != 'tail');
        final mark = w.location;
        await t.enterText(input, '案例 3');
        await t.pumpAndSettle();
        await tap(t, find.text('案例 39 结束', findRichText: true));
        await tap(t, find.byTooltip('下一条匹配'));
        expect(w.location?.key, 'm38');
        if (from == 'changed') w.messages[45]['version'] = '2';
        await tap(t, find.byTooltip('返回查找前的位置'));
        if (from == 'changed') {
          expect(find.text('原阅读位置已变化，已保留当前位置。'), findsOneWidget);
          expect(w.location?.key, 'm38');
        } else {
          expect(w.location?.encoded, mark?.encoded);
          expect(find.byType(SearchMark), findsNothing);
          expect(find.byTooltip('结束查找'), findsNothing);
          expect(io.vault['reading:${w.draftKey}'], mark?.encoded);
          if (from == 'scroll') {
            expect(find.text('案例 45 结束').hitTestable(), findsOneWidget);
          }
          if (from == 'tail') expect(find.byTooltip('回到底部'), findsNothing);
        }
        expect(w.draft, '不要改动');
      });
    }
  });

  for (final mode in ['saved', 'temporary', 'window', 'offline']) {
    testWidgets(
      'return restores a scrolled $mode reader without changing main',
      (t) async {
        final side = SideReplyFixture()
          ..firstPart = [
            for (int i = 0; i < 40; i++) '侧聊记录 $i',
            '**唯一结果**',
          ].join('\n\n');
        final io = switch (mode) {
          'window' =>
            WindowMediaFixture()
              ..sample()
              ..long = true,
          'offline' => ReplyFixture()..sample(),
          _ => side,
        };
        if (mode == 'offline') io.messages.last['text'] = side.firstPart;
        final w = Workbench(io);
        await w.connect(machine);
        await w.edit('原草稿');
        final key = w.draftKey;
        final host = w.host;
        late Widget home;
        if (mode == 'window') {
          home = SessionWindow(WindowReader(w, w.chats[1]), () {});
        } else if (mode == 'offline') {
          await OfflineCapture(w).capture(history: false, progress: (_) {});
          await w.disconnect();
          io.calls.clear();
          home = OfflinePage(w, host, null, w.connection);
        } else {
          final scope = SideSpace(w);
          final id = mode == 'saved'
              ? SideFixture.saved
              : SideFixture.temporary;
          home = SideConversation(
            SideReader(scope, (await scope.directory()).find(id)!),
          );
        }
        await t.pumpWidget(MaterialApp(home: home));
        await t.pumpAndSettle();
        if (mode == 'offline') await tap(t, find.text('修复分支切换时的闪烁'));
        final scroll = find.byType(CustomScrollView).first;
        await t.drag(scroll, Offset(0, mode == 'offline' ? -350 : 350));
        await t.pumpAndSettle();
        double offset() =>
            t.widget<CustomScrollView>(scroll).controller!.offset;
        final start = offset();
        final visible = t
            .widgetList<SelectableText>(
              find.byType(SelectableText).hitTestable(),
            )
            .map((e) => e.data ?? e.textSpan?.toPlainText())
            .toList();
        expect(visible, isNotEmpty);
        final title = switch (mode) {
          'window' => '搜索窗口内容',
          'offline' => '查找离线内容',
          _ => '搜索侧聊内容',
        };
        if (title == '搜索侧聊内容') {
          await tap(t, find.text('侧聊操作'));
          await tap(t, find.text(title));
        } else {
          await tap(t, find.byTooltip(title));
        }
        await t.enterText(
          find.byType(TextField).last,
          mode == 'window' ? '案例 12' : '唯一结果',
        );
        await t.pumpAndSettle();
        await tap(t, find.text(mode == 'window' ? '我' : '回复'));
        expect(find.text('1 / 1'), findsOneWidget);
        await tap(t, find.byTooltip('返回查找前的位置'));
        expect(find.byType(SearchMark), findsNothing);
        expect(find.byTooltip('结束查找'), findsNothing);
        if (mode == 'window' || mode == 'offline') {
          expect(offset(), closeTo(start, 2));
        }
        final after = t
            .widgetList<SelectableText>(
              find.byType(SelectableText).hitTestable(),
            )
            .map((e) => e.data ?? e.textSpan?.toPlainText())
            .toList();
        expect(after, visible);
        expect(w.location, isNull);
        expect(await io.read('draft:$key'), '原草稿');
        if (mode == 'offline') expect(io.calls, isEmpty);
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
        w.dispose();
        await io.events.close();
        if (io != side) await side.events.close();
        await side.ledger.events.close();
      },
    );
  }
}
