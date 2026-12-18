import 'dart:async';
import 'package:code_assistant/tasks.dart';
import 'package:code_assistant/task_page.dart';
import 'package:flutter/material.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';

void main() {
  late ControlFixture io;
  late Workbench w;
  setUp(() async {
    io = ControlFixture();
    w = Workbench(io);
    await w.connect(machine);
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  test(
    'Codex saved task tree rechecks membership and never attaches',
    () async {
      for (final entry in w.api.entries.take(2)) {
        await w.choose(entry);
        final reader = TaskReader(w);
        final page = await reader.list();
        expect(page.items.map((v) => v.depth), [0, 1, 0]);
        expect(page.items.last.subtitle, '已归档');
        final detail = await reader.detail(page.items.first);
        expect(detail.blocks.map((e) => e.label), [
          '任务输入',
          '搜索项目',
          '回复',
          '任务信息',
        ]);
        expect(detail.note, '最近记录 · 已完成');
        expect(detail.blocks.map((e) => e.output), [false, true, false, false]);
        expect(Uri.parse(io.calls.last).queryParameters, {
          'host': entry.host,
          'id': ControlFixture.child,
        });
        expect(w.selected!.id, first);
        expect(io.writes, isEmpty);
      }
    },
  );
  test(
    'invalid, cyclic, duplicate or unrelated agents reject the whole list',
    () async {
      final s = w.view!, row = io.agents.first;
      for (final list in [
        [row, row],
        [
          {...row, 'id': first},
        ],
        [
          {...row, 'id': 'abc'},
        ],
        [
          {...row, 'parentId': second},
        ],
        [
          {...row, 'parentId': io.agents[1]['id']},
          io.agents[1],
        ],
        [null],
        List.filled(129, row),
      ]) {
        expect(() => TaskList(s, {'agents': list}), throwsStateError);
      }
    },
  );
  test(
    'missing members never issue detail calls, wrong response id fails closed',
    () async {
      final reader = TaskReader(w), row = (await reader.list()).items.first;
      io.wrong = true;
      await expectLater(reader.detail(row), throwsStateError);
      io.agents.clear();
      io.calls.clear();
      await expectLater(reader.detail(row), throwsStateError);
      expect(io.calls.any((p) => p.contains('&id=')), isFalse);
    },
  );
  test('late detail from previous conversation discarded', () async {
    final reader = TaskReader(w), row = (await reader.list()).items.first;
    io.taskBarrier = Completer<void>();
    final detail = reader.detail(row);
    await Future<void>.delayed(Duration.zero);
    expect(io.calls.last, contains('subagents?'));
    await w.open(w.chats[1]);
    io.taskBarrier!.complete();
    await expectLater(detail, throwsStateError);
    expect(reader.current, isFalse);
  });
  test(
    'a past running turn is never presented as a live status, Unicode is intact',
    () async {
      final row = (await TaskReader(w).list()).items.first;
      final text = '${'x' * 8191}🌏更多';
      final detail = TaskDetail(row, {
        'id': row.id,
        'saved': true,
        'turns': [
          {
            'status': 'inProgress',
            'messages': [
              {'role': 'assistant', 'text': text},
            ],
          },
        ],
      });
      expect(detail.note, contains('未实时确认'));
      expect(detail.blocks[0].body.length, 8191);
      expect(detail.blocks[0].body + detail.blocks[1].body, text);
    },
  );
  test(
    'DeepSeek only exposes declared tasks and does not expand plain jobs',
    () async {
      await w.choose(w.api.entries.last);
      expect(w.view!.deep, isTrue);
      await expectLater(TaskReader(w).list(), throwsStateError);
      io.taskAccess = true;
      await w.refresh();
      final reader = TaskReader(w);
      final page = await reader.list();
      expect(page.items.first.subtitle, '运行中');
      await expectLater(reader.detail(page.items.first), throwsStateError);
      expect(io.calls.last, contains('deepseek/tasks?sessionId='));
      expect(io.calls.last, isNot(contains('&id=')));
      expect(io.writes, isEmpty);
    },
  );

  for (final kind in ['background', 'swarm', 'subagent', null]) {
    test('DeepSeek $kind distinguishes output from entries by kind', () {
      final task = {'id': 'job:build', 'kind': kind, 'status': 'completed'};
      final detail = TaskDetail(TaskRow(task, 0, true), {
        'task': task,
        'detail': {
          'text': '${'a' * 8191}🌏end',
          'truncated': true,
          'entries': [
            {'agent': '任务详情', 'text': '已完成审查'},
            {'role': 'background', 'message': '协作消息'},
          ],
        },
      });
      expect(detail.note, contains('仅最新部分'));
      expect(detail.blocks.map((b) => b.output), [
        kind == 'background',
        kind == 'background',
        false,
        false,
      ]);
      expect(detail.blocks[1].body, '🌏end');
      expect(detail.blocks[1].label, '任务详情 · 续');
    });
  }

  test('untrusted labels do not change disclosure rules', () async {
    final row = (await TaskReader(w).list()).items.first;
    final detail = TaskDetail(row, {
      'id': row.id,
      'saved': true,
      'turns': [
        {
          'messages': [
            {'role': 'tool', 'name': '回复', 'text': 'log'},
            {
              'role': 'assistant',
              'name': '工具记录',
              'text': 'answer',
              'output': 'secret',
            },
            {
              'role': 'user',
              'name': '工具记录',
              'text': 'input',
              'output': 'secret',
            },
            {'kind': '任务输入', 'output': 'raw'},
          ],
        },
      ],
    });
    expect(detail.blocks.map((b) => b.output), [
      true,
      false,
      false,
      true,
      false,
    ]);
    expect(detail.blocks.take(4).map((b) => b.body), [
      'log',
      'answer',
      'input',
      'raw',
    ]);
  });

  Future<void> showDetail(WidgetTester t) async {
    final reader = TaskReader(w);
    final row = TaskRow(io.agents.first, 0, false);
    await t.pumpWidget(MaterialApp(home: TaskPage(reader, row: row)));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder finder) async {
    await t.ensureVisible(finder);
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  for (final factor in [1.0, 2.0]) {
    testWidgets('fold, copy and refresh tool output at $factor', (t) async {
      t.platformDispatcher.textScaleFactorTestValue = factor;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      t.view.physicalSize = const Size(360, 740);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await showDetail(t);
      expect(find.text(io.toolOutput), findsNothing);
      await tap(t, find.text('展开 搜索项目'));
      expect(
        t.widget<EditableText>(find.text(io.toolOutput)).style.fontFamily,
        'monospace',
      );
      await tap(t, find.byTooltip('刷新记录'));
      expect(find.text(io.toolOutput), findsOneWidget);
      await tap(t, find.text('收起 搜索项目'));
      expect(find.text(io.toolOutput), findsNothing);
      expect(t.takeException(), isNull);
      expect(io.writes, isEmpty);
    });
  }

  testWidgets('changed log or failed membership check discards disclosure', (
    t,
  ) async {
    await showDetail(t);
    await tap(t, find.text('展开 搜索项目'));
    final old = io.toolOutput;
    io.toolOutput = '新工具输出';
    await tap(t, find.byTooltip('刷新记录'));
    expect(find.text(old), findsNothing);
    expect(find.text(io.toolOutput), findsNothing);
    await tap(t, find.text('展开 搜索项目'));
    expect(find.text(io.toolOutput), findsOneWidget);
    io.wrong = true;
    await tap(t, find.byTooltip('刷新记录'));
    expect(find.text(io.toolOutput), findsNothing);
    io.wrong = false;
    await tap(t, find.textContaining('点按重试'));
    expect(find.text(io.toolOutput), findsNothing);
    expect(find.text('展开 搜索项目'), findsOneWidget);
    expect(io.writes, isEmpty);
  });

  testWidgets(
    'independent chunks and a long expanded log keep the reading offset',
    (t) async {
      io.toolOutput = '${'x' * 8191}🌏tail';
      await showDetail(t);
      await tap(t, find.text('展开 搜索项目 · 续'));
      expect(find.text('🌏tail'), findsOneWidget);
      expect(find.text('x' * 8191), findsNothing);
      await tap(t, find.text('展开 搜索项目'));
      ScrollController scroll() =>
          t.widget<ListView>(find.byType(ListView)).controller!;
      scroll().jumpTo(1530);
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('刷新记录'));
      await t.pumpAndSettle();
      expect(scroll().offset, closeTo(1530, 1));
      scroll().jumpTo(0);
      await t.pumpAndSettle();
      await tap(t, find.text('收起 搜索项目'));
      expect(find.text('🌏tail'), findsOneWidget);
      expect(io.writes, isEmpty);
    },
  );

  testWidgets('task list only restores position for unchanged records', (
    t,
  ) async {
    for (var i = 0; i < 50; i++) {
      io.agents.add({
        ...io.agents.first,
        'id': '12345678-1234-1234-1234-${i.toString().padLeft(12, '0')}',
        'nickname': '助手 $i',
      });
    }
    await t.pumpWidget(MaterialApp(home: TaskPage(TaskReader(w))));
    await t.pumpAndSettle();
    ScrollController scroll() =>
        t.widget<ListView>(find.byType(ListView)).controller!;
    scroll().jumpTo(950);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('刷新记录'));
    await t.pumpAndSettle();
    expect(scroll().offset, 950);
    io.agents.first['nickname'] = '已更换';
    await t.tap(find.byTooltip('刷新记录'));
    await t.pumpAndSettle();
    expect(scroll().offset, 0);
    expect(find.text('已更换'), findsOneWidget);
    expect(io.writes, isEmpty);
  });
}
