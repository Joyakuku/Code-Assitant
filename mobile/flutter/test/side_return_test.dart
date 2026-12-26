import 'dart:async';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'side_resume_fixture.dart';
import 'side_fixture.dart';

void main() {
  late SideResumeFixture io;
  late Workbench w;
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

  Future<void> start(
    WidgetTester t, {
    bool temporary = false,
    double scale = 1,
  }) async {
    io = SideResumeFixture();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('独立主聊输入');
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.view.physicalSize = const Size(360, 780);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () {
                  final page = SidePage(SideSpace(w));
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(builder: (_) => page),
                  );
                },
                child: const Text('进入侧聊'),
              ),
            ),
          ),
        ),
      ),
    );
    await tap(t, find.text('进入侧聊'));
    if (temporary) await tap(t, find.text('临时侧聊'));
    await tap(t, find.text(temporary ? '临时验证方案' : io.title));
    await t.enterText(find.byType(TextField), '侧聊草稿');
    await t.pumpAndSettle();
    expect(find.byTooltip('返回主聊').hitTestable(), findsOneWidget);
  }

  Future<void> leave(WidgetTester t) async {
    await tap(t, find.byTooltip('返回主聊'));
    expect(find.text('进入侧聊'), findsOneWidget);
    expect(io.streams.any((c) => c.hasListener), false);
    io.calls.clear();
  }

  Future<void> finish(WidgetTester t) async {
    expect(io.writes, isEmpty);
    if (w.connected && w.selected?.id == first) expect(w.draft, '独立主聊输入');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    w.dispose();
    await io.shutdown();
  }

  for (final temporary in [true, false]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('return restores reading and draft once $temporary $scale', (
        t,
      ) async {
        await start(t, temporary: temporary, scale: scale);
        await t.drag(find.byType(CustomScrollView), const Offset(0, 540));
        await t.pumpAndSettle();
        final label = find
            .byWidgetPredicate(
              (v) => v is SelectableText && v.data?.startsWith('第 ') == true,
            )
            .hitTestable()
            .first;
        final value = t.widget<SelectableText>(label).data;
        final offset = t.getTopLeft(label).dy;
        await leave(t);
        io.extra = 7;
        io.title = '更新的标题';
        await tap(t, find.text('进入侧聊'));
        expect(t.widget<SelectableText>(label).data, value);
        expect(t.getTopLeft(label).dy, closeTo(offset, 1));
        expect(find.text('侧聊草稿'), findsOneWidget);
        if (!temporary) expect(find.text(io.title), findsOneWidget);
        final id = temporary ? SideFixture.temporary : SideFixture.saved;
        expect(io.calls.where((p) => p.contains('/$id/sync')), hasLength(1));
        await back(t);
        expect(find.byTooltip('刷新侧聊'), findsOneWidget);
        await tap(t, find.byTooltip('刷新侧聊'));
        await back(t);
        await tap(t, find.text('进入侧聊'));
        expect(find.byType(SideConversation), findsNothing);
        await finish(t);
      });
    }
    testWidgets('following after reopen $temporary', (t) async {
      await start(t, temporary: temporary);
      await leave(t);
      io.extra = 8;
      await tap(t, find.text('进入侧聊'));
      expect(find.byTooltip('回到底部'), findsNothing);
      expect(
        find.textContaining('第 147 条', findRichText: true),
        findsOneWidget,
      );
      await finish(t);
    });
  }

  for (final reason in [
    'missing',
    'expired',
    'archived',
    'type',
    'directory',
    'owner',
    'account',
    'provider',
    'auth',
    'runtime',
    'permission',
    'pending',
    'disconnect',
    'interrupted',
  ]) {
    testWidgets('reopen fails closed $reason', (t) async {
      await start(t, temporary: reason == 'expired');
      await leave(t);
      switch (reason) {
        case 'missing':
          io.children.remove(SideFixture.saved);
        case 'expired':
          io.children.remove(SideFixture.temporary);
        case 'archived':
          io.rowChanges = {'archived': true};
        case 'type':
          io.children[SideFixture.saved] = true;
        case 'directory':
          io.rowChanges = {'cwd': '/changed'};
        case 'owner':
        case 'provider':
        case 'auth':
          io.metaChanges = {reason: 'changed'};
        case 'account':
          io.childAccount = 'e' * 64;
        case 'runtime':
          io.metaChanges = {
            'access': {'runtime': 'different'},
          };
        case 'permission':
          io.permitted = false;
        case 'pending':
          io.vault['pending:${SideSpace(w).key}'] = 'unknown';
        case 'disconnect':
          await w.disconnect();
          await w.connect(machine);
        case 'interrupted':
          io.interrupted = true;
      }
      await tap(t, find.text('进入侧聊'));
      expect(find.byType(SideConversation), findsNothing);
      expect(find.text('侧聊草稿'), findsNothing);
      expect(find.byTooltip('刷新侧聊'), findsOneWidget);
      if (reason == 'pending') expect(find.text('核对上次侧聊操作'), findsOneWidget);
      if (reason == 'expired') expect(find.text('临时验证方案'), findsNothing);
      if (![
        'owner',
        'account',
        'provider',
        'auth',
        'runtime',
      ].contains(reason)) {
        expect(
          io.calls.any(
            (p) =>
                p.contains('/${SideFixture.saved}/sync') ||
                p.contains('/${SideFixture.temporary}/sync'),
          ),
          false,
        );
      }
      io.interrupted = false;
      await tap(t, find.byTooltip('刷新侧聊'));
      expect(find.byType(SideConversation), findsNothing);
      await finish(t);
    });
  }
  for (final cancel in ['pop', 'suspend', 'switch']) {
    testWidgets('late validation after $cancel cannot navigate', (t) async {
      await start(t);
      await leave(t);
      final gate = io.barrier = Completer<void>();
      await t.tap(find.text('进入侧聊'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(
        io.calls.any((p) => p.contains('/${SideFixture.saved}/sync')),
        true,
      );
      expect(find.text('侧聊草稿'), findsNothing);
      switch (cancel) {
        case 'pop':
          await back(t);
        case 'suspend':
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        case 'switch':
          await w.open(w.chats[1]);
      }
      gate.complete();
      if (cancel == 'suspend') {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
      await t.pumpAndSettle();
      expect(find.byType(SideConversation), findsNothing);
      expect(find.text('侧聊草稿'), findsNothing);
      await finish(t);
    });
  }
}
