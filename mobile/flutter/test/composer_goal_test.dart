import 'package:code_assistant/composer.dart';
import 'package:code_assistant/composer_goal.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';

class GoalFixture extends ControlFixture {
  bool permitted = true;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    final meta = obj(data['meta']);
    if (meta.containsKey('goalRuntimeAvailable')) {
      obj(meta['access'])['canUseGoal'] = permitted;
    }
    return data;
  }
}

void main() {
  late GoalFixture io;
  late Workbench w;
  late ProviderContainer store;
  setUp(() async {
    io = GoalFixture()..goalText = '原目标';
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
  final line = find.byType(GoalSummary);

  Future<void> mount(WidgetTester t, {bool large = false}) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    if (large) {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    }
    await w.refresh();
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder button) async {
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
  }

  testWidgets(
    'five states preserve one editor with long text, keyboard and large type',
    (t) async {
      io.goalText = '一段很长的目标😀\n' * 100;
      await mount(t, large: true);
      expect(line, findsNothing);
      await t.enterText(find.byType(TextField).last, '草稿');
      t.view.viewInsets = const FakeViewPadding(bottom: 220);
      for (final state in goalNames.keys) {
        io.goalStatus = state;
        await w.refresh();
        await t.pumpAndSettle();
        if (state == 'complete') {
          expect(line, findsNothing);
        } else {
          expect(find.text('目标 · ${goalNames[state]}'), findsOneWidget);
          expect(
            find.bySemanticsLabel('管理目标，${goalNames[state]}，${io.goalText}'),
            findsOneWidget,
          );
          final summary = t.widget<Text>(
            find.descendant(of: line, matching: find.byType(Text)).last,
          );
          expect(summary.maxLines, 1);
          expect(summary.overflow, TextOverflow.ellipsis);
        }
        expect(t.takeException(), isNull);
        expect(w.draft, '草稿');
        expect(find.byType(TextField), findsOneWidget);
      }
      expect(io.writes, isEmpty);
    },
  );

  testWidgets(
    'inspecting a goal restores the original editing selection and focus',
    (t) async {
      io.goalStatus = 'active';
      await mount(t);
      await t.enterText(find.byType(TextField).last, '输入框原文字');
      final field = t.widget<EditableText>(find.byType(EditableText).last);
      field.controller.selection = const TextSelection.collapsed(offset: 3);
      await t.pumpAndSettle();
      expect(field.focusNode.hasFocus, isTrue);
      await tap(t, line);
      await tap(t, find.byTooltip('关闭'));
      expect(field.controller.selection.baseOffset, 3);
      expect(field.focusNode.hasFocus, isTrue);
      expect(w.draft, '输入框原文字');
      expect(io.writes, isEmpty);
    },
  );
  testWidgets(
    'goal details preserve plan and draft and reject revoked access alone',
    (t) async {
      io.goalStatus = 'active';
      await w.edit('草稿');
      await w.configure(w.view!, w.generation, Composition(mode: 'plan'));
      await mount(t);
      final old = w.view!.proof;
      await tap(t, line);
      expect(find.text('暂停目标'), findsOneWidget);
      await tap(t, find.text('暂停目标'));
      io.permitted = false;
      await w.refresh();
      await t.pumpAndSettle();
      expect(w.view!.proof, isNot(old));
      await tap(t, find.text('暂停目标'));
      expect(line, findsNothing);
      expect(w.draft, '草稿');
      expect(w.composition.mode, 'plan');
      expect(io.writes, isEmpty);
    },
  );

  testWidgets(
    'paused goal indicates plain text conflict before editing, resume remains available',
    (t) async {
      io.goalStatus = 'paused';
      await w.changeQuotes(w.quotes.add('选区', 'source'), w.generation);
      await mount(t);
      await tap(t, line);
      expect(find.text(goalPlainText), findsOneWidget);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '保存修改'))
            .onPressed,
        isNull,
      );
      expect(
        t.widget<TextButton>(find.widgetWithText(TextButton, '继续执行')).onPressed,
        isNotNull,
      );
      await tap(t, find.byTooltip('关闭'));
      expect(w.quotes.items.single.text, '选区');
      expect(io.writes, isEmpty);
    },
  );

  testWidgets(
    'pause edits use existing command and never consume ordinary draft',
    (t) async {
      io.goalStatus = 'paused';
      await w.edit('未发送');
      await mount(t);
      await tap(t, line);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '保存修改'))
            .onPressed,
        isNull,
      );
      await t.enterText(find.byType(TextFormField), '更改后');
      await t.pumpAndSettle();
      expect(
        t.widget<TextButton>(find.widgetWithText(TextButton, '继续执行')).onPressed,
        isNull,
      );
      await tap(t, find.text('保存修改'));
      expect(io.writes, hasLength(1));
      expect(io.bodies.last['action'], 'edit');
      expect(io.goalText, '更改后');
      expect(w.draft, '未发送');
      await w.edit('/');
      await t.pumpAndSettle();
      expect(line, findsNothing);
    },
  );

  testWidgets(
    'unknown receipt keeps a verified summary and disables every change',
    (t) async {
      io.goalStatus = 'active';
      io.wrong = true;
      await mount(t);
      await w.act(w.view!, 'composer-action', {'action': 'pause'});
      await t.pumpAndSettle();
      expect(w.pending, isNotEmpty);
      await tap(t, line);
      expect(find.text('操作结果待核对，请先查看原目标'), findsOneWidget);
      expect(
        t.widget<TextButton>(find.widgetWithText(TextButton, '取消目标')).onPressed,
        isNull,
      );
      expect(io.writes, hasLength(1));
    },
  );
}
