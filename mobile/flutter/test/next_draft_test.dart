import 'dart:async';

import 'package:code_assistant/composer.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';

class _Delivery extends ControlFixture {
  Completer<void>? response;
  final clearingFiles = Completer<void>();
  Completer<void>? holdClear;
  @override
  Future<void> save(String name, String? value) async {
    if (name.startsWith('files:') && value == null && holdClear != null) {
      clearingFiles.complete();
      await holdClear!.future;
    }
    await super.save(name, value);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    if (body == null && path.contains('delivery')) await response?.future;
    return super.request(path, body);
  }
}

void main() {
  late Workbench w;
  late _Delivery io;
  late ProviderContainer container;
  const range = TextSelection(baseOffset: 3, extentOffset: 1);

  setUp(() async {
    io = _Delivery();
    container = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = container.read(workbenchProvider);
    await w.connect(machine);
  });

  Future<void> sendUnknown([Composition? original]) async {
    if (original != null) await w.configure(w.view!, w.generation, original);
    io.lose = true;
    await w.edit('上次发送');
    await w.act(w.view!, 'send');
    io.lose = false;
    expect(w.canCheckMessage, isTrue);
  }

  tearDown(() async {
    expect(io.writes, hasLength(1));
    container.dispose();
    await io.events.close();
  });

  Future<void> start(WidgetTester t, [Composition? original]) async {
    await sendUnknown(original);
    t.view.physicalSize = const Size(360, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const AssistantApp(),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('发送结果待确认'), findsOneWidget);
    expect(find.text('核对回执'), findsOneWidget);
    expect(w.draft, '上次发送');
    final field = find.byType(TextField).last;
    await t.enterText(field, '下一条消息');
    t.widget<TextField>(field).controller!.selection = range;
    expect(w.draft, '上次发送');
    expect(w.canSubmit, isFalse);
    expect(io.vault['draft:${w.draftKey}'], '上次发送');
  }

  testWidgets('a late receipt preserves typing and selection during lookup', (
    t,
  ) async {
    final options = Composition(
      mode: 'plan',
      selected: [Skill.parse(io.catalog.first)],
    );
    await start(t, options);
    expect(await w.checkMessage(), contains('未找到'));
    await t.pumpAndSettle();
    expect(w.draft, '上次发送');
    expect(w.session.editor.next.text, '下一条消息');
    expect(w.composition.encoded, options.encoded);
    io.receiptStatus = 'accepted';
    final gate = io.response = Completer<void>();
    final query = w.checkMessage();
    await t.pump();
    final field = find.byType(TextField).last;
    await t.enterText(field, '修改下一条');
    t.widget<TextField>(field).controller!.selection = range;
    gate.complete();
    await query;
    await t.pumpAndSettle();
    expect(w.pending, isEmpty);
    expect(w.composition.encoded, isNull);
    expect(io.vault['composition:${w.draftKey}'], isNull);
    expect(w.draft, '修改下一条');
    expect(w.cursor, range);
    expect(t.widget<TextField>(field).controller!.selection, range);
    expect(io.vault['draft:${w.draftKey}'], '修改下一条');
    expect(w.session.editor.next.text, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a negative receipt leaves the original and next text separate', (
    t,
  ) async {
    await start(t);
    io.receiptStatus = 'rejected';
    await w.checkMessage();
    await t.pumpAndSettle();
    expect(w.draft, '上次发送');
    expect(w.session.editor.next.text, '下一条消息');
    await t.tap(find.textContaining('下一条 ·'));
    await t.pumpAndSettle();
    final move = find.widgetWithText(TextButton, '放入空白输入框');
    expect(t.widget<TextButton>(move).onPressed, isNull);
    await t.enterText(find.byType(TextField).last, '');
    await t.pumpAndSettle();
    await t.tap(move);
    await t.pumpAndSettle();
    expect(w.draft, '下一条消息');
    expect(w.cursor, range);
    await t.pumpWidget(const SizedBox());
  });

  for (final rejected in [true, false]) {
    testWidgets(
      rejected
          ? 'a rejected draft with a selected skill cannot adopt the next message'
          : 'manual acknowledgement keeps the plan separate from the next message',
      (t) async {
        final original = rejected
            ? Composition(selected: [Skill.parse(io.catalog.first)])
            : Composition(mode: 'plan');
        await start(t, original);
        final next = w.session.editor.next;
        if (rejected) {
          expect(io.bodies.single['skills'], original.ids);
          io.receiptStatus = 'rejected';
          await w.checkMessage();
        } else {
          expect(io.bodies.single['workMode'], 'plan');
          await w.acknowledge();
        }
        await t.pumpAndSettle();
        expect(w.pending, isEmpty);
        expect(w.draft, '上次发送');
        await t.tap(find.textContaining('下一条 ·'));
        await t.pumpAndSettle();
        final field = find.byType(TextField).last;
        await t.enterText(field, '');
        await t.pumpAndSettle();
        final move = find.widgetWithText(TextButton, '放入空白输入框');
        expect(t.widget<TextButton>(move).onPressed, isNull);
        await w.useNextDraft(next);
        expect(w.draft, isEmpty);
        expect(w.composition.encoded, original.encoded);
        expect(io.vault['composition:${w.draftKey}'], original.encoded);
        expect(w.session.editor.next, same(next));
        expect(next.text, '下一条消息');
        expect(next.selection, range);
        // Removing the plan chip stores an explicit default, not a null mode.
        final chip = find.byTooltip(rejected ? '移除代码审查' : '移除计划模式');
        await t.ensureVisible(chip);
        await t.pumpAndSettle();
        await t.tap(chip);
        await t.pumpAndSettle();
        expect(w.composition.skills, isEmpty);
        expect(w.composition.mode, rejected ? null : 'default');
        final cleared = w.composition;
        final oldTap = t.widget<TextButton>(move).onPressed!;
        await w.configure(w.view!, w.generation, original);
        oldTap();
        await t.pumpAndSettle();
        expect(w.draft, isEmpty);
        expect(w.session.editor.next, same(next));
        expect(next.selection, range);
        await w.configure(w.view!, w.generation, cleared);
        await t.pumpAndSettle();
        await t.ensureVisible(move);
        await t.pumpAndSettle();
        await t.tap(move);
        await t.pumpAndSettle();
        expect(w.draft, '下一条消息');
        expect(w.cursor, range);
        expect(t.widget<TextField>(field).controller!.selection, range);
        expect(w.session.editor.next.text, isEmpty);
        await t.pumpWidget(const SizedBox());
      },
    );
  }

  test(
    'an inherited plan blocks a manual transfer until explicitly disabled',
    () async {
      io.mode = 'plan';
      await w.refresh(directory: false);
      await sendUnknown();
      expect(w.composition.mode, isNull);
      expect(io.bodies.single['workMode'], 'plan');
      final next = w.session.editor.next..change('下一条消息', range);
      await w.acknowledge();
      await w.edit('');
      await w.useNextDraft(next);
      expect(w.draft, isEmpty);
      expect(w.session.editor.next, same(next));
      expect(next.selection, range);
      await w.configure(w.view!, w.generation, Composition(mode: 'default'));
      await w.useNextDraft(next);
      expect(w.draft, '下一条消息');
      expect(w.cursor, range);
      expect(w.composition.mode, 'default');
    },
  );

  test(
    'pause after clearing the delivered text keeps the next document',
    () async {
      await sendUnknown();
      final next = w.session.editor.next..change('继续编辑', range);
      io.receiptStatus = 'accepted';
      final gate = io.holdClear = Completer<void>();
      final check = expectLater(w.checkMessage(), throwsStateError);
      await io.clearingFiles.future;
      expect(io.vault['draft:${w.draftKey}'], isNull);
      expect(w.draft, '上次发送');
      await w.disconnect(pause: true);
      gate.complete();
      await check;
      io.holdClear = null;
      await w.resumeSession();
      expect(w.draft, isEmpty);
      expect(w.session.editor.next, same(next));
      expect(w.canCheckMessage, isTrue);
      await w.checkMessage();
      expect(w.draft, '继续编辑');
      expect(w.cursor, range);
    },
  );

  test(
    'warm reading retains the next text only for the verified document',
    () async {
      await sendUnknown();
      final draft = w.session.editor.next..change('临时内容', range);
      await w.disconnect(pause: true);
      final local = w.displayReading!;
      expect(local.editable, isFalse);
      expect(local.writingNext, isTrue);
      expect(local.encoded, isNot(contains('临时内容')));
      await w.resumeSession();
      expect(w.session.editor.next, same(draft));
      expect(w.session.editor.next.selection, range);
      await w.choose(w.api.entries[1]);
      expect(w.session.editor.next.text, isEmpty);
      await w.useNextDraft(draft);
      expect(w.draft, isEmpty);
    },
  );
}
