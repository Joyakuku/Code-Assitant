import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/answers.dart';
import 'package:code_assistant/composer.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_draft.dart';
import 'package:code_assistant/outbox.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'fixture.dart';

class MailFixture extends ArchiveFixture {
  bool fail = false;
  Json pre = {}, post = {};
  @override
  Future<bool> replaceDraft(
    Map<String, String?> expected,
    Map<String, String?> changes,
  ) async {
    if (fail) throw StateError('disk');
    return super.replaceDraft(expected, changes);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    if (path.contains('/delivery')) data.addAll(body == null ? pre : post);
    return data;
  }
}

void main() {
  const empty = Outbox.empty();
  for (final (i, text) in [
    '',
    ' \n',
    '/',
    '/new',
    '/plan 42',
    '🚀' * 50001,
  ].indexed) {
    test(
      'invalid message $i',
      () => expect(() => empty.add(text), throwsStateError),
    );
  }
  test('round trip two identical messages with independent identity', () {
    final box = empty.add('🚀' * 50000).add('🚀' * 50000);
    final restored = Outbox.restore(box.raw);
    expect(restored.items.map((m) => m.id), box.items.map((m) => m.id));
    expect(restored.items.first.id, isNot(restored.items.last.id));
    expect(restored.items.last.text.length, 100000);
    expect(() => restored.amend(box.items.first, null), throwsStateError);
  });
  test('capacity and length are bounded without evicting older messages', () {
    var b = empty;
    for (var i = 0; i < 100; i++) {
      b = b.add('$i');
    }
    expect(() => b.add('101'), throwsStateError);
    expect(b.items.first.text, '0');
    expect(
      () => empty.add('\u0000' * 100000).add('\u0000' * 100000),
      throwsStateError,
    );
  });
  for (final issue in [
    'version',
    'extra',
    'id',
    'duplicate',
    'text',
    'state',
    'secondChecking',
    'revision',
  ]) {
    test('damaged record blocked $issue', () {
      final row = jsonDecode(empty.add('a').add('b').raw!);
      final a = row['items'][0], b = row['items'][1];
      switch (issue) {
        case 'version':
          row['version'] = 2;
        case 'extra':
          a['files'] = [];
        case 'id':
          a['id'] = 'x';
        case 'duplicate':
          b['id'] = a['id'];
        case 'text':
          a['text'] = '/goal';
        case 'state':
          a['state'] = 'unknown';
        case 'secondChecking':
          b['state'] = 'checking';
        case 'revision':
          row.remove('revision');
      }
      final box = Outbox.restore(jsonEncode(row));
      expect(box.damaged, isTrue);
      expect(box.occupied, isTrue);
      expect(() => box.add('a'), throwsStateError);
    });
  }
  late MailFixture io;
  late Workbench w;
  late ProviderContainer store;
  setUp(() async {
    io = MailFixture();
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
  Future<void> add(String text) async {
    await w.edit(text);
    await w.storeMessage(w.generation, w.outbox);
  }

  Future<String> send({bool check = false, int at = 0, bool visible = true}) =>
      w.deliverMail(
        w.generation,
        w.view!,
        w.outbox,
        w.outbox.items[at],
        checkOnly: check,
        visible: () => visible,
      );
  test('stored quotes move once, draft isolated and FIFO enforced', () async {
    await quoteText(w, w.generation, 'a\nb');
    await add('one');
    expect(w.messageText, isEmpty);
    expect(io.vault['quotes:${w.draftKey}'], isNull);
    await add('two');
    await w.edit('third');
    expect(w.canSubmit, isFalse);
    expect(await w.act(w.view!, 'send'), isFalse);
    await expectLater(send(at: 1), throwsStateError);
    expect(io.writes, isEmpty);
    final id = w.outbox.items.first.id;
    await send();
    expect(io.bodies.single['id'], id);
    expect(io.bodies.single['text'], '> a\n> b\n\none');
    expect(w.outbox.items.single.text, 'two');
    expect(w.draft, 'third');
    await send();
    expect(io.writes.length, 2);
    expect(w.canSubmit, isTrue);
    expect(io.vault['outbox:${w.draftKey}'], isNull);
  });
  test('plan, skills, file and reserved command stay in draft', () async {
    await w.edit('hello');
    w.composition = Composition(mode: 'plan');
    expect(w.canStoreMessage, isFalse);
    w.composition = Composition(selected: [Skill('a' * 64, 'example')]);
    expect(w.canStoreMessage, isFalse);
    w.composition = Composition();
    await w.attachReference(w.view!, 'README.md', false);
    expect(w.canStoreMessage, isFalse);
    await expectLater(w.storeMessage(w.generation, w.outbox), throwsStateError);
    expect(w.draft, 'hello');
  });
  for (final field in [
    'draft',
    'quotes',
    'files',
    'composition',
    'pending',
    'outbox',
  ]) {
    test('conflicting $field does not clear any source', () async {
      await w.edit('text');
      io.vault['$field:${w.draftKey}'] = 'changed';
      final before = {...io.vault};
      await expectLater(
        w.storeMessage(w.generation, w.outbox),
        throwsStateError,
      );
      expect(io.vault, before);
      expect(w.draft, 'text');
      expect(w.outbox.items, isEmpty);
    });
  }
  test(
    'lost receipt survives relaunch and notFound, accepted removes only head',
    () async {
      await add('original');
      await add('second');
      await w.edit('unsent');
      io.lose = true;
      await send();
      expect(w.outbox.items.first.state, MailState.checking);
      await w.disconnect();
      io.lose = false;
      await w.connect(machine);
      await expectLater(send(), throwsStateError);
      await expectLater(
        w.amendMail(w.generation, w.outbox, w.outbox.items.first, null),
        throwsStateError,
      );
      await send(check: true);
      expect(w.outbox.items.first.state, MailState.checking);
      io.receiptStatus = 'accepted';
      await send(check: true);
      expect(io.writes, hasLength(1));
      expect(w.outbox.items.single.text, 'second');
      expect(w.draft, 'unsent');
    },
  );
  for (final status in ['failed', 'rejected', 'withdrawn', 'cancelled']) {
    test('negative $status requires explicit edit with new id', () async {
      await add('one');
      final id = w.outbox.items.first.id;
      io.receiptStatus = status;
      await send();
      expect(io.writes, isEmpty);
      final item = w.outbox.items.first;
      expect(item.state, MailState.failed);
      await expectLater(send(), throwsStateError);
      await w.amendMail(w.generation, w.outbox, item, 'new');
      expect(w.outbox.items.first.id, isNot(id));
      expect(io.writes, isEmpty);
    });
  }
  for (final status in ['accepted', 'unknown', 'uncertain', 'queued']) {
    test('existing $status never issues POST', () async {
      await add('one');
      io.receiptStatus = status;
      await send();
      if (w.outbox.occupied) {
        io.receiptStatus = 'notFound';
        await send(check: true);
        expect(w.outbox.items.first.state, MailState.checking);
      } else {
        expect(['accepted', 'queued'], contains(status));
      }
      expect(io.writes, isEmpty);
    });
  }
  for (final key in ['account', 'deliveryVersion', 'ready', 'id']) {
    test('invalid proof $key', () async {
      await add('safe');
      io.pre[key] = 'bad';
      await expectLater(send(), throwsStateError);
      expect(w.outbox.items.single.state, MailState.pending);
      expect(io.writes, isEmpty);
    });
  }
  for (final target in ['cli', 'deep']) {
    test('$target uses its own original delivery scope', () async {
      await add('desktop');
      await w.choose(
        w.api.entries.singleWhere(
          (e) => target == 'deep' ? e.deep : e.id == cli,
        ),
      );
      expect(w.outbox.occupied, isFalse);
      await add('client');
      await send();
      expect(io.bodies.single['text'], 'client');
      expect(io.bodies.single.containsKey('uiLocale'), target == 'cli');
      expect(w.outbox.occupied, isFalse);
    });
  }
  test('store failure cannot submit', () async {
    await add('stay');
    io.fail = true;
    await expectLater(send(), throwsStateError);
    expect(io.writes, isEmpty);
    expect(w.outbox.items.single.state, MailState.pending);
  });
  test('mismatched POST receipt stays sealed', () async {
    await add('stay');
    io.post['id'] = 'different';
    await send();
    expect(w.outbox.items.single.state, MailState.checking);
    expect(io.writes, hasLength(1));
  });
  test(
    'switching away does not accept late result or duplicate send',
    () async {
      await add('stay');
      io.receipt = Completer<void>();
      final chat = w.selected!;
      final sending = send();
      while (io.writes.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      await expectLater(send(), throwsStateError);
      await w.open(w.chats.last);
      expect(w.outbox.items, isEmpty);
      io.receipt!.complete();
      await sending;
      await w.open(chat);
      expect(w.outbox.items.single.state, MailState.checking);
      expect(io.writes, hasLength(1));
    },
  );
  test('hidden view and changed account block delivery', () async {
    await add('private');
    await expectLater(send(visible: false), throwsStateError);
    io.account = 'c' * 64;
    await expectLater(send(), throwsStateError);
    expect(io.writes, isEmpty);
    await w.disconnect();
    await w.connect(machine);
    expect(w.outbox.items, isEmpty);
  });
  test('offline edit, stale copy protection and reopening', () async {
    await OfflineCapture(w).capture(history: false, progress: (_) {});
    final shelf = (await w.library.shelf(w.host, scope: w.scope))!;
    await quoteText(w, w.generation, 'quoted');
    await w.edit('original');
    await w.disconnect();
    final entry = (await shelf.list()).single;
    io.calls.clear();
    final old = await shelf.draft(entry);
    bool offline() => !w.connected;
    final first = await shelf.changeMail(old, 'new', disconnected: offline);
    expect(first.text, isEmpty);
    expect(first.box.items.single.text, '> quoted\n\nnew');
    await expectLater(
      shelf.changeMail(old, 'again', disconnected: offline),
      throwsStateError,
    );
    await shelf.changeMail(
      first,
      'edited',
      item: first.box.items.first,
      disconnected: offline,
    );
    expect(io.calls, isEmpty);
    await w.connect(machine);
    expect(w.outbox.items.single.text, 'edited');
    expect(io.writes, isEmpty);
  });
  testWidgets('offline enqueue and removal at large type', (t) async {
    await OfflineCapture(w).capture(history: false, progress: (_) {});
    final shelf = (await w.library.shelf(w.host, scope: w.scope))!;
    await w.disconnect();
    final entry = (await shelf.list()).single;
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: OfflineDraftPage(shelf, entry, w, w.connection),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '待发');
    await t.pumpAndSettle();
    Future<void> tap(String text) async {
      await t.ensureVisible(find.text(text));
      await t.pumpAndSettle();
      await t.tap(find.text(text));
      await t.pumpAndSettle();
    }

    await tap('存入待发');
    expect(find.text('发送这条待发'), findsNothing);
    await tap('移除待发');
    await tap('移除');
    expect((await shelf.draft(entry)).box.occupied, isFalse);
    expect(io.writes, isEmpty);
  });
  testWidgets('tools, edit, discard, remove and send', (t) async {
    await add('one');
    await add('two');
    await w.edit('keep');
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.byTooltip('对话工具'));
    await tap(find.text('本机待发'));
    await tap(find.text('下一条'));
    expect(find.text('发送这条待发'), findsNothing);
    await tap(find.text('编辑待发'));
    await t.enterText(find.byType(TextField), '丢弃');
    await t.pumpAndSettle();
    await tap(find.text('取消编辑'));
    await tap(find.text('放弃修改'));
    expect(w.outbox.items.last.text, 'two');
    await tap(find.text('编辑待发'));
    await t.enterText(find.byType(TextField), '修改后');
    await t.pumpAndSettle();
    await tap(find.text('保存修改'));
    expect(w.outbox.items.last.text, '修改后');
    await tap(find.text('上一条'));
    await tap(find.text('发送这条待发'));
    expect(w.draft, 'keep');
    expect(io.writes, hasLength(1));
    await tap(find.text('移除待发'));
    await tap(find.text('移除'));
    expect(w.outbox.items, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
}
