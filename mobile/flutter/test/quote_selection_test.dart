import 'package:code_assistant/offline.dart';
import 'package:code_assistant/activity_copy.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_page.dart';
import 'archive_fixture.dart';
import 'package:code_assistant/transport.dart';
import 'process_fixture.dart';
import 'package:code_assistant/quote_bar.dart';
import 'package:code_assistant/quote_reading.dart';
import 'package:code_assistant/quote_selection.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'flow_fixture.dart';
import 'side_fixture.dart';
import 'side_reply_fixture.dart';

Future<void> tap(WidgetTester t, Finder button) async {
  await t.ensureVisible(button);
  await t.pumpAndSettle();
  await t.tap(button);
  await t.pumpAndSettle();
}

Future<void> select(
  WidgetTester t,
  String source, [
  TextSelection? selection,
]) async {
  final editor = find.byWidgetPredicate(
    (widget) => widget is EditableText && widget.controller.text == source,
  );
  expect(editor, findsOneWidget);
  await t.ensureVisible(editor);
  await t.pumpAndSettle();
  await t.longPress(editor);
  await t.pumpAndSettle();
  if (selection != null) {
    final field = t.state<EditableTextState>(editor);
    field.hideToolbar();
    field.userUpdateTextEditingValue(
      field.textEditingValue.copyWith(selection: selection),
      SelectionChangedCause.longPress,
    );
    await t.pumpAndSettle();
    field.showToolbar();
    await t.pumpAndSettle();
  }
}

