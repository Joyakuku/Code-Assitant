import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'creation_fixture.dart';
import 'fixture.dart';

void main() {
  late Workbench w;
  late CreationFixture io;
  late ProviderContainer store;
  const selection = TextSelection(baseOffset: 3, extentOffset: 1);
  final capsule = find.byKey(const ValueKey('conversation-search'));
  final field = find.descendant(of: capsule, matching: find.byType(TextField));
  final create = find.widgetWithIcon(IconButton, Icons.edit_square);
  final drawer = find.byTooltip('对话列表');

  setUp(() async {
    io = CreationFixture();
    w = Workbench(io);
    store = ProviderContainer(
      overrides: [workbenchProvider.overrideWith((_) => w)],
    );
    await w.connect(machine);
    await w.edit('保留原稿', selection: selection);
  });

  tearDown(() async {
    store.dispose();
    await io.events.close();
  });

  Future<void> mount(
    WidgetTester t, {
    bool wide = false,
    bool large = false,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = wide ? const Size(960, 720) : const Size(320, 740);
    addTearDown(t.view.reset);
    if (large) {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
    }
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    final bar = find.byType(AppBar);
    expect(find.descendant(of: bar, matching: create), findsNothing);
    expect(
      find.descendant(of: bar, matching: find.text(w.selected!.title)),
      findsOneWidget,
    );
    expect(find.byTooltip('项目工作台'), findsNothing);
    expect(find.byTooltip('会话详情与工作区'), findsOneWidget);
    expect(find.byTooltip('搜索对话内容'), findsOneWidget);
    expect(drawer, wide ? findsNothing : findsOneWidget);
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  for (final wide in [false, true]) {
    testWidgets(
      wide
          ? 'wide sidebar keeps the query on cancel'
          : 'dark 200% drawer closes before creation and returns to the draft',
      (t) async {
        await mount(t, wide: wide, large: !wide);
        final page = Scaffold.of(t.element(find.byType(AppBar)));
        if (!wide) await tap(t, drawer);
        final colors = Theme.of(t.element(capsule)).colorScheme;
        expect(colors.brightness, wide ? Brightness.light : Brightness.dark);
        expect(t.widget<Material>(capsule).shape, isA<StadiumBorder>());
        expect(t.widget<TextField>(field).decoration!.hintText, '搜索对话');
        expect(
          find.descendant(
            of: field,
            matching: find.byIcon(Icons.search_rounded),
          ),
          findsOneWidget,
        );
        expect(find.descendant(of: capsule, matching: create), findsOneWidget);
        expect(find.byTooltip('新建对话'), findsOneWidget);
        expect(
          IconTheme.of(t.element(find.byIcon(Icons.edit_square))).color,
          colors.primary,
        );
        final divider = find.descendant(
          of: capsule,
          matching: find.byType(VerticalDivider),
        );
        final rect = t.getRect(create);
        expect(t.getSize(divider), const Size(1, 20));
        expect(t.getRect(field).right, t.getRect(divider).left);
        expect(rect.left, t.getRect(divider).right);
        expect(rect.right, t.getRect(capsule).right);
        expect(rect.width, greaterThanOrEqualTo(48));
        expect(rect.height, greaterThanOrEqualTo(48));
        await t.enterText(field, '接口');
        await t.pumpAndSettle();
        expect(t.getRect(create), rect);
        await tap(t, find.byTooltip('清除搜索'));
        expect(t.widget<TextField>(field).controller!.text, isEmpty);
        await t.enterText(field, '接口');
        await t.pumpAndSettle();
        await tap(t, create);
        expect(page.isDrawerOpen, isFalse);
        expect(find.text('独立对话'), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(page.isDrawerOpen, isFalse);
        expect(w.selected?.id, first);
        expect(w.draft, '保留原稿');
        expect(w.cursor, selection);
        expect(io.writes, isEmpty);
        if (wide) {
          expect(t.widget<TextField>(field).controller!.text, '接口');
        } else {
          expect(drawer.hitTestable(), findsOneWidget);
          expect(create, findsNothing);
        }
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('project selection survives disposal of the launching drawer', (
    t,
  ) async {
    await mount(t);
    await tap(t, drawer);
    await tap(t, create);
    await tap(t, find.text('/docs/Atlas'));
    await tap(t, find.text('创建'));
    expect(io.bodies.single['project'], 'proj-b');
    expect(io.orders, ['reserve', 'post', 'clear']);
    expect(w.selected?.id, second);
    expect(drawer.hitTestable(), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await w.disconnect();
  });

  testWidgets(
    'creation remains accessible for an unresolved receipt without replay',
    (t) async {
      await mount(t);
      io.lose = true;
      await tap(t, drawer);
      await tap(t, create);
      await tap(t, find.text('独立对话'));
      await tap(t, find.text('创建'));
      expect(io.orders, ['reserve', 'post']);
      await tap(t, drawer);
      await tap(t, create);
      expect(find.text('已核对会话列表'), findsOneWidget);
      expect(find.text('创建'), findsNothing);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(io.writes, hasLength(1));
      expect(w.selected?.id, first);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('capability and project locks disable the same button in place', (
    t,
  ) async {
    w.entry!.create = false;
    await mount(t, wide: true);
    final rect = t.getRect(create);
    expect(t.widget<IconButton>(create).onPressed, isNull);
    await tap(t, create);
    expect(io.projectReads, 0);
    w.entry!.create = true;
    await w.projectMutation(() async {});
    await t.pumpAndSettle();
    expect(t.widget<IconButton>(create).onPressed, isNotNull);
    final gate = Completer<void>();
    final pending = w.projectMutation(() => gate.future);
    await t.pump();
    expect(t.widget<IconButton>(create).onPressed, isNull);
    expect(t.getRect(create), rect);
    gate.complete();
    await pending;
    await t.pumpAndSettle();
    expect(t.widget<IconButton>(create).onPressed, isNotNull);
    expect(t.getRect(create), rect);
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
}
