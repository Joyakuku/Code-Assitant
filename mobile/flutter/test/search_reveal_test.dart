import 'package:code_assistant/main.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/passive_scope.dart';
import 'package:code_assistant/search_mark.dart';
import 'package:code_assistant/session_window.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'reply_fixture.dart';
import 'side_fixture.dart';
import 'side_reply_fixture.dart';
import 'window_fixture.dart';

String longAnswer({bool last = false}) =>
    '${'记录 🌙\n\n' * 32}**定位标记**\n\n${last ? '' : '后续文字\n\n' * 18}';

class _Window extends WindowFixture {
  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    if (path.contains(second) && path.contains('mode=recent')) {
      rows(data['rows']).last['text'] = longAnswer();
    }
    return data;
  }
}

void checkHit(WidgetTester t) {
  final box = t.renderObject<SearchPaint>(find.byType(SearchMark));
  final viewport = RenderAbstractViewport.of(box);
  final rect = MatrixUtils.transformRect(
    box.getTransformTo(viewport),
    box.highlights.first,
  );
  expect(box.highlights.first.top, greaterThan(viewport.paintBounds.height));
  expect(rect.top, greaterThanOrEqualTo(-1));
  expect(rect.bottom, lessThanOrEqualTo(viewport.paintBounds.height + 1));
}

Future<void> tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  for (final mode in ['window', 'saved', 'temporary']) {
    testWidgets('long search in $mode leaves the main bookmark unchanged', (
      t,
    ) async {
      final side = SideReplyFixture()..firstPart = longAnswer();
      final io = mode == 'window' ? _Window() : side;
      final w = Workbench(io);
      await w.connect(machine);
      late Widget home;
      if (mode == 'window') {
        home = SessionWindow(WindowReader(w, w.chats[1]), () {});
      } else {
        final space = SideSpace(w);
        final id = mode == 'saved' ? SideFixture.saved : SideFixture.temporary;
        home = SideConversation(
          SideReader(space, (await space.directory()).find(id)!),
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
      await t.enterText(find.byType(TextField).last, '定位标记');
      await t.pumpAndSettle();
      await tap(t, find.text('回复'));
      checkHit(t);
      expect(w.location, isNull);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
      w.dispose();
      await io.events.close();
      if (mode == 'window') await side.events.close();
      await side.ledger.events.close();
    });
  }
  for (final offline in [true, false]) {
    for (final last in [true, false]) {
      testWidgets('hit inside a long reply, offline $offline at end $last', (
        t,
      ) async {
        t.view.physicalSize = const Size(400, 800);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        t.platformDispatcher.textScaleFactorTestValue = last ? 1 : 1.55;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final io = ReplyFixture()..sample();
        io.messages.first['text'] = '定位标记 早期';
        io.messages.last['text'] = longAnswer(last: last);
        final store = ProviderContainer(
          overrides: [transportProvider.overrideWithValue(io)],
        );
        final w = store.read(workbenchProvider);
        await w.connect(machine);
        final key = w.draftKey, host = w.host;
        await w.edit('草稿不能变化');
        if (offline) {
          await OfflineCapture(w).capture(history: false, progress: (_) {});
          await w.disconnect();
          io.calls.clear();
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
        final title = find.text('修复分支切换时的闪烁');
        if (offline) {
          await tap(t, title);
          await tap(t, find.byTooltip('查找离线内容'));
        } else {
          await tap(t, find.byTooltip('搜索对话内容'));
        }
        await t.enterText(find.byType(TextField).last, '定位标记');
        await t.pumpAndSettle();
        await tap(t, find.text('回复'));
        checkHit(t);
        await tap(t, find.byTooltip('上一条匹配'));
        await tap(t, find.byTooltip('下一条匹配'));
        checkHit(t);
        await tap(t, find.byTooltip('结束查找'));
        final line = find.text('定位标记', findRichText: true);
        expect(find.byType(SearchMark), findsNothing);
        final before = t.getTopLeft(line).dy;
        await t.dragFrom(const Offset(160, 280), const Offset(0, 125));
        await t.pumpAndSettle();
        final y = t.getTopLeft(line).dy;
        expect(y, greaterThan(before + 60));
        if (offline) {
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          await tap(t, title);
          expect(t.getTopLeft(line).dy, closeTo(y, 2));
          expect(find.byType(SearchMark), findsNothing);
          await tap(t, find.byTooltip('回到副本开头'));
          expect(find.text('本机副本 · 只读').hitTestable(), findsOneWidget);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          await tap(t, title);
          expect(find.byTooltip('回到副本开头'), findsNothing);
          expect(io.calls, isEmpty);
          expect(io.vault['reading:$key'], isNull);
        } else {
          expect(w.location?.offset, greaterThan(0));
          expect(io.vault['reading:$key'], isNot(contains('定位标记')));
        }
        expect(await io.read('draft:$key'), '草稿不能变化');
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
        store.dispose();
        await io.events.close();
      });
    }
  }

  for (final mode in [
    'cancel',
    'drag',
    'covered',
    'missing',
    'visible',
    'recycled',
  ]) {
    testWidgets('one-shot search reveal $mode', (t) async {
      final reveal = SearchReveal();
      final controller = ScrollController();
      addTearDown(controller.dispose);
      bool current = true;
      reveal.schedule(() => current);
      Widget view(bool present) => MaterialApp(
        home: Scaffold(
          body: ListView(
            controller: controller,
            children: [
              if (present)
                SearchMark(
                  mode == 'missing' ? 'other' : 'target',
                  const {},
                  key: reveal.key,
                  child: Column(
                    children: [
                      if (mode != 'visible') const SizedBox(height: 1500),
                      const SelectableText('target'),
                      const SizedBox(height: 800),
                    ],
                  ),
                )
              else
                const SizedBox(height: 2300),
            ],
          ),
        ),
      );
      await t.pumpWidget(view(true));
      if (mode == 'cancel') current = false;
      if (mode == 'drag') reveal.cancel();
      if (mode == 'covered') {
        Navigator.of(
          t.element(find.byType(SearchMark)),
        ).push(MaterialPageRoute(builder: (_) => const SizedBox()));
      }
      await t.pumpAndSettle();
      if (mode == 'recycled') {
        expect(controller.offset, greaterThan(800));
        controller.jumpTo(0);
        await t.pumpWidget(view(false));
        await t.pumpWidget(view(true));
        await t.pumpAndSettle();
      }
      expect(controller.offset, 0);
    });
  }
}
