import 'package:code_assistant/follow_physics.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/fixture.dart';

// The dedicated emulator uses the production viewport and a synthetic feed.
// Record only geometry. A pair of screenshots cannot catch a one-frame jump.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  Future<(Fixture, Workbench)> open(WidgetTester t) async {
    final io = Fixture()..active = true;
    io.messages
      ..clear()
      ..addAll([
        for (var i = 0; i < 26; i++)
          {'key': 'm$i', 'version': '1', 'role': 'user', 'text': '锚点 $i'},
        {
          'key': 'reply',
          'version': '1',
          'role': 'assistant',
          'phase': 'final_answer',
          'turnId': 't',
          'turnStatus': 'inProgress',
          'text': '第一段。',
        },
      ]);
    final w = Workbench(io);
    await w.connect(machine);
    final container = ProviderContainer(
      overrides: [workbenchProvider.overrideWith((_) => w)],
    );
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      container.dispose();
      await io.events.close();
    });
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const AssistantApp(),
      ),
    );
    await t.pumpAndSettle();
    return (io, w);
  }

  for (final history in [false, true]) {
    testWidgets('paragraph arrival on device, history=$history', (t) async {
      final (io, w) = await open(t);
      final list = find
          .byWidgetPredicate(
            (w) =>
                w is CustomScrollView &&
                w.controller is ReadingScrollController,
          )
          .first;
      final scroll = t.widget<CustomScrollView>(list).controller!.position;
      expect(scroll.extentAfter, lessThan(1));
      if (history) {
        await t.drag(list, const Offset(0, 340));
        await t.pumpAndSettle();
        expect(w.location, isNotNull);
      }
      final id = history ? w.location!.key.substring(1) : '25';
      final old = t.renderObject<RenderBox>(find.text('锚点 $id'));
      final field = t.renderObject<RenderBox>(find.byType(TextField).last);
      double top(RenderBox box) => box.localToGlobal(Offset.zero).dy;
      final origin = top(old);
      final editor = top(field);
      final positions = <double>[];
      final editorPositions = <double>[];
      var collecting = true;
      void sample(Duration _) {
        if (!collecting) return;
        if (old.attached && field.attached) {
          positions.add(top(old));
          editorPositions.add(top(field));
        } else {
          positions.add(double.nan);
        }
        WidgetsBinding.instance.addPostFrameCallback(sample);
      }

      WidgetsBinding.instance.addPostFrameCallback(sample);
      try {
        if (!history) {
          for (final fragment in ['第', '二', '段', '。']) {
            io.messages.last = {
              ...io.messages.last,
              'version': 'part-$fragment',
              'text':
                  io.messages.last['text'] +
                  (fragment == '第' ? '\n\n' : '') +
                  fragment,
            };
            await w.refresh(directory: false);
            await t.pump(const Duration(milliseconds: 100));
            expect(find.text('第二段。', findRichText: true), findsNothing);
            expect(top(old), closeTo(origin, .01));
          }
        }
        io.messages.last = {
          ...io.messages.last,
          'version': '2',
          'text': '第一段。\n\n第二段。\n\n第三段。\n\n第四段。\n\n第五段。\n\n',
        };
        await w.refresh(directory: false);
        await t.pump();
        await t.pumpAndSettle(const Duration(milliseconds: 16));
      } finally {
        collecting = false;
      }
      expect(positions, isNotEmpty);
      expect(positions.first, closeTo(origin, .01));
      expect(editorPositions, everyElement(closeTo(editor, .01)));
      expect(positions, everyElement(isNot(isNaN)));
      if (history) {
        expect(positions, everyElement(closeTo(origin, .01)));
        expect(scroll.extentAfter, greaterThan(10));
      } else {
        expect(scroll.extentAfter, lessThan(1));
        expect(origin - positions.last, greaterThan(40));
        final moving = positions.where(
          (p) => p < origin - .01 && p > positions.last + .01,
        );
        expect(
          moving.toSet().length,
          greaterThan(1),
          reason: positions.toString(),
        );
        for (var i = 1; i < positions.length; i++) {
          expect(positions[i], lessThanOrEqualTo(positions[i - 1] + .01));
        }
      }
      debugPrint(
        'timeline geometry history=$history frames=${positions.length} '
        'distinct=${positions.toSet().length} dy=${(positions.last - origin).toStringAsFixed(2)}',
      );
      expect(io.writes, isEmpty);
    });
  }
  testWidgets('ten paragraphs reserve, settle and reveal in order on device', (
    t,
  ) async {
    final (io, w) = await open(t);
    final list = find
        .byWidgetPredicate(
          (w) =>
              w is CustomScrollView && w.controller is ReadingScrollController,
        )
        .first;
    final controller =
        t.widget<CustomScrollView>(list).controller! as ReadingScrollController;
    final editor = t.renderObject<RenderBox>(find.byType(TextField).last);
    final fixed = editor.localToGlobal(Offset.zero).dy;
    final batch = List.generate(10, (i) => '按序呈现第${i + 1}段。');
    final source = ['第一段。', ...batch].join('\n\n');
    final frames =
        <({int at, double alpha, double after, double y, double input})>[];
    var collecting = true;
    void sample(Duration _) {
      if (!collecting) return;
      final cursor = controller.playback.current;
      if (cursor != null && cursor.entering != null) {
        final label = source.substring(cursor.entering!, cursor.shown).trim();
        final at = batch.indexOf(label);
        // The live integration binding may still be awaiting pump. Read
        // the rendered element directly instead of nesting tester actions.
        final block = find.text(label, findRichText: true).evaluate().first;
        final fade = block.findAncestorWidgetOfExactType<FadeTransition>()!;
        final box = block.findRenderObject()! as RenderBox;
        frames.add((
          at: at,
          alpha: fade.opacity.value,
          after: controller.position.extentAfter,
          y: box.localToGlobal(Offset.zero).dy,
          input: editor.localToGlobal(Offset.zero).dy,
        ));
      }
      WidgetsBinding.instance.addPostFrameCallback(sample);
    }

    WidgetsBinding.instance.addPostFrameCallback(sample);
    try {
      io.active = false;
      io.messages.last = {
        ...io.messages.last,
        'version': 'complete',
        'turnStatus': 'completed',
        'text': source,
      };
      await w.refresh(directory: false);
      await t.pump();
      await t.pumpAndSettle(const Duration(milliseconds: 16));
    } finally {
      collecting = false;
    }
    final settled = <int, double>{};
    final reserved = <int>{};
    var last = -1;
    for (final frame in frames) {
      expect(frame.at, inInclusiveRange(last, last + 1));
      last = frame.at;
      expect(frame.input, closeTo(fixed, .01));
      if (frame.after > .5) {
        expect(frame.alpha, 0);
        reserved.add(frame.at);
      }
      if (frame.alpha > 0 && frame.alpha < 1) {
        expect(
          frame.y,
          closeTo(settled.putIfAbsent(frame.at, () => frame.y), .01),
        );
      }
    }
    debugPrint(
      'paragraph burst samples=${frames.length} reserved=${reserved.length} faded=${settled.length}',
    );
    expect(reserved.length, batch.length);
    expect(settled.length, batch.length);
    expect(controller.position.extentAfter, lessThan(.5));
    expect(controller.playback.presenting, isFalse);
    expect(find.text(batch.last, findRichText: true), findsWidgets);
    expect(io.writes, isEmpty);
  });

  testWidgets(
    'all plan options are readable while the turn awaits input on device',
    (t) async {
      final (io, w) = await open(t);
      // Mirrors tests/fixtures/plan-question.json. The device test runs without
      // host files, user sessions or a connected gateway.
      const title = '本轮支持哪些电脑系统？';
      const choices = ['三平台架构，优先完善 Linux', 'Linux 和 Windows', '三个系统一起开发'];
      const details = ['先验证单窗口。', '提供两个采集端。', '同时验收。'];
      final body = [
        '先确定串流范围。',
        '### $title',
        for (final (i, choice) in choices.indexed)
          '${i + 1}. **$choice**\n   _${details[i]}_',
      ].join('\n\n');
      io.messages.add({
        'key': 'planning',
        'version': '1',
        'role': 'assistant',
        'kind': 'agentMessage',
        'interaction': 'question',
        'turnId': 't',
        'turnStatus': 'inProgress',
        'text': body,
      });
      await w.refresh(directory: false);
      await t.pumpAndSettle();
      final text = t
          .widgetList<EditableText>(find.byType(EditableText))
          .map((field) => field.controller.text)
          .join('\n');
      for (final label in [title, ...choices, ...details]) {
        expect(label.allMatches(text), hasLength(1), reason: label);
      }
      expect(io.active, isTrue);
      expect(io.writes, isEmpty);
    },
  );
}
