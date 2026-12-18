import 'package:code_assistant/composer.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';

class PausingVault extends ControlFixture {
  Future<void> Function()? onMarker;
  @override
  Future<void> save(String name, String? value) async {
    await super.save(name, value);
    if (name.startsWith('pending:') && value != null) await onMarker?.call();
  }
}

void main() {
  late PausingVault io;
  late Workbench w;
  late ProviderContainer store;
  setUp(() async {
    io = PausingVault();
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
  Future<void> mount(WidgetTester t, {bool large = false}) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    if (large) {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    }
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

  test('switch during vault save leaves no undispatched receipt', () async {
    await w.edit('未发送');
    io.onMarker = () => w.open(w.chats[1]);
    await w.act(w.view!, 'send');
    expect(io.writes, isEmpty);
    expect(io.vault.keys.where((k) => k.startsWith('pending:')), isEmpty);
    expect(w.draft, isEmpty);
    await w.open(w.chats.first);
    expect(w.draft, '未发送');
  });
  test('two revoked options can be removed individually', () async {
    await w.configure(
      w.view!,
      w.generation,
      Composition(mode: 'plan', selected: [Skill.parse(io.catalog.first)]),
    );
    io.planEnabled = io.skillsEnabled = false;
    await w.refresh();
    await w.configure(
      w.view!,
      w.generation,
      Composition(mode: 'default', selected: w.composition.skills),
    );
    await w.configure(w.view!, w.generation, Composition(mode: 'default'));
    expect(w.composition.available(w.view!), isTrue);
  });
  testWidgets(
    'keyboard, 200% text, chips and multiline input still allow sending',
    (t) async {
      await w.configure(
        w.view!,
        w.generation,
        Composition(mode: 'plan', selected: [Skill.parse(io.catalog.first)]),
      );
      await w.attachReference(w.view!, 'lib', true);
      await mount(t, large: true);
      await t.enterText(find.byType(TextField).last, '第一行\n第二行\n第三行\n第四行\n第五行');
      t.view.viewInsets = const FakeViewPadding(bottom: 310);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await tap(t, find.byTooltip('发送'));
      expect(io.bodies.last['workMode'], 'plan');
      expect(io.bodies.last['references'], hasLength(1));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('command arguments are consumed once, paths remain text', (
    t,
  ) async {
    await mount(t);
    await w.edit('/plan/src');
    await t.pumpAndSettle();
    expect(find.byTooltip('打开指令'), findsNothing);
    await w.edit('/plan 写测试');
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('打开指令'));
    expect(w.draft, '写测试');
    expect(w.composition.plan(w.view!), isTrue);
    await w.edit('/skills 测试用例');
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('打开指令'));
    await tap(t, find.widgetWithText(CheckboxListTile, '测试用例'));
    await tap(t, find.text('完成'));
    expect(w.draft, isEmpty);
    await w.edit('/goal 验证计划');
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('打开指令'));
    expect(find.text('目标只支持纯文本，请先处理引用、附件和技能'), findsOneWidget);
    expect(w.composition.skills, hasLength(1));
    expect(w.draft, '/goal 验证计划');
    expect(io.writes, isEmpty);
    await w.configure(w.view!, w.generation, Composition(mode: 'plan'));
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('打开指令'));
    await tap(t, find.text('取消'));
    expect(w.draft, '/goal 验证计划');
    await tap(t, find.byTooltip('打开指令'));
    await tap(t, find.text('创建并开始'));
    expect(w.draft, isEmpty);
    expect(io.goalText, '验证计划');
    expect(io.writes, hasLength(1));
  });
  testWidgets('recognized command during run keeps Stop and hides live sends', (
    t,
  ) async {
    io.active = true;
    await w.refresh();
    await w.edit('/plan');
    await mount(t);
    expect(find.byTooltip('停止任务'), findsOneWidget);
    expect(find.text('排队发送'), findsNothing);
    expect(find.text('补充任务'), findsNothing);
    await tap(t, find.text('/plan · 计划模式'));
    expect(w.composition.mode, 'plan');
    expect(io.writes, isEmpty);
  });
  testWidgets(
    'edited plan requires second confirmation and revalidates version',
    (t) async {
      io.proposal = '旧计划';
      io.mode = 'plan';
      await w.refresh();
      await mount(t);
      for (final expired in [true, false]) {
        await tap(t, find.text('查看计划'));
        await t.enterText(find.byType(TextFormField).last, '新计划');
        await t.pumpAndSettle();
        await tap(t, find.text('执行编辑后的计划'));
        expect(io.writes, isEmpty);
        if (expired) io.version = '9' * 24;
        await tap(t, find.text('开始执行'));
        expect(io.writes, hasLength(expired ? 0 : 1));
      }
      expect(io.bodies.last['response']['planContent'], '新计划');
    },
  );
}
