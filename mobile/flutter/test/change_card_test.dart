import 'package:code_assistant/transport.dart';
import 'package:code_assistant/turn_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const files = <Json>[
    {'path': 'docs/architecture/plan.md', 'added': 429, 'removed': 0},
    {'path': r'notes\review.md', 'added': 29, 'removed': 0},
    {'path': 'CHANGELOG.md', 'added': 2, 'removed': 0},
  ];

  testWidgets('narrow cards give scaled headings room before decoration', (
    t,
  ) async {
    Future<void> show(double scale) async {
      await t.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: SizedBox(
                width: 288,
                child: ChangeSummary(
                  3,
                  46,
                  2,
                  '净变更',
                  true,
                  files: files,
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      );
    }

    await show(1);
    expect(find.byIcon(Icons.difference_outlined), findsOneWidget);
    await show(1.35);
    expect(find.byIcon(Icons.difference_outlined), findsNothing);
    expect(find.text('已编辑 3 个文件'), findsOneWidget);
    expect(find.text('查看变更'), findsOneWidget);
    expect(find.text('+46 -2'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'verified file counts, Windows and POSIX paths and a passive historical card',
    (t) async {
      await t.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ChangeSummary(3, 460, 0, '净变更', false, files: files),
          ),
        ),
      );
      expect(find.text('已编辑 3 个文件'), findsOneWidget);
      expect(find.text('净变更'), findsOneWidget);
      expect(find.text('+460 -0'), findsOneWidget);
      expect(find.text('CHANGELOG.md'), findsOneWidget);
      expect(find.text('docs/architecture/'), findsOneWidget);
      expect(find.text('notes\\'), findsOneWidget);
      expect(find.text('review.md'), findsOneWidget);
      expect(find.text('查看变更'), findsNothing);
      expect(find.text('撤销'), findsNothing);
      final colors = Theme.of(
        t.element(find.byType(ChangeSummary)),
      ).colorScheme;
      expect(
        t.widget<Text>(find.text('review.md')).style!.color,
        colors.onSurface,
      );
      expect(
        t.widget<Text>(find.text('notes\\')).style!.color,
        colors.onSurfaceVariant,
      );
      expect(
        t.getRect(find.text('review.md')).right,
        lessThan(t.getRect(find.text('+29 -0')).left),
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'file card scales, the fifth file is the initial limit, and retained counts never infer a path',
    (t) async {
      final many = List<Json>.generate(
        42,
        (i) => {
          'path': 'long/feature/paragraph/text/记录$i.dart',
          'added': 1000000,
          'removed': 200,
        },
      );
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(276, 990);
      addTearDown(t.view.reset);
      t.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      Future<void> show(bool verified) async {
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: ChangeSummary(
                42,
                42000000,
                8400,
                '累计修改',
                true,
                files: verified ? many : const [],
                onTap: verified ? () {} : null,
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      await show(true);
      final before = t.getRect(find.byType(ChangeSummary));
      expect(find.text('记录4.dart'), findsOneWidget);
      expect(find.text('记录5.dart'), findsNothing);
      await t.tap(find.text('查看全部 42 个文件'));
      await t.pumpAndSettle();
      expect(find.text('记录5.dart'), findsOneWidget);
      expect(find.text('记录41.dart'), findsNothing);
      await t.tap(find.text('收起文件清单'));
      await t.pumpAndSettle();
      await show(false);
      expect(find.text('记录4.dart'), findsNothing);
      expect(find.text('查看全部 42 个文件'), findsNothing);
      expect(find.text('查看变更'), findsNothing);
      expect(t.getRect(find.byType(ChangeSummary)), before);
      expect(t.takeException(), isNull);
    },
  );
}
