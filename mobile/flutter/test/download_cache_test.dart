import 'dart:async';
import 'dart:typed_data';
import 'package:code_assistant/documents.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/project_transfer.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'transfer_fixture.dart';

void main() {
  late Workbench w;
  late TransferFixture io;
  setUp(() async {
    io = TransferFixture()..content = Uint8List(4 * mib + 53);
    io.content[3] = 66;
    w = Workbench(io);
    await w.connect(machine);
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  var exports = 0;
  Future<void> run({String name = 'build.bin', bool cancel = false}) async {
    exports = 0;
    late ProjectTransfer transfer;
    transfer = ProjectTransfer(
      ProjectReader(w),
      progress: (n, total) {
        if (cancel) transfer.cancel();
      },
    );
    final info = await transfer.info(name, false);
    await transfer.download(info, (file, name) async {
      exports++;
      final data = await file.readAsBytes();
      expect(data.length, io.content.length);
      expect(data[3], io.content[3]);
      return true;
    });
  }

  Future<void> interrupt() async {
    io.fault = 'disconnect';
    await expectLater(run(), throwsA(isA<TimeoutException>()));
    expect(exports, 0);
    expect(io.parts.length, 9);
    io.fault = '';
    io.ranges.clear();
    io.validators.clear();
  }

  test('resume with If-Range after re-opening and remove every part', () async {
    await interrupt();
    w.dispose();
    w = Workbench(io);
    await w.connect(machine);
    await run();
    expect(io.ranges.single, 'bytes=4194304-8388607');
    expect(io.validators.single, startsWith('"sha256-'));
    expect(exports, 1);
    expect(io.parts, isEmpty);
  });
  for (final fault in ['hash', 'range', 'tamper', 'missing']) {
    test('never export on $fault', () async {
      await interrupt();
      if (fault == 'hash') io.content[3]++;
      if (fault == 'range') io.wrongRange = true;
      if (fault == 'tamper') io.parts.values.first[3]++;
      if (fault == 'missing') io.parts.remove(io.parts.keys.first);
      await expectLater(run(), throwsStateError);
      expect(exports, 0);
      expect(io.parts, isEmpty);
    });
  }
  test('explicit cancellation discards partial bytes', () async {
    await expectLater(run(cancel: true), throwsStateError);
    expect(io.parts, isEmpty);
    expect(exports, 0);
  });
  test(
    'another path starts fresh and forget deletes the original cache',
    () async {
      await interrupt();
      await run(name: 'other.bin');
      expect(io.ranges.first, startsWith('bytes=0-'));
      expect(io.parts.length, 9);
      final host = w.host;
      await w.disconnect();
      await w.remove(host);
      expect(io.parts, isEmpty);
    },
  );
  test('same path in different session never uses old offsets', () async {
    await interrupt();
    await w.open(w.chats[1]);
    await run();
    expect(io.ranges.first, startsWith('bytes=0-'));
    expect(io.parts.length, 9);
  });
}
