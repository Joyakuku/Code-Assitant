import 'dart:async';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'fixture.dart';

void main() {
  late ArchiveFixture io;
  late Workbench w;
  late OfflineShelf shelf;
  setUp(() async {
    io = ArchiveFixture();
    w = Workbench(io);
    await w.connect(machine);
    shelf = (await w.library.shelf(w.host, scope: w.scope))!;
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  Future<void> enable([bool on = true]) => w.savePreferences(
    w.connection,
    w.preferences,
    w.preferences.change(syncSaved: on),
  );
  Future<int> save() =>
      OfflineCapture(w).capture(history: true, progress: (_) {});
  Future<OfflineEntry> entry() async => (await shelf.list()).single;
  Future<void> add() async {
    io.messages.add({
      'key': 'extra',
      'role': 'assistant',
      'text': '补充',
      'attachments': [
        {'name': 'abc', 'path': 'secret'},
      ],
    });
    await w.refresh();
  }

  test('opt-in never creates an unsaved conversation', () async {
    await enable();
    io.calls.clear();
    await w.updateSaved();
    expect(io.disk, isEmpty);
    expect(io.calls, isEmpty);
  });
  test('no update by default or during an active turn', () async {
    await save();
    await add();
    await w.updateSaved();
    expect((await entry()).count, 4);
    await enable();
    io.active = true;
    await w.refresh();
    await w.updateSaved();
    expect((await entry()).count, 4);
  });
  test(
    'verified append preserves previous pages and strips private attachment fields',
    () async {
      await save();
      await enable();
      await add();
      io.calls.clear();
      await w.updateSaved();
      expect(w.syncIssue, isEmpty);
      final record = await entry();
      expect(record.count, 5);
      expect(record.earlier, isFalse);
      final data = (await shelf.read(record)).messages;
      expect(data.first['key'], 'older');
      expect(data.last['attachments'], [
        {'name': 'abc'},
      ]);
      expect(io.writes, isEmpty);
      expect(io.calls.where((p) => p.contains('mode=older')), isEmpty);
      await w.updateSaved();
      expect((await entry()).header, record.header);
    },
  );
  test('preserves expanded Unicode body with identical version', () async {
    io.messages.last.addAll({'version': io.version, 'truncated': true});
    await w.refresh();
    await save();
    await enable();
    await add();
    await w.updateSaved();
    expect(w.syncIssue, isEmpty);
    final data = (await shelf.read(await entry())).messages;
    expect(data.length, 5);
    expect(data[3]['text'], '第🌙二页');
  });
  for (final failure in [
    'gap',
    'rewrite',
    'changed account',
    'changed during verify',
  ]) {
    test('preserves original on $failure', () async {
      await save();
      final previous = await entry();
      await enable();
      if (failure == 'gap') io.messages.clear();
      if (failure == 'rewrite') io.messages[0]['text'] = '改写';
      await add();
      if (failure == 'changed account') io.account = 'b' * 64;
      if (failure == 'changed during verify') {
        io.messages.add({'key': 'late', 'text': 'late'});
      }
      await w.updateSaved();
      expect((await entry()).header, previous.header);
      expect(w.syncIssue, isNotEmpty);
    });
  }
  for (final reason in ['disabled', 'deleted', 'replaced', 'disconnected']) {
    test('stale verification cannot restore a record after $reason', () async {
      await save();
      await enable();
      await add();
      final gate = io.hold = Completer<void>();
      final updating = w.updateSaved();
      await Future<void>.delayed(Duration.zero);
      expect(io.hold, isNull);
      if (reason == 'disabled') await enable(false);
      if (reason == 'deleted') await shelf.remove([await entry()]);
      if (reason == 'replaced') await save();
      if (reason == 'disconnected') await w.disconnect();
      final before = await shelf.list();
      gate.complete();
      await updating;
      expect(
        (await shelf.list()).map((e) => e.header),
        before.map((e) => e.header),
      );
    });
  }
  test('scheduled refresh actually updates a saved conversation', () async {
    await save();
    await enable();
    await add();
    await Future<void>.delayed(const Duration(milliseconds: 2200));
    expect((await entry()).count, 5);
  });
}
