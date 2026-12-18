import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/queue_page.dart';
import 'package:code_assistant/queue_journal.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/message_queue.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';
import 'side_fixture.dart';

class EditorFixture extends ControlFixture {
  bool fail = false, lost = false;
  Completer<void>? barrier;
  int writesLocal = 0;
  @override
  Future<void> save(String name, String? value) async {
    if (name.startsWith('queue-editor:')) {
      writesLocal++;
      await barrier?.future;
      if (fail) throw StateError('synthetic');
      await super.save(name, value);
      if (lost) throw TimeoutException('synthetic');
      return;
    }
    await super.save(name, value);
  }
}

void main() {
  late Workbench w;
  late EditorFixture io;
  late QueueJournal journal;
  late MessageQueue page;
  late QueueItem row;
  bool valid = true;
  QueueJournal editor() => QueueJournal(w, w.draftKey, false, () => valid);
  Future<MessageQueue> read() => w.loadQueue(w.view!, w.generation);
  setUp(() async {
    valid = true;
    io = EditorFixture()
      ..active = true
      ..populate();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('原聊天草稿');
    page = await read();
    row = page.queued.first;
    journal = editor();
    await journal.restore();
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  test('restore and discard affect only queue editor', () async {
    await journal.begin(page, row);
    await journal.save('修改');
    final copy = editor();
    await copy.restore();
    expect(copy.text, '修改');
    expect(copy.target(page), row);
    expect(io.vault[journal.key], isNot(contains(row.text)));
    await copy.discard();
    expect(io.vault[journal.key], isNull);
    expect(w.draft, '原聊天草稿');
    expect(io.writes, isEmpty);
  });
  for (final kind in [
    'text',
    'attachments',
    'editId',
    'missing',
    'permissions',
    'id',
  ]) {
    test('preserve draft when original changes $kind', () async {
      await journal.begin(page, row);
      await journal.save('保留我的文字');
      switch (kind) {
        case 'attachments':
          io.queued.first[kind] = ['demo.txt'];
        case 'missing':
          io.queued.removeAt(0);
        case 'permissions':
          io.restricted = true;
        case 'id':
          io.queued.first[kind] = second;
        default:
          io.queued.first[kind] = 'changed';
      }
      expect(journal.target(await read()), isNull);
      expect(journal.text, '保留我的文字');
      expect(io.writes, isEmpty);
    });
  }
  test('unrelated reorder allows resuming draft by id', () async {
    await journal.begin(page, row);
    io.queued.add(io.queued.removeAt(0));
    final reordered = await read();
    expect(journal.target(reordered), reordered.queued.last);
  });
  test('reject native queues and unconfirmed delivery records', () async {
    for (final item in [page.unknown.single, page.desktop.single]) {
      await expectLater(journal.begin(page, item), throwsStateError);
    }
    expect(io.writesLocal, 0);
  });
  test('reject stale editor overwrite and cleanup', () async {
    await journal.begin(page, row);
    final old = editor();
    await old.restore();
    await journal.save('新编辑');
    await expectLater(old.save('旧编辑'), throwsStateError);
    await expectLater(old.discard(), throwsStateError);
    await old.restore();
    expect(old.text, '新编辑');
  });
  test('writes use compare and replace under a shared lock', () async {
    final other = editor();
    await other.restore();
    io.barrier = Completer<void>();
    final start = journal.begin(page, row);
    final conflict = expectLater(
      other.begin(page, page.queued.last),
      throwsStateError,
    );
    io.barrier!.complete();
    await start;
    await conflict;
    expect(io.writesLocal, 1);
  });
  test('a lost local response only adopts the exact candidate', () async {
    io.lost = true;
    await journal.begin(page, row);
    await journal.save('收到');
    expect(journal.text, '收到');
    io.fail = true;
    await expectLater(journal.save('未收到'), throwsStateError);
    expect(journal.text, '收到');
  });
  test('changed generation cannot start or clear an editor', () async {
    await journal.begin(page, row);
    valid = false;
    await expectLater(journal.discard(), throwsStateError);
    await expectLater(journal.save('no'), throwsStateError);
    expect(io.writesLocal, 1);
  });
  test('100000 unicode scalars fit, 100001 rejected', () async {
    await journal.begin(page, row);
    final value = '🎯' * 100000;
    await journal.save(value);
    await expectLater(journal.save('$value!'), throwsStateError);
    expect(journal.text, value);
  });
  test('different main conversation cannot read local draft', () async {
    await journal.begin(page, row);
    await w.open(w.chats[1]);
    final other = editor();
    await other.restore();
    expect(other.active, isFalse);
    expect(other.key, isNot(journal.key));
  });
  test('temporary session never writes to encrypted storage', () async {
    final temp = QueueJournal(w, 'side', true, () => valid);
    await temp.begin(page, row);
    await temp.save('临时正文');
    expect(io.vault[temp.key], isNull);
    expect(w.temporaryDrafts[temp.key], contains('临时正文'));
    await w.disconnect();
    expect(w.temporaryDrafts, isEmpty);
  });
  for (final malformed in ['null', '[]', '{', '{}', '{"id":"bad"}']) {
    test(
      'malformed editor cannot overwrite previous record $malformed',
      () async {
        io.vault[journal.key] = malformed;
        await expectLater(journal.restore(), throwsA(anything));
        await expectLater(journal.begin(page, row), throwsStateError);
        expect(io.vault[journal.key], malformed);
      },
    );
  }
  for (final match in [
    'id',
    'text',
    'editId',
    'exact',
    'receipt',
    'wrongReceipt',
  ]) {
    test('only matching edit confirmation unlocks draft $match', () async {
      await journal.begin(page, row);
      final token = uuid.v4();
      await journal.save('已改', reserve: token);
      final copy = editor();
      await copy.restore();
      expect(copy.uncertain, isTrue);
      expect(copy.target(page), isNull);
      await expectLater(copy.save('重试'), throwsStateError);
      io.queued.first.addAll({
        'id': match == 'id' ? second : row.id,
        'text': match == 'text' ? '别的文字' : '已改',
        'editId': match == 'editId' ? first : token,
      });
      if (match.toLowerCase().contains('receipt')) {
        io.queued.removeAt(0);
        final data = await io.request('/message-management');
        data['receipts'] = [
          {
            'id': row.id,
            'edit': {
              'id': match == 'receipt' ? token : first,
              'text': '已改',
              'status': 'applied',
            },
          },
        ];
        expect(copy.applied(MessageQueue(w.view!, data)), match == 'receipt');
      } else {
        expect(copy.applied(await read()), match == 'exact');
      }
      expect(io.writes, isEmpty);
    });
  }
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> open(WidgetTester t, {bool large = false}) async {
    t.view.physicalSize = const Size(360, 760);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    if (large) {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    }
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => Navigator.push(
                ctx,
                MaterialPageRoute(
                  builder: (_) => QueuePage(w, w.view!, w.generation),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tap(t, find.text('打开'));
    await tap(t, find.byTooltip('消息操作 · 1').first);
    await tap(t, find.text('编辑'));
  }

  testWidgets('leaving and reopening editor never sends until explicit save', (
    t,
  ) async {
    await open(t);
    await t.enterText(find.byType(TextFormField), '改后文字');
    await t.pumpAndSettle();
    await t.pageBack();
    await t.pumpAndSettle();
    await tap(t, find.text('打开'));
    expect(find.text('改后文字'), findsOneWidget);
    expect(io.writes, isEmpty);
    await tap(t, find.text('保存到队列'));
    expect(io.queued.first['text'], '改后文字');
    expect(io.bodies.single['editId'], io.queued.first['editId']);
    expect(io.vault[journal.key], isNull);
    expect(w.draft, '原聊天草稿');
  });
  testWidgets('cancel discard retains large text draft and no write', (
    t,
  ) async {
    await open(t, large: true);
    await t.enterText(find.byType(TextFormField), '放大测试');
    await t.pumpAndSettle();
    await tap(t, find.text('结束编辑'));
    await tap(t, find.text('取消'));
    expect(find.text('放大测试'), findsOneWidget);
    await tap(t, find.text('结束编辑'));
    await tap(t, find.text('结束编辑').last);
    expect(io.vault[journal.key], isNull);
    expect(io.writes, isEmpty);
  });
  testWidgets('coalesce typing until first local write completes', (t) async {
    await open(t);
    io.barrier = Completer<void>();
    for (final v in ['a', 'ab', 'abc', 'abcd']) {
      await t.enterText(find.byType(TextFormField), v);
      await t.pump();
    }
    io.barrier!.complete();
    await t.pumpAndSettle();
    expect(io.writesLocal, 3);
    expect(jsonDecode(io.vault[journal.key]!)['text'], 'abcd');
  });
  testWidgets('storage failure warns before leaving editor', (t) async {
    await open(t);
    io.fail = true;
    await t.enterText(find.byType(TextFormField), '保存失败');
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('还有未保存的修改'), findsOneWidget);
    await tap(t, find.text('取消'));
    expect(find.text('保存失败'), findsOneWidget);
    io.fail = false;
    await tap(t, find.byTooltip('刷新队列'));
    expect(io.vault[journal.key], contains('保存失败'));
  });
  testWidgets('lost response followed by exact applied edit never replays', (
    t,
  ) async {
    await open(t);
    await t.enterText(find.byType(TextFormField), '确认写入');
    await t.pumpAndSettle();
    io.lose = true;
    await tap(t, find.text('保存到队列'));
    expect(io.writes, hasLength(1));
    expect(find.text('已核对原消息的修改'), findsOneWidget);
    expect(io.vault[journal.key], isNull);
    expect(w.pending, startsWith('change:'));
    await tap(t, find.byTooltip('刷新队列'));
    expect(io.writes, hasLength(1));
  });
  for (final temp in [true, false]) {
    testWidgets(
      'side editor uses child identity and preserves main draft temp=$temp',
      (t) async {
        final side = SideFixture();
        side.ledger.populate();
        final host = Workbench(side);
        try {
          await host.connect(machine);
          await host.edit('主聊保留');
          final space = SideSpace(host);
          final reader = SideReader(
            space,
            (await space.directory()).find(
              temp ? SideFixture.temporary : SideFixture.saved,
            )!,
          );
          await reader.refresh();
          await t.pumpWidget(
            MaterialApp(home: QueuePage.side(reader, reader.view!)),
          );
          await t.pumpAndSettle();
          await tap(t, find.byTooltip('消息操作 · 1').first);
          await tap(t, find.text('编辑'));
          await t.enterText(find.byType(TextFormField), '侧聊修改');
          await t.pumpAndSettle();
          expect(side.vault.values.any((v) => v.contains('侧聊修改')), !temp);
          expect(
            host.temporaryDrafts.values.any((v) => v.contains('侧聊修改')),
            temp,
          );
          await tap(t, find.text('保存到队列'));
          expect(side.ledger.queued.first['text'], '侧聊修改');
          expect(host.draft, '主聊保留');
          expect(reader.draft, isEmpty);
          expect(side.ledger.writes, hasLength(1));
        } finally {
          await t.pumpWidget(const SizedBox());
          host.dispose();
          await side.events.close();
          await side.ledger.events.close();
        }
      },
    );
  }
}
