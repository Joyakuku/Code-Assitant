import 'dart:async';
import 'package:code_assistant/tasks.dart';
import 'package:code_assistant/task_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'control_fixture.dart';
import 'deep_fixture.dart';

void main() {
  late Workbench w;
  late ControlFixture io;
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> back(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
  }

  Future<void> start(WidgetTester t, {int client = 0, double scale = 1}) async {
    io = client == 2 ? DeepFixture() : ControlFixture();
    w = Workbench(io);
    await w.connect(machine);
    await w.choose(w.api.entries[client]);
    await w.edit('主聊草稿');
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.view.physicalSize = const Size(360, 740);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () {
                  final page = TaskPage(TaskReader(w));
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(builder: (_) => page),
                  );
                },
                child: const Text('打开任务'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> finish(WidgetTester t) async {
    expect(io.writes, isEmpty);
    expect(w.draft, '主聊草稿');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    w.dispose();
    await io.events.close();
  }

  Future<void> visit(WidgetTester t) async {
    await tap(t, find.text('打开任务'));
    await tap(t, find.text(w.view!.deep ? '编译调试包' : '审查助手'));
    await tap(t, find.text(w.view!.deep ? '展开 任务详情' : '展开 搜索项目'));
  }

  Future<void> leave(WidgetTester t) async {
    await tap(t, find.byTooltip('返回主聊'));
    expect(find.text('打开任务'), findsOneWidget);
    io.calls.clear();
  }

  for (final client in [0, 1, 2]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('task return once $client $scale', (t) async {
        await start(t, client: client, scale: scale);
        await visit(t);
        await leave(t);
        await tap(t, find.text('打开任务'));
        final label = client == 2 ? '收起 任务详情' : '收起 搜索项目';
        expect(find.text(label), findsOneWidget);
        expect(
          find.text(client == 2 ? 'Building Atlas…' : io.toolOutput),
          findsOneWidget,
        );
        await back(t);
        expect(find.text(label), findsNothing);
        await back(t);
        await tap(t, find.text('打开任务'));
        expect(find.text(label), findsNothing);
        expect(find.text(w.view!.taskLabel), findsOneWidget);
        await finish(t);
      });
    }
  }
  for (final change in [
    'remove',
    'role',
    'path',
    'rename',
    'archive',
    'kind',
    'identifier',
    'deep rename',
  ]) {
    testWidgets('fresh list rejects changed target $change', (t) async {
      await start(t, client: change == 'deep rename' ? 2 : 0);
      await visit(t);
      await leave(t);
      switch (change) {
        case 'remove':
          io.agents.clear();
        case 'identifier':
          io.agents.removeAt(1);
          io.agents.first['id'] = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
        case 'rename':
          io.agents.first['nickname'] = '已替换';
        case 'archive':
          io.agents.first['archived'] = true;
        case 'deep rename':
          (io as DeepFixture).jobTitle = '新任务';
          (io as DeepFixture).reads.clear();
        default:
          io.agents.first[change] = 'other';
      }
      await tap(t, find.text('打开任务'));
      expect(find.textContaining('上次的任务已变化'), findsOneWidget);
      expect(
        io.calls.where((p) => p.contains('subagents?') && p.contains('&id=')),
        isEmpty,
      );
      if (io is DeepFixture) {
        expect(
          (io as DeepFixture).reads.where(
            (p) => p.contains('/tasks?') && p.contains('&id='),
          ),
          isEmpty,
        );
      }
      expect(find.text(io.toolOutput), findsNothing);
      await finish(t);
    });
  }
  for (final changed in [false, true]) {
    testWidgets('task scroll and expanded state require same body $changed', (
      t,
    ) async {
      await start(t);
      io.toolOutput = '记录行\n' * 110;
      await visit(t);
      await t.drag(find.byType(ListView), const Offset(0, -495));
      await t.pumpAndSettle();
      double offset() =>
          t.widget<ListView>(find.byType(ListView)).controller!.offset;
      final before = offset();
      expect(before, greaterThan(150));
      await leave(t);
      if (changed) io.toolOutput = '记录行\n' * 109 + '改写';
      await tap(t, find.text('打开任务'));
      expect(offset(), closeTo(changed ? 0 : before, 1));
      if (changed) expect(find.text('展开 搜索项目'), findsOneWidget);
      await finish(t);
    });
    testWidgets('task list scroll requires same ordering $changed', (t) async {
      await start(t);
      for (int i = 0; i < 38; i++) {
        io.agents.add({
          'id': 'aaaaaaaa-aaaa-aaaa-aaaa-${i.toString().padLeft(12, '0')}',
          'parentId': first,
          'title': '助手 $i',
        });
      }
      await tap(t, find.text('打开任务'));
      await t.drag(find.byType(ListView), const Offset(0, -470));
      await t.pumpAndSettle();
      double offset() =>
          t.widget<ListView>(find.byType(ListView)).controller!.offset;
      final before = offset();
      expect(before, greaterThan(150));
      await leave(t);
      if (changed) io.agents.removeAt(3);
      await tap(t, find.text('打开任务'));
      expect(offset(), closeTo(changed ? 0 : before, 1));
      await finish(t);
    });
  }
  testWidgets('invalid response hides old detail and title', (t) async {
    await start(t);
    await visit(t);
    await leave(t);
    io.wrong = true;
    await tap(t, find.text('打开任务'));
    expect(find.textContaining('无法核对任务'), findsOneWidget);
    expect(find.text('审查助手'), findsNothing);
    expect(find.text(io.toolOutput), findsNothing);
    expect(find.byTooltip('返回主聊'), findsNothing);
    io.wrong = false;
    await tap(t, find.byTooltip('刷新记录'));
    expect(find.text('展开 搜索项目'), findsOneWidget);
    await finish(t);
  });
  testWidgets('back cancels a late detail without restoring it again', (
    t,
  ) async {
    await start(t);
    await visit(t);
    await leave(t);
    final wait = io.taskBarrier = Completer<void>();
    await t.tap(find.text('打开任务'));
    for (int i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(
      io.calls.any((p) => p.contains('subagents?') && p.contains('&id=')),
      true,
    );
    await back(t);
    wait.complete();
    await t.pumpAndSettle();
    expect(find.text('子智能体'), findsOneWidget);
    expect(find.text(io.toolOutput), findsNothing);
    await back(t);
    await tap(t, find.text('打开任务'));
    expect(find.text('子智能体'), findsOneWidget);
    await finish(t);
  });
}
