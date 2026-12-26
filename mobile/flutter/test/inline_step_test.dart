import 'package:code_assistant/inline_process.dart';
import 'package:code_assistant/quote_selection.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'process_fixture.dart';

class StepFixture extends ProcessFixture {
  static const first = 'flutter test --name 🌙 ';
  static const last = 'test/mobile/reading_test.dart';
  static const output = '通过 26 项';
  static const entire = '$first$last\n\n$output';
  final bodyOffsets = <int>[];
  bool changed = false;

  @override
  Json get command => {
    ...super.command,
    'status': 'completed',
    'text': first,
    'input': first.trim(),
  };

  @override
  Future<Json> request(String path, [Json? body]) async {
    final q = Uri.parse(path).queryParameters;
    if (q['mode'] != 'body') return super.request(path, body);
    expect(q['key'], 'cmd');
    final start = int.parse(q['offset']!);
    bodyOffsets.add(start);
    return {
      'key': 'cmd',
      'turnId': 't1',
      'version': version,
      'offset': start,
      'next': start == 0 ? first.runes.length : null,
      'bodyLength': entire.runes.length,
      'text': start == 0 ? first : '$last\n\n$output',
      'activityInputLength': '$first$last'.runes.length,
      'activityOutputOffset': '$first$last'.runes.length + (changed ? 0 : 2),
    };
  }
}

void main() {
  late StepFixture io;
  late Workbench w;
  setUp(() async {
    io = StepFixture()..split = false;
    io.extra = {
      'rows': [
        io.command,
        {
          'role': 'activity',
          'kind': 'webSearch',
          'title': '查看权限说明',
          'status': 'success',
          'key': 'search',
          'turnId': 't1',
          'input': '目录访问条件',
        },
      ],
    };
    w = Workbench(io);
    await w.connect(machine);
    w.preferences = w.preferences.change(
      expandInput: false,
      expandOutput: false,
    );
  });

  tearDown(() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  });

  Future<void> tap(WidgetTester t, Finder target) async {
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> mount(WidgetTester t) async {
    t.view.physicalSize = const Size(360, 810);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              InlineProcess(Reading(w, w.messages[1]), () {}, turnOpen: false),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('展开过程预览'));
  }

  testWidgets(
    'compact steps use distinct status, full row hit area and remaining text width',
    (t) async {
      await mount(t);
      final command = find.text(StepFixture.first.trim());
      final status = find.text('已运行');
      final search = find.text('已搜索网页');
      expect(status, findsOneWidget);
      expect(search, findsOneWidget);
      expect(find.text('已完成'), findsNothing);
      expect(t.getCenter(search).dy - t.getCenter(status).dy, closeTo(35, .1));
      expect(t.widget<Text>(status).style, t.widget<Text>(command).style);
      expect(t.widget<Text>(status).style!.color, const Color(0xff70757b));
      final row = find
          .ancestor(of: command, matching: find.byType(InkWell))
          .first;
      expect(t.getTopRight(command).dx, closeTo(t.getTopRight(row).dx, .1));
      expect(io.bodyOffsets, isEmpty);
      await t.tapAt(t.getTopRight(row) + const Offset(-2, 4));
      await t.pumpAndSettle();
      expect(find.text('命令详情'), findsOneWidget);
      expect(io.bodyOffsets, [0]);
    },
  );

  testWidgets(
    'direct command opens both paged pieces even with tool folding on',
    (t) async {
      await mount(t);
      await tap(t, find.text(StepFixture.first.trim()));
      expect(find.text('命令详情'), findsOneWidget);
      expect(find.text(StepFixture.first).hitTestable(), findsOneWidget);
      expect(find.text('运行结果'), findsNothing);
      expect(io.bodyOffsets, [0]);
      await tap(t, find.textContaining('继续读取步骤'));
      expect(find.text(StepFixture.first).hitTestable(), findsOneWidget);
      expect(find.text(StepFixture.last).hitTestable(), findsOneWidget);
      expect(find.text('运行结果'), findsOneWidget);
      expect(find.text(StepFixture.output).hitTestable(), findsOneWidget);
      expect(find.byType(ExpansionTile), findsNothing);
      expect(io.bodyOffsets, [0, StepFixture.first.runes.length]);
      final regions = t.widgetList<QuoteRegion>(find.byType(QuoteRegion));
      expect(regions, hasLength(3));
      expect(regions.every((region) => region.whole == null), isTrue);
      expect(w.quotes.items, isEmpty);
      expect(w.preferences.expandInput || w.preferences.expandOutput, isFalse);
    },
  );

  testWidgets(
    'page mismatch keeps verified prefix, retry reads the same cursor only',
    (t) async {
      await mount(t);
      await tap(t, find.text(StepFixture.first.trim()));
      io.changed = true;
      await tap(t, find.textContaining('继续读取步骤'));
      expect(find.text(StepFixture.first), findsOneWidget);
      expect(find.text(StepFixture.output), findsNothing);
      io.changed = false;
      await tap(t, find.text('读取失败，点此重试'));
      expect(find.text(StepFixture.output), findsOneWidget);
      expect(io.bodyOffsets, [
        0,
        StepFixture.first.runes.length,
        StepFixture.first.runes.length,
      ]);
      expect(w.quotes.items, isEmpty);
    },
  );
}
