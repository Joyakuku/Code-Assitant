import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/follow_physics.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/paragraph_playback.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'side_fixture.dart';
import 'fixture.dart';

const tick = Duration(milliseconds: 16);
const initial = '阅读标记';
Json reply(String text, {bool completed = false}) => {
  'key': 'tail',
  'turnId': 't',
  'role': 'assistant',
  'turnStatus': completed ? 'completed' : 'inProgress',
  'text': text,
};

void main() {
  test('only sealed nonblank blocks count towards a faster fade', () {
    const stream = '首段\n\n\n次段\n\n~~~dart\n\ncode\n\n';
    final c = ParagraphCursor(0)
      ..advance(stream, complete: false, animate: true);
    expect(c.catchingUp(stream, complete: false), isFalse);
    expect(c.catchingUp('$stream~~~\n', complete: false), isTrue);
    expect(c.catchingUp(stream, complete: true), isTrue);
    expect(c.shown, '首段\n\n'.length);
    expect(c.entering, 0);
  });

  test(
    'incremental blocks preserve fences, loose lists, formulas and tables',
    () {
      const blocks = [
        '第一段\n\n',
        '````dart\n\n```\n\ncode\n````\n',
        '1. 项目\n\n2. 继续\n\n',
        '列1|列2\n---|---\n甲|乙\n\n',
        '\$\$\nx+y\n\n=z\n\$\$\n',
        '![插图](doc.png)\n\n',
        '尾段',
      ];
      final source = blocks.join();
      final cursor = ParagraphCursor(0);
      final emitted = <String>[];
      for (var i = 1; i <= source.length; i++) {
        cursor.advance(
          source.substring(0, i),
          complete: i == source.length,
          animate: true,
        );
        if (cursor.entering case final start?) {
          emitted.add(source.substring(start, cursor.shown));
          cursor.entering = null;
        }
      }
      expect(emitted, blocks);
    },
  );

  test('burst over previous thresholds retains only the next block', () {
    final blocks = [for (var i = 0; i < 145; i++) '段落$i\n\n', '长' * 8193];
    final source = blocks.join();
    final cursor = ParagraphCursor(0);
    for (final (i, block) in blocks.indexed) {
      cursor.advance(source, complete: true, animate: true);
      expect(source.substring(cursor.entering!, cursor.shown), block);
      expect(cursor.backlog, i != blocks.length - 1);
      cursor.entering = null;
    }
  });

  late Fixture io;
  late ProviderContainer container;
  late Workbench w;
  late ReadingScrollController scroll;
  final editor = find.byType(TextField).last;
  Finder text(String value) => find.text(value, findRichText: true);
  String paragraph(int i) => '正文段落$i ' * 12;
  String batch(int count) =>
      [initial, for (var i = 0; i < count; i++) paragraph(i)].join('\n\n');

  Future<void> open(WidgetTester t) async {
    io = Fixture()..active = true;
    io.messages
      ..clear()
      ..addAll([
        for (var i = 0; i < 12; i++) {...reply('历史记录$i'), 'key': 'row-$i'},
        reply(initial),
      ]);
    container = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = container.read(workbenchProvider);
    await w.connect(machine);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const AssistantApp(),
      ),
    );
    await t.pumpAndSettle();
    final list = find
        .descendant(
          of: find.byType(Conversation),
          matching: find.byType(CustomScrollView),
        )
        .first;
    scroll =
        t.widget<CustomScrollView>(list).controller! as ReadingScrollController;
    expect(scroll.position.extentAfter, lessThan(.5));
    expect(scroll.position.pixels, greaterThan(0));
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    container.dispose();
    await io.events.close();
  }

  Future<void> publish(
    WidgetTester t,
    String value, {
    bool done = false,
  }) async {
    io.active = !done;
    io.messages.last = reply(value, completed: done);
    await w.refresh();
    await t.pump();
    expect(w.messages.last['text'], value);
  }

  testWidgets('a waiting question publishes all options before the turn ends', (
    t,
  ) async {
    await open(t);
    final sample = jsonDecode(
      File('../../tests/fixtures/plan-question.json').readAsStringSync(),
    );
    final value = "${sample['intro']}\n\n${sample['body']}";
    io.messages.add({
      ...reply(value),
      'key': 'pending',
      'interaction': 'question',
    });
    await w.refresh();
    await t.pump();
    await t.pumpAndSettle();
    final visible = t
        .widgetList<EditableText>(find.byType(EditableText))
        .map((e) => e.controller.text)
        .join('\n');
    expect(visible, contains(sample['questions'][0]['title']));
    for (final label in sample['questions'][0]['options']) {
      expect(visible, contains(label));
    }
    expect(scroll.playback.presenting, isFalse);
    expect(io.writes, isEmpty);
    await close(t);
  });

  testWidgets(
    'a terminal row appended to a live turn plays once and survives unrelated rebuilds',
    (t) async {
      await open(t);
      io.active = false;
      io.messages.add({
        ...reply(batch(3), completed: true),
        'key': 'last-result',
      });
      await w.refresh();
      await t.pump();
      expect(scroll.playback.presenting, isTrue);
      expect(text(paragraph(2).trim()), findsNothing);
      await w.refresh();
      await t.pump(tick);
      expect(scroll.playback.presenting, isTrue);
      await t.pumpAndSettle();
      expect(text(paragraph(2).trim()), findsWidgets);
      await w.refresh();
      await t.pump();
      expect(scroll.playback.presenting, isFalse);
      await close(t);
    },
  );

  testWidgets(
    'ten completed paragraphs reserve and settle one at a time with a fixed composer',
    (t) async {
      await open(t);
      final fixed = t.getRect(editor);
      final firstY = t.getTopLeft(text(initial)).dy;
      final value = batch(10);
      await publish(t, value, done: true);
      expect(t.getTopLeft(text(initial)).dy, closeTo(firstY, .01));
      final rendered = <int>{}, faded = <int>{}, moved = <int>{};
      final resting = <int, double>{};
      final fadeFrames = <int, int>{};
      var previous = scroll.offset;
      for (var frame = 0; frame < 400 && scroll.playback.presenting; frame++) {
        final c = scroll.playback.current!;
        final index = int.parse(value[c.entering! + 4]);
        rendered.add(index);
        final part = text(paragraph(index).trim());
        expect(part, findsOneWidget);
        expect(text(paragraph(index + 1).trim()), findsNothing);
        final progress = t
            .widget<FadeTransition>(
              find
                  .ancestor(of: part, matching: find.byType(FadeTransition))
                  .first,
            )
            .opacity
            .value;
        final position = scroll.position;
        if (position.extentAfter > .5 || position.isScrollingNotifier.value) {
          expect(progress, 0);
          if (position.pixels > previous) moved.add(index);
        }
        if (progress > 0 && progress < 1) {
          faded.add(index);
          fadeFrames.update(index, (v) => v + 1, ifAbsent: () => 1);
          final y = t.getTopLeft(part).dy;
          expect(y, closeTo(resting.putIfAbsent(index, () => y), .01));
        }
        expect(t.getRect(editor), fixed);
        previous = scroll.offset;
        await t.pump(tick);
      }
      expect(rendered.toList(), List.generate(10, (i) => i));
      expect(faded, rendered);
      expect(fadeFrames[7], lessThan(fadeFrames[8]!));
      expect(fadeFrames[8], fadeFrames[9]);
      expect(moved, rendered);
      expect(scroll.playback.presenting, isFalse);
      expect(scroll.position.extentAfter, lessThan(.5));
      expect(find.byTooltip('直接看最新'), findsNothing);
      await close(t);
    },
  );

  testWidgets(
    'manual shortcut flushes pending paragraphs and never replays them',
    (t) async {
      await open(t);
      final value = '${batch(10)}\n\n';
      await publish(t, value);
      await t.pump(tick);
      expect(text(paragraph(9).trim()), findsNothing);
      await t.tap(find.byTooltip('直接看最新'));
      await t.pumpAndSettle();
      expect(scroll.playback.presenting, isFalse);
      expect(scroll.position.extentAfter, lessThan(.5));
      expect(text(paragraph(9).trim()), findsWidgets);
      await publish(t, value, done: true);
      expect(scroll.playback.presenting, isFalse);
      await close(t);
    },
  );

  testWidgets(
    'touch releases the reserve without pulling the reader into the backlog',
    (t) async {
      await open(t);
      await publish(t, '${batch(10)}\n\n');
      await t.pump(tick);
      await t.pump(tick);
      final at = scroll.offset;
      final gesture = await t.startGesture(t.getCenter(text(initial)));
      await t.pump(tick);
      expect(scroll.playback.presenting, isFalse);
      expect(scroll.offset, closeTo(at, .1));
      await gesture.up();
      await t.pumpAndSettle();
      expect(find.byTooltip('回到底部'), findsOneWidget);
      expect(scroll.position.extentAfter, greaterThan(200));
      await close(t);
    },
  );
  testWidgets(
    'keyboard and text-size reflow hold and resume the current fade',
    (t) async {
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await open(t);
      await publish(t, '${batch(4)}\n\n');
      double opacity() => t
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: text(paragraph(0).trim()),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      for (var frame = 0; frame < 35 && opacity() <= 0; frame++) {
        await t.pump(tick);
      }
      expect(opacity(), inExclusiveRange(0, 1));
      t.view.viewInsets = const FakeViewPadding(bottom: 200);
      t.platformDispatcher.textScaleFactorTestValue = 1.25;
      await t.pump();
      expect(scroll.position.extentAfter, greaterThan(10));
      final held = opacity();
      for (
        var frame = 0;
        frame < 35 && scroll.position.extentAfter > .5;
        frame++
      ) {
        await t.pump(tick);
        expect(opacity(), held);
        expect(text(paragraph(1).trim()), findsNothing);
      }
      await t.pumpAndSettle();
      expect(scroll.position.extentAfter, lessThan(.5));
      expect(text(paragraph(3).trim()), findsWidgets);
      await close(t);
    },
  );

  testWidgets(
    'warm handoff stops a live reserve and preserves draft and full body without replay',
    (t) async {
      await open(t);
      await t.enterText(editor, '不丢失已输入内容');
      await t.pump();
      await publish(t, '${batch(5)}\n\n');
      await t.pump(tick);
      expect(scroll.playback.presenting, isTrue);
      await w.disconnect(pause: true);
      await t.pump();
      expect(scroll.playback.presenting, isFalse);
      expect(find.byTooltip('直接看最新'), findsNothing);
      await w.resumeSession();
      await t.pumpAndSettle();
      expect(w.draft, '不丢失已输入内容');
      expect(scroll.playback.presenting, isFalse);
      expect(text(paragraph(4).trim()), findsWidgets);
      expect(io.writes, isEmpty);
      await close(t);
    },
  );

  testWidgets(
    'a revision withdraws all pending blocks and reduced motion keeps every sealed paragraph',
    (t) async {
      await open(t);
      await publish(t, '${batch(5)}\n\n');
      await t.pump(tick);
      expect(scroll.playback.presenting, isTrue);
      await publish(t, '已更正\n\n');
      await t.pumpAndSettle();
      expect(text('已更正'), findsWidgets);
      expect(scroll.playback.presenting, isFalse);
      expect(text(paragraph(0).trim()), findsNothing);
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await t.pump();
      await publish(t, '已更正\n\n${batch(5)}\n\n');
      expect(scroll.playback.presenting, isFalse);
      expect(text(paragraph(4).trim()), findsWidgets);
      await close(t);
    },
  );

  testWidgets(
    'a longer fence keeps the shorter marker and example link inert inside one code block',
    (t) async {
      await open(t);
      const value = '$initial\n\n````dart\ncode\n```\n\n[example](file.md)\n';
      await publish(t, value);
      expect(find.byType(CodeBlock), findsNothing);
      await publish(t, '$value`````\n\n尾段', done: true);
      await t.pumpAndSettle();
      final code = t.widget<CodeBlock>(find.byType(CodeBlock));
      expect(code.language, 'dart');
      expect(code.source, 'code\n```\n\n[example](file.md)');
      expect(code.closed, isTrue);
      expect(text('尾段'), findsWidgets);
      await close(t);
    },
  );

  for (final id in [SideFixture.saved, SideFixture.temporary]) {
    testWidgets('side reader owns and flushes its own reveal cursor $id', (
      t,
    ) async {
      final port = SideFixture()..live = true;
      final work = Workbench(port);
      for (var i = 0; i < 10; i++) {
        port.sent.add({
          ...reply('第$i段'),
          'key': 'note-$i',
          'turnId': port.turn,
        });
      }
      await work.connect(machine);
      await work.edit('主聊草稿');
      final space = SideSpace(work);
      final reader = SideReader(space, (await space.directory()).find(id)!);
      await t.pumpWidget(MaterialApp(home: SideConversation(reader)));
      await t.pumpAndSettle();
      port.sent.add({...reply('${batch(5)}\n\n'), 'turnId': port.turn});
      await t.pump(const Duration(seconds: 3));
      await t.pump(tick);
      expect(find.byTooltip('直接看最新'), findsOneWidget);
      expect(text(paragraph(4).trim()), findsNothing);
      await t.tap(find.byTooltip('直接看最新'));
      await t.pumpAndSettle();
      expect(text(paragraph(4).trim()), findsWidgets);
      expect(find.byTooltip('直接看最新'), findsNothing);
      expect(work.draft, '主聊草稿');
      expect(port.writes, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      work.dispose();
      await port.events.close();
      await port.ledger.events.close();
    });
  }
}
