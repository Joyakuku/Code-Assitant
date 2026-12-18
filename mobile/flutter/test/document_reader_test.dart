import 'dart:convert';
import 'dart:typed_data';
import 'package:code_assistant/document_reader.dart';
import 'package:code_assistant/documents.dart';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_file_page.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/project_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'document_fixture.dart';
import 'fixture.dart';
import 'project_fixture.dart';

void main() {
  for (final n in [0, 1, 2046, 2047, 2048, 2049, 4094, 4095, 4096, 95000]) {
    test('preserves logical rows, surrogate pairs and anchor at $n', () {
      final lines = ['前言', '${'A' * n}🌙中文', '', 'a' * 8251, '最后一行'];
      final index = SourceIndex('${lines.join('\r\n')}\r\n');
      final rows = SourceRows(index, '');
      expect(rows.count, lines.length);
      final restored = List.filled(lines.length, '');
      for (int i = 0; i < rows.length; i++) {
        final part = rows.at(i);
        expect(part.text.length, lessThanOrEqualTo(2048));
        expect(utf8.decode(utf8.encode(part.text)), part.text);
        expect(part.first, i == rows.firstRow(part.line));
        restored[part.line] += part.text;
      }
      expect(restored, lines);
      final found = SourceRows(index, n > 0 ? 'a🌙' : '🌙');
      expect(found.count, 1);
      expect(found.at(0).line, 1);
      expect(
        [for (int i = 0; i < found.length; i++) found.at(i).text].join(),
        lines[1],
      );
    });
  }
  test('empty document and trailing empty line boundaries', () {
    expect(SourceIndex('').length, 0);
    expect(SourceIndex('\n').length, 1);
    expect(SourceIndex('\r\n\n').length, 2);
    expect(SourceIndex('abc\n\n').line(1), '');
    expect(SourceIndex('abc').line(0), 'abc');
  });
  test('UTF-8 byte limits, CRLF and BOM', () {
    expect(offlineText(utf8.encode('\ufeff正文\t🎯\r\n')), '正文\t🎯\r\n');
    expect(offlineText(utf8.encode('a' * (2 * mib)))!.length, 2 * mib);
    expect(offlineText(utf8.encode('a' * (2 * mib + 1))), isNull);
    for (final value in [0, 1, 7, 8, 11, 12, 27, 31, 127, 0xff, 0x80]) {
      expect(offlineText(Uint8List.fromList([65, value, 66])), isNull);
    }
  });
  test('relative paths resolve colon anchors and hash ranges', () {
    for (final suffix in [':52', ':52-55', '#L52', '#L52-L55']) {
      final target = projectLink('guide/readme.md', '../lib/main.dart$suffix')!;
      expect(target.line, 52);
      expect(target.path, 'lib/main.dart');
    }
  });
  for (final bad in [
    '%2E%2e/help',
    '%252e%252e/help',
    '%3Fhost',
    'a%23L1',
    'https://example.org/doc:23',
    '../..',
    'file:0',
    'file:01',
    '../.git/config:12',
    'a:2#L4',
    'a:2:3',
    'a:100000000',
  ]) {
    test('reject invalid document reference $bad', () {
      expect(projectLink('guide/help.md', bad), isNull);
    });
  }
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  final long = List.generate(600, (i) => '章节 $i · Atlas').join('\n\n');
  Future<void> open(
    WidgetTester t, {
    bool raw = true,
    String? text,
    int line = 0,
  }) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DocumentReader(
            source: raw,
            line: line,
            text: text ?? long,
            fontSize: 17,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  ScrollPosition position(WidgetTester t) => t
      .stateList<ScrollableState>(find.byType(Scrollable))
      .firstWhere((s) => s.position.axis == Axis.vertical)
      .position;
  Future<void> jump(WidgetTester t, double value) async {
    position(t).jumpTo(value);
    await t.pumpAndSettle();
    expect(position(t).pixels, closeTo(value, 1));
  }

  testWidgets(
    'separate render, raw and filtered positions, reset on replacement',
    (t) async {
      await open(t, raw: false);
      await jump(t, 640);
      await open(t);
      await jump(t, 1197);
      await t.enterText(find.byType(TextField), 'ATLAS');
      await t.pumpAndSettle();
      expect(position(t).pixels, 0);
      await jump(t, 351);
      await open(t, raw: false);
      expect(position(t).pixels, closeTo(640, 1));
      await open(t);
      expect(find.text('ATLAS'), findsOneWidget);
      expect(position(t).pixels, closeTo(351, 1));
      await tap(t, find.byTooltip('清除行筛选'));
      expect(position(t).pixels, closeTo(1197, 1));
      await t.enterText(find.byType(TextField), 'none');
      await t.pumpAndSettle();
      expect(find.text('没有匹配的行'), findsOneWidget);
      await open(t, text: '新版本\n$long');
      expect(find.text('新版本'), findsOneWidget);
      expect(position(t).pixels, 0);
      expect(find.byTooltip('清除行筛选'), findsNothing);
    },
  );
  testWidgets(
    'starts on selected logical line after a giant line, excludes phantom last line',
    (t) async {
      final value = '${'长' * 200000}\n目标\n尾行\n';
      await open(t, text: value, line: 2);
      expect(find.text('第 2 行'), findsOneWidget);
      expect(find.text('目标').hitTestable(), findsOneWidget);
      expect(find.byType(Text).evaluate().length, lessThan(22));
      await open(t, text: value, line: 4);
      expect(find.text('第 4 行超出文件范围'), findsOneWidget);
      await t.enterText(find.byType(TextField), '尾行');
      await t.pumpAndSettle();
      expect(find.text('3'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SelectionArea),
          matching: find.text('尾行'),
        ),
        findsOneWidget,
      );
    },
  );
  testWidgets('200 percent font, narrow window and keyboard', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 665);
    t.view.viewInsets = const FakeViewPadding(bottom: 318);
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await open(t, line: 501);
    await t.enterText(find.byType(TextField), '章节 455');
    await t.pumpAndSettle();
    expect(find.text('章节 455 · Atlas'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'project nesting limit blocks navigation without requesting the target',
    (t) async {
      final io = ProjectFixture();
      final w = Workbench(io);
      await w.connect(machine);
      await t.pumpWidget(
        MaterialApp(
          home: ProjectPage(
            ProjectReader(w),
            const ProjectQuery(ProjectTool.preview, path: 'README.md'),
            linkDepth: 12,
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.text('示例截图'));
      expect(find.textContaining('已打开 12 层'), findsOneWidget);
      expect(
        io.calls.where((p) => p.contains('workspace/preview')),
        hasLength(1),
      );
      await t.pumpWidget(const SizedBox());
      w.dispose();
      await io.events.close();
    },
  );
  for (final kind in [
    'md',
    'MARKDOWN',
    'html',
    'bad',
    'corrupt',
    'thumb',
    'identity',
    'empty',
  ]) {
    testWidgets('disconnected verified attachment $kind', (t) async {
      final io = DocumentFixture(
        filename: '手册.$kind',
        text: kind == 'empty'
            ? '\ufeff'
            : '# 保留原文\n\n[打开文件](doc.md)\n\n![示意图](https://example.org/a.png)\n\n<script>demo()</script>',
      );
      if (kind == 'bad') io.content = Uint8List.fromList([1, 0, 2]);
      if (kind == 'thumb') io.fault = 'thumb';
      final w = Workbench(io);
      await w.connect(machine);
      final host = w.host;
      await OfflineCapture(
        w,
      ).capture(history: false, progress: (_) {}, attachments: true);
      await w.disconnect();
      io.offline = true;
      io.calls.clear();
      final shelf = (await OfflineLibrary(io).shelf(host))!;
      final entry = (await shelf.list()).single;
      final file = rows(
        (await shelf.read(entry)).messages.first['attachments'],
      ).single;
      if (kind == 'corrupt') io.parts.values.first[0] ^= 1;
      await t.pumpWidget(
        MaterialApp(home: OfflineFilePage(shelf, entry, file, w, w.connection)),
      );
      await t.pumpAndSettle();
      switch (kind) {
        case 'bad':
        case 'thumb':
          expect(find.textContaining('暂不支持预览'), findsOneWidget);
          expect(find.byTooltip('复制'), findsNothing);
        case 'corrupt':
          expect(find.textContaining('未通过校验'), findsOneWidget);
          expect(
            t
                .widget<IconButton>(
                  find.ancestor(
                    of: find.byTooltip('另存附件'),
                    matching: find.byType(IconButton),
                  ),
                )
                .onPressed,
            isNull,
          );
        case 'identity':
          await w.disconnect();
          await t.pumpAndSettle();
          expect(find.textContaining('身份已变化'), findsOneWidget);
          expect(find.byType(DocumentReader), findsNothing);
        case 'empty':
          expect(find.text('空文件'), findsOneWidget);
        case 'html':
          expect(find.text('<script>demo()</script>'), findsOneWidget);
          expect(find.byTooltip('查看源码'), findsNothing);
        default:
          expect(find.text('示意图'), findsOneWidget);
          expect(find.byType(Image), findsNothing);
          await tap(t, find.text('打开文件', findRichText: true));
          expect(find.text('离线附件不打开链接'), findsOneWidget);
          await tap(t, find.byTooltip('查看源码'));
          expect(find.text('# 保留原文'), findsOneWidget);
          expect(find.byTooltip('复制'), findsOneWidget);
      }
      expect(io.calls, isEmpty);
      expect(io.writes, hasLength(1));
      await t.pumpWidget(const SizedBox());
      w.dispose();
      await io.events.close();
    });
  }
}
