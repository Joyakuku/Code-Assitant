import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/search_mark.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const row = {'key': 'item', 'version': '1', 'text': '**Flutter** 🌕 记录'};
  test('only the selected row version gains a transient highlight', () {
    final mark = findMessages([row], ' flutter ').single.position;
    expect(mark.term, 'flutter');
    expect(mark.encoded, '["item","1",0.0]');
    expect(ReadingPosition.parse(mark.encoded)?.term, isEmpty);
    for (final current in [
      {...row, 'version': '2'},
      {...row, 'key': 'other'},
    ]) {
      expect(
        SearchMark.apply(mark, current, const SizedBox()),
        isA<SizedBox>(),
      );
    }
  });
  for (final theme in [Brightness.light, Brightness.dark]) {
    for (final term in ['flUtter', '🌕', '记录', '.*', '不存在']) {
      testWidgets('highlight rendered Markdown $term $theme', (t) async {
        t.view.physicalSize = const Size(320, 640);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: theme),
            home: Scaffold(
              body: SearchMark(
                term,
                const {},
                child: Builder(
                  builder: (c) =>
                      Column(children: markdown(c, row['text']!).toList()),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final paint = t.renderObject<SearchPaint>(find.byType(SearchMark));
        expect(paint.highlights.isNotEmpty, !['.*', '不存在'].contains(term));
        expect(find.text('Flutter 🌕 记录', findRichText: true), findsOneWidget);
        for (final rect in paint.highlights) {
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(paint.size.width));
        }
        expect(t.takeException(), isNull);
      });
    }
  }
  testWidgets(
    'mark only selectable prose or a matching attachment, not controls',
    (t) async {
      Future<void> check(String term, int count) async {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SearchMark(
                term,
                const {'atlas.png'},
                child: Column(
                  children: [
                    const Text('atlas.png'),
                    const SelectableText('Atlas 记录 Atlas'),
                    TextButton(onPressed: () {}, child: const Text('Atlas')),
                  ],
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(
          t.renderObject<SearchPaint>(find.byType(SearchMark)).highlights,
          hasLength(count),
        );
      }

      await check('atlas', 2);
      await check('记录', 1);
      await check('other', 0);
    },
  );
}
