import 'package:code_assistant/composer.dart';
import 'package:code_assistant/message_queue.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';

void main() {
  late Workbench w;
  late ControlFixture io;
  setUp(() async {
    io = ControlFixture()..active = true;
    w = Workbench(io);
    await w.connect(machine);
    expect(w.view, isNotNull);
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  Future<MessageQueue> read() => w.loadQueue(w.view!, w.generation);
  test(
    'queue and steer route to live turn with different workMode contracts',
    () async {
      for (final entry in w.api.entries.take(2)) {
        await w.choose(entry);
        await w.edit('追加');
        expect(w.view!.activity, '正在执行工具');
        await w.act(w.view!, 'steer');
        expect(io.writes.last, contains('/send?host='));
        expect(io.bodies.last.containsKey('workMode'), isFalse);
        expect(io.bodies.last['mode'], 'steer');
        await w.configure(w.view!, w.generation, Composition(mode: 'plan'));
        await w.edit('稍后');
        await w.act(w.view!, 'steer');
        expect(w.draft, '稍后');
        await w.act(w.view!, 'queue');
        expect(io.bodies.last['workMode'], 'plan');
        expect(io.bodies.last['mode'], 'queue');
        expect(w.draft, isEmpty);
      }
      expect(io.writes, hasLength(4));
    },
  );
  test('turn, phase, final row and request must agree', () async {
    await w.edit('追加');
    io.turn = 'another';
    await w.act(w.view!, 'queue');
    io.phase = 'unknown';
    await w.refresh();
    expect(w.view!.activity, isEmpty);
    await w.act(w.view!, 'steer');
    io.phase = 'running';
    io.staleTurn = true;
    await w.refresh();
    await w.act(w.view!, 'queue');
    io.staleTurn = false;
    io.approval = true;
    await w.refresh();
    await w.act(w.view!, 'steer');
    expect(io.writes, isEmpty);
  });
  test(
    'full snapshot and account guard reorder, edit, withdraw, ignore',
    () async {
      io.populate();
      final t = w.generation;
      var q = await read();
      expect(q.desktop.single.text, '整理发布说明');
      await w.changeQueue(w.view!, t, q, q.queued.last, 'up');
      q = await read();
      expect(q.queued.first.text, startsWith('再检查'));
      await w.changeQueue(w.view!, t, q, q.queued.first, 'edit', text: '更新内容');
      q = await read();
      expect(q.queued.first.text, '更新内容');
      await w.changeQueue(w.view!, t, q, q.queued.last, 'withdraw');
      q = await read();
      await w.changeQueue(w.view!, t, q, q.unknown.first, 'ignore');
      q = await read();
      expect(q.queued, hasLength(1));
      expect(q.unknown, isEmpty);
      expect(
        io.bodies.every((v) => v['expectedAccount'] == io.account),
        isTrue,
      );
      expect(w.pending, isEmpty);
    },
  );
  test(
    'read-only native queue, capability change, stale order and account mismatch block mutation',
    () async {
      io.populate();
      final q = await read();
      Future<void> run(QueueItem item) =>
          w.changeQueue(w.view!, w.generation, q, item, 'withdraw');
      await expectLater(run(q.desktop.first), throwsStateError);
      io.restricted = true;
      await expectLater(run(q.queued.first), throwsStateError);
      io.restricted = false;
      io.sequence++;
      await expectLater(run(q.queued.first), throwsStateError);
      io.wrongAccount = true;
      await expectLater(read(), throwsStateError);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'unknown edit stays locked across reconnection, GET is still available',
    () async {
      io.populate();
      final q = await read();
      io.lose = true;
      await expectLater(
        w.changeQueue(
          w.view!,
          w.generation,
          q,
          q.queued.first,
          'edit',
          text: '已改',
        ),
        throwsStateError,
      );
      io.lose = false;
      await w.reconnect();
      final page = await read();
      expect(page.queued.first.text, '已改');
      await expectLater(
        w.changeQueue(
          w.view!,
          w.generation,
          page,
          page.queued.first,
          'withdraw',
        ),
        throwsStateError,
      );
      expect(w.pending, startsWith('change:'));
      expect(io.writes, hasLength(1));
    },
  );
  for (final mode in ['send', 'queue', 'steer']) {
    test(
      'lost $mode rechecks receipt without resubmitting or changing draft on notFound',
      () async {
        io.active = mode != 'send';
        await w.refresh();
        io.lose = true;
        await w.edit('只发一次');
        await w.act(w.view!, mode);
        expect(w.pending, startsWith('$mode:'));
        io.lose = false;
        await w.reconnect();
        expect(await w.checkMessage(), contains('未找到'));
        expect(w.draft, '只发一次');
        io.receiptStatus = mode == 'queue' ? 'queued' : 'accepted';
        await w.checkMessage();
        expect(w.pending, isEmpty);
        expect(w.draft, isEmpty);
        expect(io.writes, hasLength(1));
        await w.reconnect();
        expect(w.pending, isEmpty);
        expect(w.draft, isEmpty);
      },
    );
  }
  test(
    'wrong id and wrong account never unlock; negative receipt retains draft',
    () async {
      io.lose = true;
      await w.edit('保留');
      await w.act(w.view!, 'queue');
      io.lose = false;
      io.receiptStatus = 'accepted';
      io.wrong = true;
      await expectLater(w.checkMessage(), throwsStateError);
      io.wrong = false;
      io.wrongAccount = true;
      await expectLater(w.checkMessage(), throwsStateError);
      expect(w.pending, isNotEmpty);
      io.wrongAccount = false;
      io.receiptStatus = 'rejected';
      await w.checkMessage();
      expect(w.pending, isEmpty);
      expect(w.draft, '保留');
      expect(io.writes, hasLength(1));
    },
  );
}
