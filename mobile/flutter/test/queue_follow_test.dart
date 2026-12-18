import 'dart:async';
import 'queue_follow_fixture.dart';
import 'package:code_assistant/queue_page.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'side_fixture.dart';

void main() {
  late ObservedQueue io;
  late Workbench w;
  const interval = Duration(seconds: 15);
  Future<void> open(
    WidgetTester t, {
    String state = 'present',
    int extras = 0,
  }) async {
    io = ObservedQueue()
      ..active = true
      ..populate()
      ..native = state;
    for (int i = 0; i < extras; i++) {
      io.desktop.add({
        'id': 'more$i',
        'text': '桌面消息 $i',
        'attachments': <String>[],
      });
    }
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('主聊草稿');
    await t.pumpWidget(MaterialApp(home: QueuePage(w, w.view!, w.generation)));
    await t.pumpAndSettle();
    expect(io.reads, 1);
  }

  void check(String name, WidgetTesterCallback body) {
    testWidgets(name, (t) async {
      try {
        await body(t);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
        w.dispose();
        await io.events.close();
      }
    });
  }

  Future<void> advance(WidgetTester t, [Duration delta = interval]) async {
    await t.pump(delta);
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  check('desktop changes without ledger revision, no receipt or draft access', (
    t,
  ) async {
    await open(t);
    final previous = Map.of(io.vault);
    io.desktop.first['text'] = '桌面新增';
    await advance(t, const Duration(seconds: 14));
    expect(io.reads, 1);
    await advance(t, const Duration(seconds: 1));
    expect(find.text('桌面新增'), findsOneWidget);
    expect(io.reads, 2);
    expect(io.journalReads, 1);
    expect(io.vault, previous);
    expect(w.draft, '主聊草稿');
    expect(io.writes, isEmpty);
    expect(io.calls.where((p) => p.contains('activate')), isEmpty);
  });
  check('absent queue does not register a timer', (t) async {
    await open(t, state: 'absent');
    await advance(t, const Duration(seconds: 49));
    expect(io.reads, 1);
  });
  const settle = Duration(milliseconds: 300);
  const firstLine = '先补一条乱序返回的回归测试';
  Future<void> detail(WidgetTester t) async {
    await tap(t, find.text(firstLine));
    expect(find.text('消息详情'), findsOneWidget);
  }

  Future<void> close(WidgetTester t) async {
    await tap(t, find.text('关闭'));
    await advance(t, settle);
  }

  for (final source in ['dialog', 'foreground', 'both', 'cancel']) {
    check('one read on return without nativeQueue $source', (t) async {
      await open(t, state: 'absent');
      final saved = Map.of(io.vault);
      if (source == 'cancel') {
        await tap(t, find.byTooltip('消息操作 · 1').first);
        await tap(t, find.text('撤回'));
      } else if (source != 'foreground') {
        await detail(t);
      }
      io.queued.first['text'] = '最新排队内容';
      if (source == 'both' || source == 'foreground') {
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]) {
          t.binding.handleAppLifecycleStateChanged(state);
        }
        await advance(t);
        expect(io.reads, 1);
        for (final state in [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          t.binding.handleAppLifecycleStateChanged(state);
        }
      }
      if (source != 'foreground') {
        await advance(t);
        expect(io.reads, 1);
        await tap(t, find.text(source == 'cancel' ? '取消' : '关闭'));
      }
      await advance(t, settle);
      expect(find.text('最新排队内容'), findsOneWidget);
      await advance(t, const Duration(seconds: 60));
      expect(io.reads, 2);
      expect(io.journalReads, 1);
      expect(io.vault, saved);
      expect(io.writes, isEmpty);
      expect(w.draft, '主聊草稿');
    });
  }
  check('return preserves unconfirmed marker and never queries its receipt', (
    t,
  ) async {
    await open(t, state: 'absent');
    const token = 'queue:10000000-0000-4000-8000-000000000001';
    w.pending = token;
    await io.save('pending:${w.draftKey}', token);
    await tap(t, find.byTooltip('刷新队列'));
    final saved = Map.of(io.vault);
    await tap(t, find.text('查看全文'));
    io.queued.first['text'] = '未查询回执';
    await close(t);
    expect(find.text('未查询回执'), findsOneWidget);
    expect(
      io.calls.where(
        (p) =>
            p.contains('message-management') &&
            Uri.parse(p).queryParameters.containsKey('id'),
      ),
      isEmpty,
    );
    expect(io.reads, 3);
    expect(io.journalReads, 2);
    expect(io.vault, saved);
    expect(w.pending, token);
    expect(io.writes, isEmpty);
  });
  check('losing current permission immediately conceals details', (t) async {
    await open(t);
    await detail(t);
    w.view!.access['canSend'] = false;
    await w.projectMutation(() async {});
    await t.pumpAndSettle();
    expect(find.text('原内容已失效'), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
    await close(t);
    expect(find.text('已离开原会话'), findsOneWidget);
    expect(io.reads, 1);
  });
  check('return waits for busy work and does not repeat', (t) async {
    await open(t, state: 'absent');
    await detail(t);
    final gate = Completer<void>();
    final working = w.projectMutation(() => gate.future);
    await close(t);
    await advance(t);
    expect(io.reads, 1);
    gate.complete();
    await working;
    await advance(t, settle);
    expect(io.reads, 2);
    await advance(t);
    expect(io.reads, 2);
  });
  check('no spurious follow when busy flag changes', (t) async {
    await open(t, state: 'absent');
    await w.projectMutation(() async {});
    await advance(t);
    expect(io.reads, 1);
    await detail(t);
    io.native = 'present';
    await close(t);
    expect(io.reads, 2);
    await advance(t);
    expect(io.reads, 3);
  });
  check('return error without nativeQueue does not promise retry', (t) async {
    await open(t, state: 'absent');
    await detail(t);
    io.fail = true;
    await close(t);
    expect(find.text('请手动刷新队列'), findsOneWidget);
    expect(find.text(firstLine), findsOneWidget);
    io.fail = false;
    await advance(t);
    expect(io.reads, 2);
    await tap(t, find.byTooltip('刷新队列'));
    expect(find.text('请手动刷新队列'), findsNothing);
    expect(io.reads, 3);
  });
  for (final status in [401, 403, 404, 410]) {
    check('conceal queue on $status and require explicit refresh', (t) async {
      await open(t);
      await detail(t);
      io.status = status;
      await close(t);
      expect(find.textContaining('队列权限'), findsOneWidget);
      expect(find.text(firstLine), findsNothing);
      expect(find.text('整理发布说明'), findsNothing);
      io.status = null;
      await advance(t);
      expect(io.reads, 2);
      await tap(t, find.byTooltip('刷新队列'));
      expect(find.text(firstLine), findsOneWidget);
      expect(io.writes, isEmpty);
    });
  }
  for (final action in ['detail', 'withdraw', 'draft']) {
    check('discard $action contents when leaving original chat', (t) async {
      await open(t, state: 'absent');
      if (action == 'draft') {
        w.pending = 'steer:10000000-0000-4000-8000-000000000001';
        await tap(t, find.byTooltip('刷新队列'));
        await tap(t, find.text('查看全文'));
      } else if (action == 'withdraw') {
        await tap(t, find.byTooltip('消息操作 · 1').first);
        await tap(t, find.text('撤回'));
      } else {
        await detail(t);
      }
      expect(find.byType(AlertDialog), findsOneWidget);
      await w.open(w.chats[1]);
      await t.pumpAndSettle();
      expect(find.text('原内容已失效'), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing);
      expect(find.textContaining(firstLine), findsNothing);
      expect(find.text('撤回'), findsNothing);
      final count = io.reads;
      await close(t);
      expect(io.reads, count);
      expect(io.writes, isEmpty);
    });
  }
  check('manual read wins over return with no desktop queue', (t) async {
    await open(t, state: 'absent');
    await detail(t);
    final gate = io.blocked = Completer<void>();
    io.queued.first['text'] = '迟到内容';
    await close(t);
    expect(io.reads, 2);
    io.queued.first['text'] = '显式刷新';
    await tap(t, find.byTooltip('刷新队列'));
    gate.complete();
    await advance(t);
    expect(find.text('显式刷新'), findsOneWidget);
    expect(find.text('迟到内容'), findsNothing);
    expect(io.reads, 3);
  });
  check('editor kept across covered queue without desktop', (t) async {
    await open(t, state: 'absent');
    await tap(t, find.byTooltip('消息操作 · 1').first);
    await tap(t, find.text('编辑'));
    await t.enterText(find.byType(TextFormField), '独立的队列修改');
    await t.pumpAndSettle();
    final disk = io.journalReads, reads = io.reads;
    await detail(t);
    await close(t);
    await advance(t);
    expect(io.reads, reads);
    expect(io.journalReads, disk);
    expect(find.text('独立的队列修改'), findsOneWidget);
    expect(io.writes, isEmpty);
  });
  check('explicitly unavailable desktop queue can recover and become empty', (
    t,
  ) async {
    await open(t, state: 'null');
    expect(find.text('桌面队列暂时不可用'), findsOneWidget);
    io.native = 'present';
    await advance(t);
    expect(find.text('整理发布说明'), findsOneWidget);
    io.desktop.clear();
    await advance(t);
    expect(find.text('整理发布说明'), findsNothing);
    io.desktop.add({'id': 'new', 'text': '重新排队', 'attachments': <String>[]});
    await advance(t);
    expect(find.text('重新排队'), findsOneWidget);
  });
  check('desktop capability removal cancels future ticks', (t) async {
    await open(t);
    io.native = 'absent';
    await advance(t);
    expect(find.text('整理发布说明'), findsNothing);
    await advance(t);
    expect(io.reads, 2);
  });
  for (final reason in ['wrong-account', 'transport', 'malformed']) {
    check('last good snapshot survives $reason, recovered next tick', (
      t,
    ) async {
      await open(t);
      io.wrongAccount = reason == 'wrong-account';
      io.fail = reason == 'transport';
      if (reason == 'malformed') io.native = 'bad';
      io.desktop.first['text'] = '恢复后';
      await advance(t);
      expect(find.text('整理发布说明'), findsOneWidget);
      expect(find.text('恢复后'), findsNothing);
      expect(find.textContaining('队列更新中断'), findsOneWidget);
      io.wrongAccount = io.fail = false;
      io.native = 'present';
      await advance(t);
      expect(find.text('恢复后'), findsOneWidget);
      expect(find.textContaining('队列更新中断'), findsNothing);
      expect(io.writes, isEmpty);
    });
  }
  check('manual refresh wins over late passive request', (t) async {
    await open(t);
    final barrier = io.blocked = Completer<void>();
    io.desktop.first['text'] = '旧值';
    await advance(t);
    await advance(t);
    expect(io.reads, 2);
    io.desktop.first['text'] = '新值';
    await tap(t, find.byTooltip('刷新队列'));
    barrier.complete();
    await t.pumpAndSettle();
    expect(find.text('新值'), findsOneWidget);
    expect(find.text('旧值'), findsNothing);
    expect(io.reads, 3);
    expect(io.journalReads, 2);
  });
  check('detail dialog suspends, return reads changes once', (t) async {
    await open(t);
    await tap(t, find.text('整理发布说明'));
    io.desktop.first['text'] = '详情返回';
    await advance(t);
    expect(io.reads, 1);
    await tap(t, find.text('关闭'));
    await advance(t, const Duration(milliseconds: 250));
    expect(find.text('详情返回'), findsOneWidget);
    expect(io.reads, 2);
  });
  check('editor prevents late change, disk read, and further polling', (
    t,
  ) async {
    await open(t);
    final barrier = io.blocked = Completer<void>();
    io.desktop.first['text'] = '迟到的值';
    await advance(t);
    await tap(t, find.byTooltip('消息操作 · 1').first);
    await tap(t, find.text('编辑'));
    await t.enterText(find.byType(TextFormField), '未提交修改');
    await t.pumpAndSettle();
    final reads = io.reads, disk = io.journalReads;
    barrier.complete();
    await advance(t, const Duration(seconds: 40));
    expect(find.text('未提交修改'), findsOneWidget);
    expect(find.text('迟到的值'), findsNothing);
    expect(io.writes, isEmpty);
    expect(io.reads, reads);
    expect(io.journalReads, disk);
    await tap(t, find.text('结束编辑'));
    await tap(t, find.text('结束编辑').last);
    await advance(t);
    expect(find.text('迟到的值'), findsOneWidget);
  });
  check('scrolling queues one catch-up and preserves offset', (t) async {
    await open(t, extras: 45);
    final gesture = await t.startGesture(t.getCenter(find.byType(ListView)));
    await gesture.moveBy(const Offset(0, -80));
    await t.pump();
    await gesture.moveBy(const Offset(0, -40));
    await t.pump();
    io.desktop.first['text'] = '滚动结束后';
    await t.pump(interval);
    expect(io.reads, 1);
    await gesture.up();
    await t.pumpAndSettle();
    final position = t
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    final offset = position.pixels;
    await advance(t, const Duration(milliseconds: 300));
    expect(io.reads, 2);
    expect(position.pixels, offset);
    expect(offset, greaterThan(0));
  });
  check('foreground revalidates once, late background response discarded', (
    t,
  ) async {
    await open(t);
    final barrier = io.blocked = Completer<void>();
    io.desktop.first['text'] = '后台旧值';
    await advance(t);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
    }
    barrier.complete();
    await advance(t, const Duration(seconds: 38));
    expect(io.reads, 2);
    expect(find.text('后台旧值'), findsNothing);
    io.desktop.first['text'] = '恢复前台';
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
    }
    await advance(t, const Duration(milliseconds: 300));
    expect(io.reads, 3);
    expect(find.text('恢复前台'), findsOneWidget);
  });
  for (final step in ['switch', 'disconnect', 'dispose']) {
    check('ignore late results on $step', (t) async {
      await open(t);
      final barrier = io.blocked = Completer<void>();
      io.desktop.first['text'] = '旧会话';
      await advance(t);
      if (step == 'switch') await w.open(w.chats[1]);
      if (step == 'disconnect') await w.disconnect();
      if (step == 'dispose') await t.pumpWidget(const SizedBox());
      barrier.complete();
      await advance(t, const Duration(seconds: 35));
      expect(io.reads, 2);
      expect(find.text('旧会话'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
  check(
    'attachment names, gateway queue and permission changes render together',
    (t) async {
      await open(t);
      io.desktop.first['attachments'] = ['说明2.md'];
      io.queued.removeLast();
      io.restricted = true;
      await advance(t);
      expect(find.text('说明2.md'), findsOneWidget);
      expect(find.text('等待发送 · 1'), findsOneWidget);
      expect(find.byTooltip('消息操作 · 2'), findsNothing);
    },
  );
  for (final temporary in [false, true]) {
    for (final removed in [false, true]) {
      testWidgets(
        'return rechecks same child temp=$temporary removed=$removed',
        (t) async {
          final side = SideFixture();
          side.ledger.populate();
          final host = Workbench(side);
          try {
            await host.connect(machine);
            final space = SideSpace(host);
            final id = temporary ? SideFixture.temporary : SideFixture.saved;
            final reader = SideReader(
              space,
              (await space.directory()).find(id)!,
            );
            await reader.refresh();
            await t.pumpWidget(
              MaterialApp(home: QueuePage.side(reader, reader.view!)),
            );
            await t.pumpAndSettle();
            await detail(t);
            side.ledger.queued.first['text'] = '更新侧聊队列';
            if (removed) side.children.remove(id);
            await close(t);
            expect(find.text(firstLine), findsNothing);
            expect(
              find.text('更新侧聊队列'),
              removed ? findsNothing : findsOneWidget,
            );
            if (removed) expect(find.textContaining('队列权限'), findsOneWidget);
            await advance(t);
            expect(
              side.ledger.calls.where((p) => p.contains('message-management')),
              hasLength(
                removed
                    ? 1
                    : temporary
                    ? 2
                    : 3,
              ),
            );
            expect(side.writes, isEmpty);
            expect(side.ledger.writes, isEmpty);
          } finally {
            await t.pumpWidget(const SizedBox());
            host.dispose();
            await side.events.close();
            await side.ledger.events.close();
          }
        },
      );
    }
    testWidgets('follow only non-temporary side queues temp=$temporary', (
      t,
    ) async {
      final side = SideFixture();
      side.ledger.populate();
      final host = Workbench(side);
      try {
        await host.connect(machine);
        await host.edit('原草稿');
        final space = SideSpace(host);
        final reader = SideReader(
          space,
          (await space.directory()).find(
            temporary ? SideFixture.temporary : SideFixture.saved,
          )!,
        );
        await reader.refresh();
        await t.pumpWidget(
          MaterialApp(home: QueuePage.side(reader, reader.view!)),
        );
        await t.pumpAndSettle();
        side.ledger.desktop.first['text'] = '侧聊新增';
        await advance(t);
        expect(find.text('侧聊新增'), temporary ? findsNothing : findsOneWidget);
        expect(
          side.ledger.calls.where((p) => p.contains('message-management')),
          hasLength(temporary ? 1 : 2),
        );
        expect(host.draft, '原草稿');
        expect(side.writes, isEmpty);
        expect(side.ledger.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        host.dispose();
        await side.events.close();
        await side.ledger.events.close();
      }
    });
  }
}
