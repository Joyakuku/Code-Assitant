import 'package:code_assistant/composer.dart';
import 'dart:convert';
import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/answers.dart';
import 'package:code_assistant/draft_quotes.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'control_fixture.dart';
import 'side_fixture.dart';
import 'side_reply_fixture.dart';
import 'reply_fixture.dart';

class SlowQuotes extends ControlFixture {
  Completer<void>? gate;
  bool fail = false;
  @override
  Future<void> save(String name, String? value) async {
    if (name.startsWith('quotes:')) {
      await gate?.future;
      if (fail) throw StateError('disk');
    }
    await super.save(name, value);
  }
}

void main() {
  const empty = DraftQuotes.empty();
  test('literal Markdown remains untouched until delivery', () {
    final q = empty.add('ab\n\n> nested', '1').add('🐾\n', '2');
    expect(q.message('  x  '), '> ab\n> \n> > nested\n\n> 🐾\n> \n\n  x  ');
    expect(q.message(''), '> ab\n> \n> > nested\n\n> 🐾\n> ');
    expect(q.message('正文').length, q.lengthWith('正文'));
    expect(DraftQuotes.restore(q.encoded).encoded, q.encoded);
    expect(empty.message('> manual'), '> manual');
    expect(DraftQuotes.restore(null).encoded, isNull);
  });
  test('eight quotes, stable identity even when text repeats', () {
    var q = empty;
    for (var i = 0; i < 8; i++) {
      q = q.add('same', '$i');
    }
    final removed = q.items[3];
    expect(() => q.add('ninth', ''), throwsStateError);
    q = q.remove(removed);
    expect(q.items.map((v) => v.source), ['0', '1', '2', '4', '5', '6', '7']);
    expect(() => q.remove(removed), throwsStateError);
    expect(q.add('new', 'x' * 501).items.last.source, isEmpty);
  });
  for (final text in ['', '  \n\t', 'x' * 100001]) {
    test(
      'invalid length ${text.length}',
      () => expect(() => empty.add(text, ''), throwsStateError),
    );
  }
  for (final (i, value) in [
    'bad',
    '{}',
    '[]',
    '{"version":2,"items":[]}',
    jsonEncode({
      'version': 1,
      'items': List.filled(9, {'text': 'x', 'source': ''}),
    }),
    '{"version":1,"items":[false]}',
    '{"version":1,"items":[{"text":" ","source":""}]}',
  ].indexed) {
    test(
      'reject damaged quote record $i',
      () => expect(() => DraftQuotes.restore(value), throwsA(anything)),
    );
  }
  test(
    'rendered length includes all prefixes, separators and surrogate pairs',
    () {
      final q = empty.add('🌙' * 49999, '');
      expect(q.fits(''), isTrue);
      expect(q.fits('a'), isFalse);
      expect(empty.add('x' * 100000, '').fits(''), isFalse);
      expect(empty.add('x\n' * 25001, '').fits(''), isFalse);
    },
  );
  group('main', () {
    late SlowQuotes io;
    late Workbench w;
    setUp(() async {
      io = SlowQuotes();
      w = Workbench(io);
      await w.connect(machine);
    });
    tearDown(() async {
      w.dispose();
      await io.events.close();
    });
    Future<void> add(String s) => quoteText(w, w.generation, s, source: 'test');
    test('isolation and recovery preserve handwritten text', () async {
      await w.edit('> 原草稿');
      await add('one');
      await add('two');
      final chat = w.selected!;
      await w.open(w.chats.last);
      expect(w.quotes.items, isEmpty);
      await w.open(chat);
      expect(w.messageText, '> one\n\n> two\n\n> 原草稿');
      await w.changeQuotes(w.quotes.remove(w.quotes.items.first), w.generation);
      await w.disconnect();
      await w.connect(machine);
      expect(w.messageText, '> two\n\n> 原草稿');
      expect(io.writes, isEmpty);
    });
    test('a delayed save cannot install on another conversation', () async {
      io.gate = Completer();
      final saving = expectLater(add('private'), throwsStateError);
      await w.open(w.chats.last);
      io.gate!.complete();
      await saving;
      expect(w.quotes.items, isEmpty);
      expect(w.draft, isEmpty);
    });
    test('storage failure leaves previous quote list intact', () async {
      await add('original');
      io.fail = true;
      await expectLater(add('second'), throwsStateError);
      expect(w.messageText, '> original');
      expect(w.projectBusy, isFalse);
    });
    test('quote mutation cannot race another write or send', () async {
      io.gate = Completer();
      final saving = add('first');
      await expectLater(add('second'), throwsStateError);
      expect(await w.act(w.view!, 'send'), isFalse);
      io.gate!.complete();
      await saving;
      expect(io.writes, isEmpty);
    });
    test(
      'oversize body can be repaired without losing the raw draft',
      () async {
        await w.edit('正文');
        await add('x' * 100000);
        expect(w.canSubmit, isFalse);
        expect(w.readyDraft, isFalse);
        expect(await w.act(w.view!, 'send'), isFalse);
        await w.changeQuotes(
          w.quotes.remove(w.quotes.items.first),
          w.generation,
        );
        expect(w.canSubmit, isTrue);
        expect(w.draft, '正文');
        expect(io.writes, isEmpty);
      },
    );
    test(
      'a command cannot become ordinary text when quotes precede it',
      () async {
        await add('x');
        await w.edit('/new');
        expect(w.canSubmit, isFalse);
        expect(await w.act(w.view!, 'send'), isFalse);
        expect(io.writes, isEmpty);
      },
    );

    test('quoted draft cannot silently become a text-only goal', () async {
      await add('原文');
      await w.edit('/goal test');
      expect(w.view!.commands, contains('create'));
      expect(
        await w.act(w.view!, 'composer-action', {
          'action': 'create',
          'objective': 'test',
        }),
        isFalse,
      );
      expect(io.writes, isEmpty);
      expect(w.quotes.items.single.text, '原文');
    });
    test('stale identity cannot remove or load previous quotes', () async {
      final ticket = w.generation;
      await add('留给原账号');
      io.account = 'f' * 64;
      await w.refresh();
      await expectLater(w.changeQuotes(empty, ticket), throwsStateError);
      expect(w.quotes.items, isEmpty);
      expect(io.writes, isEmpty);
    });
    test(
      'DeepSeek text keeps its original quote delivery capability',
      () async {
        await w.choose(w.api.entries.singleWhere((e) => e.deep));
        await add('独立引用');
        await w.edit('提问');
        expect(await w.act(w.view!, 'send'), isTrue);
        expect(io.bodies.last['text'], '> 独立引用\n\n提问');
        expect(w.quotes.items, isEmpty);
      },
    );
    for (final mode in ['send', 'queue', 'steer']) {
      test('quote only $mode uses a single text payload', () async {
        io.active = mode != 'send';
        await w.refresh();
        await add('a\nb');
        expect(w.readyDraft, isTrue);
        expect(await w.act(w.view!, mode), isTrue);
        expect(io.bodies.single['text'], '> a\n> b');
        expect(io.bodies.single.containsKey('quotes'), isFalse);
        expect(w.quotes.items, isEmpty);
        expect(io.vault['quotes:${w.draftKey}'], isNull);
      });
      test(
        'unknown $mode keeps quotes until accepted without replay',
        () async {
          io.active = mode != 'send';
          await w.refresh();
          await add('pending');
          await w.edit('ask');
          io.lose = true;
          await w.act(w.view!, mode);
          expect(w.pending, isNotEmpty);
          await expectLater(add('blocked'), throwsStateError);
          io.lose = false;
          await w.disconnect();
          await w.connect(machine);
          expect(w.messageText, '> pending\n\nask');
          io.receiptStatus = mode == 'queue' ? 'queued' : 'accepted';
          await w.checkMessage();
          expect(w.messageText, isEmpty);
          expect(io.writes, hasLength(1));
        },
      );
    }
  });
  for (final id in [SideFixture.saved, SideFixture.temporary]) {
    for (final mode in ['send', 'queue', 'steer']) {
      test('side $id quote-only $mode isolated and cleared', () async {
        final io = SideReplyFixture();
        final w = Workbench(io);
        addTearDown(() async {
          w.dispose();
          await io.events.close();
          await io.ledger.events.close();
        });
        await w.connect(machine);
        await quoteText(w, w.generation, 'root');
        final space = SideSpace(w);
        final r = SideReader(space, (await space.directory()).find(id)!);
        await r.refresh();
        final answer = r.answers.values.single;
        await r.quote(
          '建议',
          answer: answer,
          selection: const TextSelection(baseOffset: 0, extentOffset: 2),
        );
        await r.quote(
          '当前对话',
          answer: answer,
          selection: const TextSelection(baseOffset: 5, extentOffset: 9),
        );
        await r.removeQuote(r.quotes.items.last);
        if (id == SideFixture.temporary) {
          expect(io.vault.values.join(), isNot(contains('"text":"建议"')));
        }
        io.live = mode != 'send';
        await r.refresh();
        await r.act(r.view!, mode);
        expect(io.bodies.last['text'], '> 建议');
        expect(w.messageText, '> root');
        expect(r.messageText, isEmpty);
        expect(w.temporaryDrafts['quotes:${r.key}'], isNull);
        expect(io.vault['quotes:${r.key}'], isNull);
      });
    }
  }
  testWidgets(
    'large type on phone, reading and removing a quote preserves cursor',
    (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      t.view.physicalSize = const Size(360, 720);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final io = ReplyFixture()..sample();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('输入不中断');
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      final c = t.widget<TextField>(find.byType(TextField).last).controller!;
      c.selection = const TextSelection.collapsed(offset: 2);
      await quoteText(w, w.generation, '👩🏽‍💻' * 1000);
      await t.pumpAndSettle();
      expect(c.selection.baseOffset, 2);
      await t.tap(find.byTooltip('查看引用 1'));
      await t.pumpAndSettle();
      expect(find.text('引用 1 / 1'), findsOneWidget);
      await t.tap(find.byTooltip('收起引用'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('移除引用 1'));
      await t.pumpAndSettle();
      expect(c.text, '输入不中断');
      expect(w.quotes.items, isEmpty);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      store.dispose();
      await io.events.close();
    },
  );
}
