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
  for (final history in [false, true]) {
    testWidgets('paragraph arrival on device, history=$history', (t) async {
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
      final list = find.byType(CustomScrollView).first;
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
}
