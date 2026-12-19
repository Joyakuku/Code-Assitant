import 'package:code_assistant/search_mark.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/message_search.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

void main() {
  test(
    'literal search highlights Unicode, tool and attachment names newest first',
    () {
      final hits = findMessages([
        {'key': 'a', 'role': 'user', 'text': '🌏${'a' * 39}DART.*'},
        {'key': 'b', 'role': 'process', 'title': '运行 dart.*'},
        {
          'key': 'c',
          'attachments': [
            {'name': 'dart.*.txt'},
          ],
        },
        {'key': 'd', 'text': 'dart app'},
      ], 'dart.*');
      expect(hits.map((h) => h.position.key), ['c', 'b', 'a']);
      expect(hits.last.preview.startsWith('🌏'), isTrue);
      expect(
        hits.last.preview.substring(hits.last.start, hits.last.end),
        'DART.*',
      );
      expect(
        findMessages([
          {'key': 'a', 'text': 'hello'},
        ], '  '),
        isEmpty,
      );
    },
  );
  test('corrupt position cannot become a navigation target', () {
    for (final bad in [
      'malformed',
      '["x","y",-1]',
      '["x","y",1e99]',
      '["","",0]',
      '[1,2,3]',
    ]) {
      expect(ReadingPosition.parse(bad), isNull);
    }
  });
  late Fixture io;
  late ProviderContainer store;
  late Workbench w;
  setUp(() async {
    io = Fixture();
    io.messages.insertAll(0, [
      for (int i = 0; i < 1001; i++)
        {'key': 'm$i', 'role': 'user', 'text': '测试记录第$i条', 'version': 'v1'},
    ]);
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
  Future<void> mount(WidgetTester t) async {
    t.view.physicalSize = const Size(360, 780);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.tap(f);
    await t.pumpAndSettle();
  }

  test(
    'location is bound to the current identity, ticket and body version',
    () async {
      final ticket = w.generation;
      final mark = ReadingPosition.at(w.messages[320], 4);
      expect(w.locate(ticket, mark), isTrue);
      expect(io.vault['reading:${w.draftKey}'], isNot(contains('测试记录')));
      await w.open(w.chats[1]);
      expect(w.location, isNull);
      expect(w.locate(ticket, mark), isFalse);
      await w.open(w.chats.first);
      expect(w.location?.key, 'm320');
      io.messages[320]['version'] = 'v2';
      await w.refresh();
      expect(w.locate(w.generation, mark), isFalse);
      io.account = 'c' * 64;
      await w.reconnect();
      expect(w.location, isNull);
      expect(io.writes, isEmpty);
    },
  );
  testWidgets('toolbar opens search directly without changing the draft', (
    t,
  ) async {
    await mount(t);
    final input = find.byType(TextField).last;
    await t.enterText(input, '未发送的内容');
    await t.pumpAndSettle();
    expect(find.byTooltip('更多操作'), findsNothing);
    await tap(t, find.byTooltip('搜索对话内容'));
    expect(find.byType(MessageSearch), findsOneWidget);
    await t.enterText(find.byType(TextField).last, '第423条');
    await t.pumpAndSettle();
    await t.pageBack();
    await t.pumpAndSettle();
    expect(t.widget<TextField>(input).controller!.text, '未发送的内容');
    expect(w.draft, '未发送的内容');
    expect(io.writes, isEmpty);
    await w.disconnect();
  });

  testWidgets(
    'find a distant result, reconnect at it, clear bookmark at bottom',
    (t) async {
      await mount(t);
      await tap(t, find.byTooltip('搜索对话内容'));
      await t.enterText(find.byType(TextField).last, '第423条');
      await t.pumpAndSettle();
      await tap(t, find.text('测试记录第423条', findRichText: true));
      expect(find.text('测试记录第423条').hitTestable(), findsOneWidget);
      expect(w.location?.key, 'm423');
      expect(
        t.renderObject<SearchPaint>(find.byType(SearchMark)).highlights,
        isNotEmpty,
      );
      expect(io.vault['reading:${w.draftKey}'], isNot(contains('第423条')));
      await w.reconnect();
      await t.pumpAndSettle();
      expect(find.text('测试记录第423条').hitTestable(), findsOneWidget);
      expect(find.byType(SearchMark), findsNothing);
      await tap(t, find.byTooltip('回到底部'));
      expect(w.location, isNull);
      expect(find.byTooltip('回到底部'), findsNothing);
      expect(io.writes, isEmpty);
      expect(t.takeException(), isNull);
      await w.disconnect();
    },
  );
  testWidgets(
    'a drag saves the first visible message with its intra-row offset',
    (t) async {
      await mount(t);
      await t.drag(find.byType(CustomScrollView).first, const Offset(0, 360));
      await t.pumpAndSettle();
      final mark = w.location!;
      final item = w.messages.singleWhere(mark.matches);
      final target = find.text(item['text']);
      final before = t.getTopLeft(target).dy;
      await w.open(w.chats[1]);
      await t.pumpAndSettle();
      await w.open(w.chats.first);
      await t.pumpAndSettle();
      expect(t.getTopLeft(target).dy, closeTo(before, 1));
      expect(t.takeException(), isNull);
      await w.disconnect();
    },
  );
  testWidgets(
    'explicitly load older content then navigate without starting a task',
    (t) async {
      await mount(t);
      await tap(t, find.byTooltip('搜索对话内容'));
      await t.enterText(find.byType(TextField).last, '较早');
      await t.pumpAndSettle();
      expect(find.text('已加载内容中没有匹配项'), findsOneWidget);
      await tap(t, find.text('加载更早的消息并搜索'));
      await tap(t, find.text('较早的消息', findRichText: true));
      expect(find.text('较早的消息').hitTestable(), findsOneWidget);
      expect(io.writes, isEmpty);
    },
  );
}
