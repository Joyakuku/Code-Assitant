import 'package:code_assistant/conversation.dart' show CodeBlock;
import 'package:code_assistant/document_markdown.dart';
import 'package:code_assistant/document_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;

import 'document_fixture.dart';

void main() {
  test('background parse keeps the entire reference namespace', () async {
    final text = DocumentFixture.manual;
    expect(text.length, greaterThan(DocumentBlocks.backgroundThreshold));
    final result = await DocumentBlocks.load(text);
    expect(result.nodes, hasLength(2006));
    expect(
      result.nodes.map((n) => n.textContent),
      DocumentBlocks.parse(text).nodes.map((n) => n.textContent),
    );
    final description = result.nodes[1] as md.Element;
    final link = description.children!.whereType<md.Element>().single;
    expect(link.attributes['href'], 'docs/release.md#L7');
  });

  test('ordered and nested unordered lists remain a single block', () {
    final nodes = DocumentBlocks.parse(
      '3. first\n   - sub\n   - second\n4. last\n\n> quoted\n\n## section',
    ).nodes.cast<md.Element>();
    expect(nodes.map((n) => n.tag), ['ol', 'blockquote', 'h2']);
    expect(nodes.first.attributes['start'], '3');
    expect(nodes.first.children!, hasLength(2));
    expect(nodes.first.children!.first.textContent, contains('second'));
  });

  test('very long prose preserves graphemes and every character', () {
    const family = '👨‍👩‍👧‍👦';
    final value = ('${'字' * 2047}$family🏆' * 52);
    final nodes = DocumentBlocks.parse(value).nodes;
    expect(nodes.length, greaterThan(52));
    expect(nodes.map((n) => n.textContent).join(), value);
    expect(nodes.expand((n) => n.textContent.characters), value.characters);
    expect(nodes.every((n) => n.textContent.length <= 2048), isTrue);
  });

  test(
    'long fenced listing keeps one original for full copy from each slice',
    () {
      final source = 'hello world 🧭\n' * 3500;
      final blocks = DocumentBlocks.parse('~~~dart\n$source\n~~~');
      final slices = [
        for (int i = 0; i < blocks.nodes.length; i++)
          blocks.render(i, 17, null) as CodeBlock,
      ];
      expect(slices.length, greaterThan(8));
      expect(slices.map((part) => part.source).join(), source);
      for (final part in slices) {
        expect(part.copySource, source);
        expect(part.language, 'dart');
        expect(part.source.length, lessThanOrEqualTo(4096));
        expect(part.closed, isFalse);
      }
    },
  );

  for (final (start, end, closed) in [
    ('```', '```', true),
    ('~~~', '   ~~~~  ', true),
    ('  ````', '```', false),
    ('~~~', '```', false),
    ('```', '', false),
    ('```', '``` info', false),
    ('```', '    ```', false),
    ('~~~', '~~~ ~', false),
  ]) {
    test('Mermaid fence $start / "$end" permits preview = $closed', () {
      final blocks = DocumentBlocks.parse(
        '${start}mermaid\r\ngraph TD\r\nA-->B\r\n$end',
      );
      final code = blocks.render(0, 17, null) as CodeBlock;
      expect(code.closed, closed);
      expect(code.language, 'mermaid');
      if (closed) expect(code.source, 'graph TD\nA-->B');
    });
  }

  for (final (label, formula) in [
    ('inline display', r'$$x+y$$'),
    ('brackets', r'\[x+y\]'),
    ('multiline', '\$\$\nx+y\n\$\$'),
  ]) {
    test('standalone math $label', () {
      final blocks = DocumentBlocks.parse('$formula\n\n下一段');
      final code = blocks.render(0, 17, null) as CodeBlock;
      expect(code.language, 'math');
      expect(code.closed, isTrue);
      expect(code.source, 'x+y');
      expect(blocks.nodes.last.textContent, '下一段');
    });
  }

  test('unfinished math cannot consume code, heading or a later paragraph', () {
    for (final next in [
      '~~~dart\n\$\$\n~~~',
      '# chapter\n\$\$',
      '\nnew\n\$\$',
    ]) {
      final blocks = DocumentBlocks.parse('\$\$\nx+y\n$next');
      expect(blocks.render(0, 17, null), isA<DocumentParagraph>());
      expect(blocks.nodes, hasLength(greaterThan(1)));
    }
  });

  Future<void> open(
    WidgetTester t,
    String text, {
    bool raw = false,
    bool large = false,
    ValueChanged<String>? onLink,
  }) async {
    await t.pumpWidget(
      MaterialApp(
        theme: large ? ThemeData.dark() : ThemeData.light(),
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(large ? 2 : 1)),
            child: DocumentReader(
              text: text,
              source: raw,
              fontSize: 17,
              onLink: onLink,
            ),
          ),
        ),
      ),
    );
    await t.pump();
  }

  testWidgets(
    'recycle thousands of paragraphs, returning to a live reference and table',
    (t) async {
      final link = <String>[];
      final text = [
        '[目录][doc]',
        '| 版本 | 测试 |\n|---|---|\n| v1 | |',
        for (int i = 0; i < 2500; i++) '正文 $i',
        '[doc]: guide.md#L5',
      ].join('\n\n');
      await open(t, text, onLink: link.add);
      final paragraphs = find.byType(DocumentParagraph);
      final top = find.text('目录', findRichText: true);
      final position = t
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      for (final offset in [0.0, 1350.0, 3500.0, 0.0]) {
        position.jumpTo(offset);
        await t.pumpAndSettle();
        expect(paragraphs.evaluate().length, inInclusiveRange(5, 45));
        if (offset != 0) {
          expect(top, findsNothing);
          expect(find.byType(Table), findsNothing);
        } else {
          expect(find.byType(Table), findsOneWidget);
          await t.tap(top);
          await t.pumpAndSettle();
        }
      }
      expect(link, ['guide.md#L5', 'guide.md#L5']);
    },
  );

  testWidgets(
    'dark, large type, images stay inert except explicit local project taps',
    (t) async {
      await t.binding.setSurfaceSize(const Size(320, 840));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final opened = <String>[];
      const text =
          '![外部](https://example.invalid/a.png)\n\n![私网外](//example.invalid/a)\n\n![说明](images/guide.png)\n\n- **步骤**\n  - 检查';
      await open(t, text, large: true, onLink: opened.add);
      expect(find.byType(Image), findsNothing);
      expect(find.byIcon(Icons.image_outlined), findsOneWidget);
      expect(opened, isEmpty);
      await t.tap(find.text('说明'));
      await t.pumpAndSettle();
      expect(opened, ['images/guide.png']);
      await open(t, text, large: true);
      expect(find.byIcon(Icons.image_outlined), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'offline links do not navigate, only closed diagrams offer preview',
    (t) async {
      await open(
        t,
        '[打开](guide.md)\n\n~~~mermaid\ngraph TD\nA-->B\n~~~\n\n~~~mermaid\ngraph TD\nC-->D',
      );
      expect(find.byTooltip('预览图表'), findsOneWidget);
      expect(find.byType(CodeBlock), findsNWidgets(2));
      await t.tap(find.text('打开', findRichText: true));
      await t.pumpAndSettle();
      expect(find.text('离线附件不打开链接'), findsOneWidget);
    },
  );

  testWidgets('document replacement ignores a late isolate result', (t) async {
    await open(t, DocumentFixture.manual);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await open(t, '当前版本');
    await t.runAsync(() async {
      await DocumentBlocks.load(DocumentFixture.manual);
    });
    await t.pumpAndSettle();
    expect(find.text('当前版本', findRichText: true), findsOneWidget);
    expect(find.byType(DocumentParagraph), findsOneWidget);
  });
}
