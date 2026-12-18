import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/reading_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final fence = String.fromCharCode(96) * 3;
  Future<void> render(WidgetTester t, String body) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => SingleChildScrollView(
              child: Column(children: markdown(context, body).toList()),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  test('only short explicit display languages support previews', () {
    for (final type in ['math', 'TeX', 'latex']) {
      expect(previewKind(type, 'x' * 4096), 'math');
      expect(previewKind(type, 'x' * 4097), isNull);
    }
    expect(previewKind('mermaid', 'x' * 16384), 'mermaid');
    expect(previewKind('mermaid', 'x' * 16385), isNull);
    expect(previewKind('mermaid', '%%{init: {}}%%\ngraph TD'), isNull);
    expect(previewKind('mermaid', '---\nconfig:\n---\nflowchart LR'), isNull);
    expect(previewKind('javascript', 'x'), isNull);
    expect(previewKind('tex', '   '), isNull);
  });
  testWidgets('only closed code provides diagram action', (t) async {
    final code = '${fence}mermaid\ngraph TD\nA-->B\n';
    await render(t, code);
    expect(find.byTooltip('预览图表'), findsNothing);
    await render(t, '$code$fence\n正文');
    expect(find.byTooltip('预览图表'), findsOneWidget);
    expect(find.byType(AndroidView), findsNothing);
    expect(find.text('正文', findRichText: true), findsOneWidget);
  });
  testWidgets(
    'display math and fenced TeX retain source without parsing other code',
    (t) async {
      await render(
        t,
        r'$$a+b$$'
        '\n'
        r'\[c+d\]'
        '\n${fence}latex\nx^2\n$fence\n${fence}dart\n'
        r'$$e$$'
        '\n$fence',
      );
      expect(find.byTooltip('预览公式'), findsNWidgets(3));
      expect(
        t.widgetList<CodeBlock>(find.byType(CodeBlock)).map((w) => w.source),
        ['a+b', 'c+d', 'x^2', r'$$e$$'],
      );
    },
  );
  testWidgets('unclosed or inline delimiters remain text', (t) async {
    await render(
      t,
      r'plain $$x$$ and $y$'
      '\n'
      r'\[unclosed',
    );
    expect(find.byTooltip('预览公式'), findsNothing);
  });
}