void main() {
  late FlowFixture io;
  late Workbench w;
  late ProviderContainer store;
  setUp(() async {
    io = FlowFixture()..stage(count: 2, done: true);
    io.messages[0]['text'] = '这是问题';
    io.messages[2]['text'] = '检查**精确选区**，重复🌙重复';
    io.messages[3]['text'] = '```dart\nfinal n = 17;\n```';
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    store.dispose();
    await io.events.close();
  });
  Future<void> mount(WidgetTester t) async {
    t.view.physicalSize = const Size(430, 915);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
  }

  test(
    'reversed UTF-16 range distinguishes repeated text and rejects a split emoji or replacement',
    () {
      const text = '重复🌙重复';
      final moon = QuoteSlice(
        text,
        const TextSelection(baseOffset: 4, extentOffset: 2),
      );
      expect(moon.resolve(text), '🌙');
      expect(() => moon.resolve('重复🚀重复'), throwsStateError);
      for (final range in const [
        TextSelection(baseOffset: 3, extentOffset: 4),
        TextSelection(baseOffset: 2, extentOffset: 3),
        TextSelection(baseOffset: 2, extentOffset: 8),
        TextSelection.collapsed(offset: 4),
      ]) {
        expect(() => QuoteSlice(text, range).resolve(text), throwsStateError);
      }
    },
  );
  test(
    'a stale source cannot follow a branch or a same-length replacement',
    () async {
      final row = w.messages[2];
      final source = ReadingQuote(Reading(w, row));
      final selection = QuoteSlice(row['text']);
      io.messages[2] = {...row, 'text': '检查**精确字句**，重复🌙重复'};
      await w.refresh();
      await expectLater(source.save(selection), throwsStateError);
      await w.open(w.chats[1]);
      await expectLater(source.save(selection), throwsStateError);
      expect(w.quotes.items, isEmpty);
    },
  );
  test(
    'only the selected process field is read back from the bound step',
    () async {
      final reading = Reading(w, w.messages[1]);
      final row = io.steps[1];
      final origin = ProcessStepSource(reading, row, active: () => true);
      final source = ReadingQuote(
        reading,
        step: origin,
        part: ActivityPart.output,
      );
      await source.save(
        QuoteSlice('检查完成', const TextSelection(baseOffset: 4, extentOffset: 2)),
      );
      expect(w.quotes.items.single.text, '完成');
      await expectLater(
        source.save(QuoteSlice('cat lib/session_0.dart')),
        throwsStateError,
      );
      io.steps[1] = {...row, 'text': 'cat lib/session_0.dart\n\n同长变化'};
      await expectLater(source.save(QuoteSlice('检查完成')), throwsStateError);
      expect(w.quotes.items, hasLength(1));
    },
  );

  testWidgets(
    'no permanent quote, precisely selected Markdown and last removal',
    (t) async {
      await mount(t);
      expect(find.byIcon(Icons.format_quote_rounded), findsNothing);
      expect(find.byType(QuoteBar), findsNothing);
      expect(
        find.descendant(
          of: find.byTooltip('更多答复操作'),
          matching: find.byIcon(Icons.more_horiz),
        ),
        findsOneWidget,
      );
      await select(
        t,
        '检查精确选区，重复🌙重复',
        const TextSelection(baseOffset: 6, extentOffset: 2),
      );
      expect(w.quotes.items, isEmpty);
      await tap(t, find.text('引用所选文字'));
      expect(w.quotes.items.single.text, '精确选区');
      await tap(t, find.byTooltip('移除引用 1'));
      expect(find.byType(QuoteBar), findsNothing);
      expect(w.messageText, isEmpty);
    },
  );
  testWidgets(
    'source-only context actions exclude author, code decoration and adjacent prose',
    (t) async {
      await mount(t);
      await select(
        t,
        '这是问题',
        const TextSelection(baseOffset: 0, extentOffset: 4),
      );
      await tap(t, find.text('引用所选文字'));
      expect(w.quotes.items.single.text, '这是问题');
      await select(t, 'final n = 17;');
      await tap(t, find.text('引用代码'));
      expect(w.quotes.items.last.text, 'final n = 17;');
      expect(w.messageText, '> 这是问题\n\n> final n = 17;');
    },
  );
  testWidgets(
    'opening a command adds nothing, whole command and partial output are independent',
    (t) async {
      await mount(t);
      await tap(t, find.byKey(const ValueKey('展开思考与执行')));
      await tap(t, find.text('已运行 2 条命令'));
      await tap(t, find.text('cat lib/session_0.dart'));
      expect(find.text('命令详情'), findsOneWidget);
      expect(find.byIcon(Icons.format_quote_rounded), findsNothing);
      expect(w.quotes.items, isEmpty);
      await select(t, 'cat lib/session_0.dart');
      await tap(t, find.text('引用命令'));
      expect(w.quotes.items.single.text, 'cat lib/session_0.dart');
      expect(find.text('命令详情'), findsNothing);
      await tap(t, find.text('cat lib/session_0.dart').first);
      await select(
        t,
        '检查完成',
        const TextSelection(baseOffset: 2, extentOffset: 4),
      );
      await tap(t, find.text('引用所选文字'));
      expect(w.quotes.items.last.text, '完成');
      expect(find.text('命令详情'), findsNothing);
      expect(find.byType(QuoteBar), findsOneWidget);
    },
  );

  test(
    'a split command page rechecks original cursor and displayed offsets',
    () async {
      final port = ProcessFixture();
      final work = Workbench(port);
      addTearDown(() async {
        work.dispose();
        await port.events.close();
      });
      await work.connect(machine);
      final reading = Reading(work, work.messages[1]);
      final step = ProcessStepSource(reading, port.command, active: () => true);
      final page = await reading.body(port.command, 13, null);
      final source = ReadingQuote(
        reading,
        step: step,
        part: ActivityPart.output,
        page: page,
      );
      await source.save(
        QuoteSlice(
          '全部通过 🌙',
          const TextSelection(baseOffset: 7, extentOffset: 5),
        ),
      );
      expect(work.quotes.items.single.text, '🌙');
      port.bodyExtra = {'text': '\n全部通过 🚀'};
      await expectLater(source.save(QuoteSlice('全部通过 🌙')), throwsStateError);
      expect(work.quotes.items, hasLength(1));
      expect(port.writes, isEmpty);
    },
  );

  test(
    'saved command cannot reference another step or a different field',
    () async {
      final port = ProcessFixture();
      final work = Workbench(port);
      addTearDown(() async {
        work.dispose();
        await port.events.close();
      });
      await work.connect(machine);
      final host = work.host;
      await OfflineCapture(
        work,
      ).capture(history: false, processes: true, progress: (_) {});
      await work.disconnect();
      port.calls.clear();
      final shelf = (await work.library.shelf(host))!;
      final entry = (await shelf.list()).single;
      final saved = await shelf.read(entry);
      final root = saved.messages.singleWhere((m) => m['key'] == 'process-abc');
      final command = rows(root['steps']).first;
      bool local() => !work.connected;
      Future<void> quote(Json step, ActivityPart part, QuoteSlice slice) async {
        final editor = await shelf.beginEdit(entry, disconnected: local);
        await shelf.quoteActivity(
          editor,
          root,
          step,
          part,
          slice,
          disconnected: local,
        );
      }

      await quote(command, ActivityPart.input, QuoteSlice('flutter test'));
      await quote(
        command,
        ActivityPart.output,
        QuoteSlice(
          '全部通过 🌙',
          const TextSelection(baseOffset: 5, extentOffset: 7),
        ),
      );
      await expectLater(
        quote(
          {...command, 'key': 'pic'},
          ActivityPart.input,
          QuoteSlice('flutter test'),
        ),
        throwsStateError,
      );
      await expectLater(
        quote(command, ActivityPart.output, QuoteSlice('flutter test')),
        throwsStateError,
      );
      final savedDraft = await shelf.draft(entry);
      expect(savedDraft.quotes.items.map((q) => q.text), [
        'flutter test',
        '🌙',
      ]);
      expect(port.calls, isEmpty);
      expect(port.writes, isEmpty);
    },
  );

  testWidgets('saved native selection uses local storage and no network', (
    t,
  ) async {
    final port = _Archive();
    port.messages.last['text'] = '离线测试🌙';
    final work = Workbench(port);
    try {
      await work.connect(machine);
      final host = work.host;
      await OfflineCapture(work).capture(history: false, progress: (_) {});
      await work.disconnect();
      port.calls.clear();
      final shelf = (await work.library.shelf(host))!;
      final entry = (await shelf.list()).single;
      await t.pumpWidget(
        MaterialApp(home: OfflinePage(work, host, null, work.connection)),
      );
      await t.pumpAndSettle();
      await tap(t, find.text(entry.title));
      expect(find.byTooltip('引用到本机草稿'), findsNothing);
      await select(
        t,
        '离线测试🌙',
        const TextSelection(baseOffset: 4, extentOffset: 6),
      );
      await tap(t, find.text('引用所选文字'));
      final draft = await shelf.draft(entry);
      expect(draft.quotes.items.single.text, '🌙');
      expect(port.calls, isEmpty);
      expect(port.writes, isEmpty);
    } finally {
      await t.pumpWidget(const SizedBox());
      work.dispose();
      await port.events.close();
    }
  });

  testWidgets(
    'selected answer fork requires the same verified point and confirmation',
    (t) async {
      io.messages.last = {
        ...io.messages.last,
        'forkable': true,
        'key': '${'d' * 24}-2',
      };
      await w.refresh();
      await mount(t);
      await tap(t, find.byTooltip('更多答复操作'));
      await tap(t, find.text('从答复新建分支'));
      expect(find.text('从选中的答复创建独立对话，原对话将保留。'), findsOneWidget);
      await tap(t, find.text('取消'));
      await tap(t, find.byTooltip('更多答复操作'));
      io.messages.last = {...io.messages.last, 'version': 'f' * 24};
      await tap(t, find.text('从答复新建分支'));
      expect(find.text('所选答复已变化，请重新打开'), findsOneWidget);
      expect(io.writes, isEmpty);
    },
  );

  testWidgets('side native selection never changes parent editor', (t) async {
    final port = SideReplyFixture()
      ..firstPart = '临时选区'
      ..lastPart = '在这里';
    final work = Workbench(port);
    await work.connect(machine);
    await work.edit('主聊原稿');
    final space = SideSpace(work);
    final reader = SideReader(
      space,
      (await space.directory()).find(SideFixture.temporary)!,
    );
    await reader.refresh();
    await t.pumpWidget(MaterialApp(home: SideConversation(reader)));
    await t.pumpAndSettle();
    await select(
      t,
      '临时选区在这里',
      const TextSelection(baseOffset: 2, extentOffset: 4),
    );
    await tap(t, find.text('引用所选文字'));
    expect(reader.quotes.items.single.text, '选区');
    expect(work.messageText, '主聊原稿');
    expect(port.vault['quotes:${reader.key}'], isNull);
    expect(port.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
    work.dispose();
    await port.events.close();
    await port.ledger.events.close();
  });
}

class _Archive extends ArchiveFixture implements DeviceVerification {
  @override
  Future<bool> verifyDevice() async => true;
}
