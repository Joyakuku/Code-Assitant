import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/workspace_drawer.dart';
import 'package:code_assistant/project_page.dart';
import 'package:code_assistant/side_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'side_fixture.dart';
import 'deep_fixture.dart';
import 'project_fixture.dart';

void main() {
  late Workbench w;
  Future<void> start(
    WidgetTester t,
    Fixture io, {
    Size size = const Size(390, 844),
    double scale = 1,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    addTearDown(store.dispose);
    w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('保留输入');
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    io.calls.clear();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f.hitTestable());
    await t.pumpAndSettle();
  }

  Future<void> end(WidgetTester t, Fixture io) async {
    expect(t.takeException(), isNull);
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
    await w.disconnect();
    await io.events.close();
  }

  testWidgets(
    'short drag reverses, full drag opens, back closes without network or draft loss',
    (t) async {
      final io = SideFixture();
      await start(t, io);
      await t.dragFrom(const Offset(365, 360), const Offset(-20, 1));
      await t.pumpAndSettle();
      expect(find.text('工作区'), findsNothing);
      await t.dragFrom(const Offset(365, 360), const Offset(-291, 1));
      await t.pumpAndSettle();
      for (final title in ['侧聊', '项目终端', '子智能体', '项目文件', 'Git 变更', '会话详情']) {
        expect(find.text(title), findsOneWidget);
      }
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('工作区'), findsNothing);
      expect(io.calls, isEmpty);
      expect(w.draft, '保留输入');
      await end(t, io);
    },
  );
  for (final size in [const Size(360, 780), const Size(1000, 790)]) {
    testWidgets('title opens accessible workspace at 200% in $size', (t) async {
      final io = Fixture();
      await start(t, io, size: size, scale: 2);
      await tap(t, find.byTooltip('会话详情与工作区'));
      final button = find.text('会话详情');
      final view = find
          .descendant(
            of: find.byType(WorkspaceDrawer),
            matching: find.byType(Scrollable),
          )
          .first;
      await t.scrollUntilVisible(button, 220, scrollable: view);
      await t.pumpAndSettle();
      expect(button.hitTestable(), findsOneWidget);
      await tap(t, button);
      final copy = find.byTooltip('复制会话 ID');
      await t.scrollUntilVisible(copy, 180, scrollable: view);
      expect(copy.hitTestable(), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.dragFrom(Offset(size.width - 205, 300), const Offset(390, 0));
      await t.pumpAndSettle();
      expect(find.text('工作区'), findsNothing);
      expect(io.calls, isEmpty);
      await end(t, io);
    });
  }
  testWidgets('side panel opens explicitly and returns to main draft', (
    t,
  ) async {
    final io = SideFixture();
    await start(t, io);
    await tap(t, find.byTooltip('会话详情与工作区'));
    await tap(t, find.text('侧聊'));
    expect(find.byType(SidePage), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('工作区'), findsNothing);
    expect(w.draft, '保留输入');
    await end(t, io);
  });
  testWidgets('git shortcut goes directly to status', (t) async {
    final io = ProjectFixture();
    await start(t, io);
    await tap(t, find.byTooltip('会话详情与工作区'));
    await tap(t, find.text('Git 变更'));
    expect(find.byType(ProjectPage), findsOneWidget);
    expect(io.calls.any((p) => p.contains('git-status')), isTrue);
    expect(
      t.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
    await end(t, io);
  });
  testWidgets('expired target cannot open tools after changing chats', (
    t,
  ) async {
    final io = Fixture();
    await start(t, io);
    final target = WorkspaceTarget(w);
    await tap(t, find.byTooltip('会话详情与工作区'));
    await w.open(w.chats[1]);
    await t.pumpAndSettle();
    expect(WorkspaceTool.values.where(target.allows), isEmpty);
    expect(find.text('项目终端'), findsNothing);
    target.launch(t.element(find.byType(Home)), WorkspaceTool.files);
    await t.pumpAndSettle();
    expect(find.byType(ProjectPage), findsNothing);
    await end(t, io);
  });
  testWidgets('DeepSeek only exposes supported tools', (t) async {
    final io = DeepFixture();
    await start(t, io);
    await w.choose(w.api.entries.firstWhere((e) => e.deep));
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('会话详情与工作区'));
    expect(find.text('后台任务'), findsOneWidget);
    expect(find.text('项目终端'), findsNothing);
    expect(find.text('侧聊'), findsNothing);
    expect(find.byTooltip('复制会话链接'), findsNothing);
    await end(t, io);
  });
}
