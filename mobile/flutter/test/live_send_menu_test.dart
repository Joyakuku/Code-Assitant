import 'package:code_assistant/composer.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/queue_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'control_fixture.dart';
import 'fixture.dart';

void main() {
  late ControlFixture io;
  late Workbench w;
  late ProviderContainer store;
  setUp(() async {
    io = ControlFixture()..active = true;
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
  });
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });
  Future<void> mount(WidgetTester t) async {
    t.view.physicalSize = const Size(360, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets('stop and a disabled arrow coexist on an active empty task', (
    t,
  ) async {
    await mount(t);
    expect(find.byTooltip('停止任务'), findsOneWidget);
    expect(find.byTooltip('发送或排队'), findsOneWidget);
    expect(find.text('排队发送'), findsNothing);
    expect(find.text('补充任务'), findsNothing);
    expect(canOfferLiveSend(w, w.view!), isFalse);
    await w.edit('/plan');
    await t.pumpAndSettle();
    expect(canOfferLiveSend(w, w.view!), isFalse);
    await w.edit('用例');
    expect(canOfferLiveSend(w, w.view!), isTrue);
    w.projectBusy = true;
    expect(canOfferLiveSend(w, w.view!), isFalse);
    w.projectBusy = false;
    expect(io.writes, isEmpty);
  });

  for (final mode in ['queue', 'steer', 'local']) {
    testWidgets('one explicit active task selection for $mode', (t) async {
      await w.edit('只处理当前草稿');
      await mount(t);
      await tap(t, find.byTooltip('发送或排队'));
      expect(find.text('发送方式'), findsOneWidget);
      expect(io.writes, isEmpty);
      if (mode == 'local') {
        await tap(t, find.text('存入待发'));
        expect(w.outbox.items, hasLength(1));
        expect(w.draft, isEmpty);
        expect(io.writes, isEmpty);
        return;
      }
      await tap(t, find.text(mode == 'queue' ? '加入消息队列' : '引导当前任务'));
      expect(io.writes, isEmpty);
      await tap(t, find.text(mode == 'queue' ? '加入队列' : '立即补充'));
      expect(io.writes, hasLength(1));
      expect(io.bodies.single['mode'], mode);
      expect(io.bodies.single['text'], '只处理当前草稿');
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('a changed draft invalidates a queued confirmation', (t) async {
    await w.edit('原稿');
    await mount(t);
    await tap(t, find.byTooltip('发送或排队'));
    await tap(t, find.text('加入消息队列'));
    await w.edit('新稿');
    await tap(t, find.text('加入队列'));
    expect(w.draft, '新稿');
    expect(io.writes, isEmpty);
  });

  testWidgets('plan mode cannot steer or drop work mode when stored locally', (
    t,
  ) async {
    await w.configure(w.view!, w.generation, Composition(mode: 'plan'));
    await w.edit('核对计划');
    await mount(t);
    await tap(t, find.byTooltip('发送或排队'));
    expect(find.text('引导当前任务'), findsNothing);
    expect(find.text('存入待发'), findsNothing);
    expect(find.text('加入消息队列'), findsOneWidget);
    expect(io.writes, isEmpty);
  });
}
