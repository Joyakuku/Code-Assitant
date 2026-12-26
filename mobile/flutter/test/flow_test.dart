import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/side_page.dart';
import 'side_fixture.dart';
import 'dart:async';
import 'package:code_assistant/chat_timeline.dart';
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/turn_folding.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'flow_fixture.dart';

void main() {
  test('tool request and result do not count as two invocations', () {
    final items = TimelineSegment.split([
      {'role': 'activity', 'kind': 'toolCall', 'turnId': 't'},
      {'role': 'activity', 'kind': 'toolResult', 'turnId': 't'},
    ]);
    expect(items.single.summary, '工具活动');
  });
  test(
    'adjacent operations share one summary up to prose, compaction or a different turn',
    () {
      Json step(String kind, {String turn = 't'}) => {
        'kind': kind,
        'role': 'activity',
        'turnId': turn,
      };
      final patch = {
        ...step('fileChange'),
        'activityFiles': [
          {'path': 'a'},
          {'path': 'b'},
        ],
      };
      final run = [
        step('commandExecution'),
        step('reasoning'),
        patch,
        patch,
        step('webSearch'),
        step('commandExecution'),
        step('imageView'),
      ];
      final parts = TimelineSegment.split([
        ...run,
        step('contextCompaction'),
        step('reasoning'),
        {'role': 'assistant', 'phase': 'commentary', 'turnId': 't'},
        step('commandExecution'),
        step('commandExecution', turn: 'other'),
      ]);
      expect(parts.first.summary, '已编辑 2 个文件，已运行 2 条命令，已搜索网页 1 次，已查看 1 张图像');
      expect(parts.first.items, run);
      expect(parts.map((part) => part.kind), [
        TimelineKind.activities,
        TimelineKind.compaction,
        TimelineKind.activities,
        TimelineKind.commentary,
        TimelineKind.activities,
        TimelineKind.activities,
      ]);
    },
  );
  late FlowFixture io;
  late Workbench w;
  late ProviderContainer container;
  setUp(() async {
    io = FlowFixture()..stage(count: 44);
    container = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = container.read(workbenchProvider);
    await w.connect(machine);
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    container.dispose();
    await io.events.close();
  });
  testWidgets(
    'child reads all three pages without affecting parent selection or draft',
    (t) async {
      final port = _SideFlow();
      final work = Workbench(port);
      await work.connect(machine);
      await work.edit('父会话草稿');
      final space = SideSpace(work);
      final dir = await space.directory();
      final child = SideReader(space, dir.find(SideFixture.saved)!);
      await t.pumpWidget(MaterialApp(home: SideConversation(child)));
      await t.pumpAndSettle();
      expect(port.flow.pages, 3);
      for (final text in FlowFixture.comments) {
        expect(find.text(text, findRichText: true), findsOneWidget);
      }
      expect(find.text('思考中'), findsOneWidget);
      expect(work.draft, '父会话草稿');
      expect(work.selected!.id, first);
      expect(port.writes, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      work.dispose();
      await port.events.close();
      await port.ledger.events.close();
      await port.flow.events.close();
    },
  );
  testWidgets('live updates reuse unchanged prose but render revised text', (
    t,
  ) async {
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const AssistantApp(),
      ),
    );
    await t.pumpAndSettle();
    ChatBody firstComment() => t
        .widgetList<ChatBody>(find.byType(ChatBody))
        .firstWhere((body) => body.row['phase'] == 'commentary');
    final original = firstComment();
    io.stage(count: 45);
    await w.refresh(directory: false);
    await t.pump();
    expect(firstComment(), same(original));
    await t.pump(const Duration(milliseconds: 150));
    await t.pumpAndSettle();
    expect(io.pages, 4);
    expect(firstComment(), same(original));
    // The first item is now inside the latest page. Even a matching item
    // key cannot stand in for the text or the live animation settings.
    io.stage(count: 8);
    io.steps.first['text'] = '更新后的第一段';
    await w.refresh(directory: false);
    await t.pump();
    await t.pump(const Duration(milliseconds: 150));
    await t.pumpAndSettle();
    expect(firstComment().text, '更新后的第一段');
    expect(
      find.text(FlowFixture.comments.first, findRichText: true),
      findsNothing,
    );
    await t.pumpWidget(const SizedBox.shrink());
  });
  test('a paged final answer must be verified before folding', () async {
    io.stage(done: true);
    io.messages.last['truncated'] = true;
    await w.refresh();
    final turns = TurnChoices();
    expect(turns.project(w.view!, w.messages, w.answers).headers, isEmpty);
    expect(
      turns
          .project(
            w.view!,
            w.messages,
            w.answers,
            complete: (r) => identical(r, w.messages.last),
          )
          .headers,
      hasLength(1),
    );
  });
  test('response boundaries keep public steps in order', () {
    final items = <Json>[
      io.steps.first,
      io.steps[1],
      {
        'role': 'user',
        'interaction': 'response',
        'key': 'reply',
        'text': '仅修复当前项目',
        'turnId': 't',
      },
      io.steps[2],
      io.steps.last,
    ];
    expect(TimelineSegment.split(items).map((part) => part.kind), [
      TimelineKind.commentary,
      TimelineKind.activities,
      TimelineKind.response,
      TimelineKind.activities,
      TimelineKind.commentary,
    ]);
  });
  for (final index in [0, 1, 2]) {
    test(
      'three pages, append, revised digest and completion on entry $index',
      () async {
        if (index != 0) await w.choose(w.api.entries[index]);
        Reading source() => Reading(w, w.messages[1]);
        final first = await collectProcess(source(), [], () => true);
        expect(io.pages, 3);
        expect(first, io.steps);
        expect(TimelineSegment.split(first).map((s) => s.kind), [
          TimelineKind.commentary,
          TimelineKind.activities,
          TimelineKind.commentary,
          TimelineKind.activities,
          TimelineKind.commentary,
        ]);
        io.stage(count: 45);
        await w.refresh();
        final next = await collectProcess(source(), first, () => true);
        expect(next, io.steps);
        expect(io.pages, 4);
        io.corrupt = true;
        await expectLater(
          collectProcess(source(), next, () => true),
          throwsStateError,
        );
        io.corrupt = false;
        io.stage(count: 45, done: true, failure: true);
        await w.refresh();
        final choices = TurnChoices();
        TurnLayout layout() => choices.project(w.view!, w.messages, w.answers);
        expect(layout().items, hasLength(3));
        expect(layout().headers.values.single.label, '用时 1 分 23 秒');
        choices.toggle(layout().headers.values.single);
        await w.refresh();
        expect(layout().items, w.messages);
        final replay = await collectProcess(source(), [], () => true);
        expect(replay, io.steps);
        expect(replay.where((e) => e['status'] == 'failed'), hasLength(1));
        expect(w.answers.values.single.parts, hasLength(2));
      },
    );
  }
  testWidgets(
    'a single live phase tracks verified requests, reading and completion',
    (t) async {
      t.view.physicalSize = const Size(420, 930);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      for (final label in FlowFixture.comments) {
        expect(find.text(label, findRichText: true), findsOneWidget);
      }
      for (final e in {
        'thinking': '思考中',
        'tool': '正在执行工具',
        'output': '正在输出',
        'running': '执行中',
      }.entries) {
        io.phase = e.key;
        await w.refresh();
        await t.pumpAndSettle();
        expect(find.byType(TimelineStatus), findsOneWidget);
        expect(find.text(e.value), findsOneWidget);
      }
      final gate = io.processGate = Completer<void>();
      io.stage(count: 45);
      await w.refresh();
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 300));
      expect(
        find.text(FlowFixture.comments.first, findRichText: true),
        findsOneWidget,
      );
      gate.complete();
      await t.pumpAndSettle();
      io.approval = true;
      await w.refresh();
      await t.pumpAndSettle();
      expect(find.text('查看待审批操作'), findsOneWidget);
      expect(find.text('等待你的确认'), findsNothing);
      io.withholdApproval = true;
      await w.refresh();
      await t.pumpAndSettle();
      expect(w.view!.cards, isEmpty);
      expect(find.text('查看待审批操作'), findsNothing);
      expect(find.text('等待你的确认'), findsOneWidget);
      io.approval = false;
      io.stage(done: true, failure: true);
      await w.refresh();
      await t.pumpAndSettle();
      expect(find.byType(TimelineStatus), findsNothing);
      expect(find.byTooltip('复制完整答复'), findsOneWidget);
      expect(find.byTooltip('引用完整答复'), findsNothing);
      expect(find.byTooltip('更多答复操作'), findsOneWidget);
      expect(find.byKey(const ValueKey('展开思考与执行')), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  for (final status in ['failed', 'interrupted', 'cancelled']) {
    test('no stale activity or folding after $status', () async {
      io.stage(ending: status);
      await w.refresh();
      expect(timelineStatus(w.view!, online: true), isEmpty);
      expect(
        TurnChoices().project(w.view!, w.messages, w.answers).items,
        w.messages,
      );
    });
  }
}

class _SideFlow extends SideFixture {
  final flow = FlowFixture()..stage(count: 44);
  _SideFlow() {
    live = true;
    turn = 't';
  }
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path);
    if (uri.pathSegments.contains(SideFixture.saved) &&
        uri.pathSegments.last == 'sync') {
      final mode = uri.queryParameters['mode'];
      if (mode == 'process') return flow.request(path, body);
      if (mode == 'recent') {
        return {
          ...await super.request(path, body),
          'rows': List<Json>.of(flow.messages),
        };
      }
    }
    return super.request(path, body);
  }
}
