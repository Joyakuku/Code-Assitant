import 'dart:convert';
import 'dart:typed_data';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'transfer_fixture.dart';

void main() {
  late Workbench w;
  late TransferFixture io;
  late OfflineShelf shelf;
  setUp(() async {
    io = TransferFixture();
    w = Workbench(io);
    await w.connect(machine);
    shelf = (await w.library.shelf(w.host, scope: w.scope))!;
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  Future<int> save({bool files = true, bool restart = false}) =>
      OfflineCapture(w).capture(
        history: false,
        progress: (_) {},
        attachments: files,
        restart: restart,
      );
  Future<OfflineEntry> entry() async => (await shelf.list()).single;
  Future<Json> file(OfflineEntry entry) async =>
      rows((await shelf.read(entry)).messages.first['attachments']).single;
  test(
    'opt in binds one session and survives disconnected library recreation',
    () async {
      await save();
      expect(io.bodies.single, {
        'ids': ['c' * 64],
      });
      final host = w.host;
      await w.disconnect();
      io.offline = true;
      io.calls.clear();
      shelf = (await OfflineLibrary(io).shelf(host))!;
      final e = await entry(), f = await file(e);
      expect(await shelf.attachment(e, f), io.content);
      expect(jsonEncode(f), isNot(contains(second)));
      expect(io.calls, isEmpty);
      await shelf.remove([e]);
      expect(io.parts, isEmpty);
      await expectLater(shelf.attachment(e, f), throwsStateError);
    },
  );
  test(
    'resume reuses authenticated first chunk and manifest after restart',
    () async {
      io.content = Uint8List(524291);
      io.fault = 'interrupt';
      await expectLater(save(), throwsStateError);
      expect(io.disk, isEmpty);
      expect(io.offsets, [0, 524288]);
      w.dispose();
      w = Workbench(io);
      await w.connect(machine);
      io.fault = '';
      await save();
      expect(io.writes, hasLength(1));
      expect(io.offsets, [0, 524288, 524288]);
      final e = await entry();
      expect((await shelf.attachment(e, await file(e))).length, 524291);
    },
  );
  test('unknown job blocks replay until explicit new preparation', () async {
    io.fault = 'lost';
    await expectLater(save(), throwsStateError);
    io.fault = '';
    await expectLater(save(), throwsStateError);
    expect(io.writes, hasLength(1));
    await save(restart: true);
    expect(io.writes, hasLength(2));
  });
  for (final failure in [
    'etag',
    'status',
    'hash',
    'data',
    'whole',
    'range',
    'duplicate',
    'host',
    'loop',
  ]) {
    test('preserve old revision on $failure', () async {
      await save(files: false);
      final previous = await entry();
      io.fault = failure;
      await expectLater(save(), throwsStateError);
      expect((await entry()).header, previous.header);
      if (failure == 'duplicate') expect(io.writes, isEmpty);
    });
  }
  for (final failure in ['turn', 'version', 'wrong id', 'ambiguous', 'large']) {
    test('unmatched $failure keeps name only', () async {
      io.fault = failure;
      await save();
      expect(await file(await entry()), {'name': '项目概览.png'});
      expect(io.offsets, isEmpty);
    });
  }
  test('thumbnail is never presented as original', () async {
    io.fault = 'thumb';
    await save();
    expect((await file(await entry()))['thumb'], isTrue);
  });
  test('separately fetched chunk metadata and damaged local bytes', () async {
    io.fault = 'chunk api';
    await save();
    expect(io.calls.any((p) => p.contains('history-transfer/chunk?')), isTrue);
    final e = await entry(), f = await file(e);
    io.parts[io.parts.keys.single] = Uint8List(io.content.length);
    await expectLater(shelf.attachment(e, f), throwsStateError);
  });
  test(
    'old identity and fabricated attachment references are rejected',
    () async {
      await save();
      final e = await entry(), f = await file(e);
      await expectLater(
        shelf.attachment(e, {...f, 'name': 'x'}),
        throwsStateError,
      );
      await w.library.bind(w.host, 'other');
      await expectLater(shelf.attachment(e, f), throwsStateError);
    },
  );
  test('deletion while downloading cannot resurrect the snapshot', () async {
    await save(files: false);
    io.beforeBytes = () async => shelf.remove([await entry()]);
    await expectLater(save(), throwsStateError);
    expect(io.disk, isEmpty);
    expect(io.parts, isEmpty);
  });
  test(
    'incremental append retains verified files and strips forged new references',
    () async {
      await save();
      final old = await entry(), f = await file(old);
      io.messages.add({
        'key': 'new',
        'role': 'user',
        'text': '后续',
        'attachments': [f],
      });
      await w.refresh();
      await shelf.append(
        w.view!,
        w.messages,
        old,
        scope: w.scope,
        current: () => true,
      );
      final e = await entry();
      expect(await shelf.attachment(e, f), io.content);
      expect(rows((await shelf.read(e)).messages.last['attachments']).single, {
        'name': '项目概览.png',
      });
      await expectLater(shelf.attachment(old, f), throwsStateError);
      await save(files: false);
      expect(io.parts, isEmpty);
      expect(io.writes, hasLength(1));
    },
  );

  for (final deep in [false, true]) {
    test(
      'catalog binds the selected ${deep ? 'DeepSeek' : 'CLI'} entry',
      () async {
        if (deep) {
          io.client = 'deepseek';
        } else {
          io.host = cli;
        }
        await w.choose(
          w.api.entries.firstWhere((e) => e.id == (deep ? 'deepseek' : cli)),
        );
        expect(w.view!.deep, deep);
        await save();
        final e = await entry();
        expect(await shelf.attachment(e, await file(e)), io.content);
      },
    );
  }
}
