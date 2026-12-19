import 'dart:async';
import 'dart:typed_data';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/history_image.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/message_queue.dart';
import 'package:code_assistant/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'side_fixture.dart';
import 'file_fixture.dart';
import 'fixture.dart';

void main() {
  late SideFixture io;
  late Workbench w;
  late SideSpace space;
  late SideReader r, temp;
  setUp(() async {
    io = SideFixture();
    w = Workbench(io);
    await w.connect(machine);
    space = SideSpace(w);
    final dir = await space.directory();
    r = SideReader(space, dir.find(SideFixture.saved)!);
    temp = SideReader(space, dir.find(SideFixture.temporary)!);
    await r.refresh();
    await temp.refresh();
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
    await io.ledger.events.close();
  });
  for (final reset in [true, false]) {
    test('forget clears retained temporary input reset=$reset', () async {
      await temp.edit('临时侧聊');
      await w.disconnect(pause: true);
      expect(w.temporaryDrafts, isNotEmpty);
      final done = reset
          ? w.resetAuthorization(w.host, w.connection)
          : w.remove(w.host);
      expect(w.temporaryDrafts, isEmpty);
      expect(w.displayReading, isNull);
      await done;
      expect(io.vault.values, isNot(contains('临时侧聊')));
    });
  }
  test('passive history, process and paging keep root selected', () async {
    final original = w.selected;
    await r.older();
    expect(r.messages.first['key'], 'old');
    await r.refresh();
    expect(r.messages.first['key'], 'old');
    final reading = Reading.side(r, r.messages[2]);
    expect(
      rows((await reading.process())['rows']).single['text'],
      'flutter analyze',
    );
    io.otherPage = {
      'attachedParent': {'id': second},
    };
    await expectLater(reading.process(), throwsStateError);
    expect(w.selected, same(original));
    expect(io.writes, isEmpty);
    expect(io.calls.where((c) => c.contains('activate')), isEmpty);
  });
  test(
    'invalid parent, duplicate, host and excessive temporary children fail closed',
    () async {
      final data = io.directory();
      void reject(Json d) =>
          expect(() => SideDirectory(space.root.chat, d), throwsStateError);
      reject({...data, 'parentId': second});
      reject({
        ...data,
        'additionalTemporary': [io.row(SideFixture.temporary, true)],
      });
      reject({
        ...data,
        'additionalTemporary': [
          for (var i = 0; i < 8; i++) io.row(uuid.v4(), true),
        ],
      });
      reject({...data, 'multipleTemporary': false});
      io.wrongHost = true;
      await expectLater(space.directory(), throwsStateError);
      io.wrongHost = false;
      io.rowChanges = {'attachedParentId': second};
      await expectLater(space.directory(), throwsStateError);
    },
  );
  test(
    'draft writes are serialized and temporary text never enters the vault',
    () async {
      await w.edit('root');
      await Future.wait([r.edit('one'), r.edit('two')]);
      await temp.edit('no disk');
      final reader = SideReader(space, r.thread);
      await reader.refresh();
      expect(reader.draft, 'two');
      expect(w.draft, 'root');
      expect(io.vault.values, isNot(contains('no disk')));
      expect(w.temporaryDrafts.values, contains('no disk'));
      await space.manage(w.view!, end: temp.thread);
      expect(w.temporaryDrafts, isEmpty);
      await expectLater(temp.refresh(), throwsStateError);
      expect(temp.invalid, isTrue);
    },
  );
  for (final temporary in [true, false]) {
    test(
      'create temporary=$temporary requires a new id and original version',
      () async {
        final thread = (await space.manage(w.view!, temporary: temporary))!;
        expect(thread.chat.id, SideFixture.created);
        expect(thread.temporary, temporary);
        expect(io.bodies.single['creationId'], hasLength(36));
        expect(io.bodies.single['newTemporary'], temporary ? true : null);
        expect(io.bodies.single['version'], io.rootVersion);
        expect(w.selected!.id, first);
      },
    );
  }
  test(
    'changed root, stale close grant and old single-slot directory cannot mutate',
    () async {
      io.multiple = false;
      await expectLater(
        space.manage(w.view!, temporary: true),
        throwsStateError,
      );
      io.closeVersion = 'e' * 24;
      await expectLater(
        space.manage(w.view!, end: temp.thread),
        throwsStateError,
      );
      io.rootVersion = 'f' * 24;
      await expectLater(space.manage(w.view!), throwsStateError);
      io.account = 'd' * 64;
      await expectLater(space.directory(), throwsStateError);
      expect(io.writes, isEmpty);
    },
  );
  test('uncertain creation locks the directory and does not retry', () async {
    io.lose = true;
    await expectLater(space.manage(w.view!), throwsStateError);
    io.lose = false;
    await expectLater(space.manage(w.view!), throwsStateError);
    expect(io.writes, hasLength(1));
    await space.acknowledge(space.key, (await space.pending(space.key))!);
    expect(await space.pending(space.key), isNull);
  });
  for (final change in [
    'owner',
    'provider',
    'auth',
    'cwd',
    'draftAccountIdentity',
    'attachedParent',
    'host',
    'temporary',
    'readOnly',
  ]) {
    test('changing $change invalidates child controls', () async {
      await r.edit('x');
      io.metaChanges = {
        change: change == 'readOnly' || change == 'temporary' ? true : 'other',
      };
      await expectLater(r.act(r.view!, 'send'), throwsStateError);
      expect(io.writes, isEmpty);
    });
  }
  for (final action in ['send', 'queue', 'steer']) {
    test('$action targets the child and never root delivery', () async {
      io.live = action != 'send';
      await temp.refresh();
      await temp.edit('hi');
      await temp.act(temp.view!, action);
      expect(
        io.writes.single,
        '/api/sessions/${SideFixture.temporary}/send?host=local',
      );
      expect(io.bodies.single['mode'], action);
      expect(temp.draft, isEmpty);
      expect(w.selected!.id, first);
    });
  }
  test('approvals and stop are checked against original active turn', () async {
    io.live = io.ask = true;
    await temp.refresh();
    final shown = temp.view!;
    final card = shown.cards.single;
    final args = {
      'requestId': card['id'],
      'version': card['version'],
      'response': {'decision': 'accept'},
    };
    io.ask = false;
    await expectLater(temp.act(shown, 'reply-request', args), throwsStateError);
    io.ask = true;
    await temp.act(shown, 'reply-request', args);
    await temp.refresh();
    io.turn = 'replacement';
    await expectLater(temp.act(temp.view!, 'interrupt-turn'), throwsStateError);
    io.turn = 'side-turn';
    await temp.act(temp.view!, 'interrupt-turn');
    expect(io.writes, [space.path, space.path]);
    expect(io.bodies.last['parentAccount'], io.account);
    expect(io.bodies.last['account'], 'temporary:${SideFixture.temporary}');
  });
  test('stale model catalog cannot apply a choice', () async {
    final shown = r.view!;
    final args = {
      'catalog': (await r.models(shown))['catalog'],
      'model': 'GPT-5',
      'effort': 'low',
    };
    io.catalog = 'a' * 24;
    await expectLater(r.act(shown, 'model-choice', args), throwsStateError);
    io.catalog = io.version;
    await r.act(shown, 'model-choice', args);
    expect(io.effort, 'low');
    expect(io.writes.single, space.path);
  });
  test('queue mutation verifies both versions and both accounts', () async {
    io.ledger.populate();
    final shown = temp.view!, old = await temp.loadQueue(temp.view!);
    expect(() => MessageQueue(shown.snapshot, {}), throwsStateError);
    await temp.changeQueue(shown, old, old.queued.last, 'up');
    final change = obj(io.bodies.single['change']);
    expect(change['version'], old.version);
    expect(change['expectedAccount'], shown.account);
    expect(io.bodies.single['version'], io.version);
    await expectLater(
      temp.changeQueue(shown, old, old.queued.first, 'withdraw'),
      throwsStateError,
    );
    io.foreignPage = true;
    await expectLater(temp.loadQueue(shown), throwsStateError);
    expect(io.writes, hasLength(1));
  });
  for (final accepted in [true, false]) {
    test(
      'uncertain send keeps lock until a matching receipt, accepted=$accepted',
      () async {
        await r.edit('hello');
        io.lose = true;
        await expectLater(r.act(r.view!, 'send'), throwsStateError);
        io.lose = false;
        final marker = (await space.pending(r.key))!;
        await expectLater(r.act(r.view!, 'send'), throwsStateError);
        await r.checkMessage(r.view!, marker);
        expect(await space.pending(r.key), marker);
        io.ledger.wrong = true;
        io.ledger.receiptStatus = accepted ? 'sent' : 'rejected';
        await expectLater(r.checkMessage(r.view!, marker), throwsStateError);
        io.ledger.wrong = false;
        await r.checkMessage(r.view!, marker);
        expect(await space.pending(r.key), isNull);
        expect(r.draft, accepted ? '' : 'hello');
        expect(io.writes, hasLength(1));
        expect(io.calls.where((p) => p.contains('delivery')), isEmpty);
      },
    );
  }
  test(
    'attachment status only reconciles the original child and digest',
    () async {
      io.lostUpload = true;
      await expectLater(
        temp.upload(temp.view!, TestDocument('草稿.md', io.content)),
        throwsStateError,
      );
      final f = temp.files.single;
      expect(f.checking, isTrue);
      expect(io.vault.values.any((s) => s.contains('草稿.md')), isFalse);
      io.foreignPage = true;
      await expectLater(temp.checkFile(temp.view!, f), throwsStateError);
      io.foreignPage = false;
      await temp.checkFile(temp.view!, f);
      expect(io.posted, hasLength(1));
      expect(io.posted.single, contains('/$first/draft-upload'));
      expect(io.posted.single, isNot(contains(io.account)));
      await temp.act(temp.view!, 'send');
      expect(io.bodies.single['attachments'], [f.id]);
      expect(temp.files, isEmpty);
    },
  );
  test('bad attachment and stale upload version do not upload', () async {
    await expectLater(
      r.upload(r.view!, TestDocument('a', Uint8List(0))),
      throwsStateError,
    );
    io.version = '7' * 24;
    await expectLater(
      r.upload(r.view!, TestDocument('a', io.content)),
      throwsStateError,
    );
    expect(io.posted, isEmpty);
  });
  test('history image is bound to the side row, host and version', () async {
    final row = r.messages[0] = Json.of(r.messages.first);
    row['attachments'] = [
      {'type': 'image', 'uploadId': second, 'name': 'file.png'},
    ];
    final source = HistoryImage(Reading.side(r, row), 0);
    expect(source.path, contains('/${SideFixture.saved}/uploads/'));
    expect(await source.load(), io.content);
    io.childAccount = 'a' * 64;
    await expectLater(source.load(), throwsStateError);
  });
  test(
    'late read after route closes cannot replace the original rows',
    () async {
      io.barrier = Completer();
      final old = r.messages;
      final pending = r.refresh();
      await Future<void>.delayed(Duration.zero);
      r.closed = true;
      io.barrier!.complete();
      await expectLater(pending, throwsStateError);
      expect(r.messages, same(old));
    },
  );
  test(
    'late write after pause stays locked, explicitly disconnecting drops memory',
    () async {
      await temp.edit('pending');
      io.receipt = Completer();
      final post = temp.act(temp.view!, 'send');
      await Future<void>.delayed(Duration.zero);
      expect(io.writes, hasLength(1));
      await w.disconnect(pause: true);
      io.receipt!.complete();
      await expectLater(post, throwsStateError);
      expect(w.temporaryDrafts.values, contains('pending'));
      w.suspended = false;
      await w.connect(machine, resuming: true);
      final next = SideReader(
        SideSpace(w),
        temp.thread,
        expectedBinding: temp.binding,
      );
      await next.refresh();
      expect(next.draft, 'pending');
      expect(await next.space.pending(next.key), isNotNull);
      await w.disconnect();
      expect(w.temporaryDrafts, isEmpty);
    },
  );
}
