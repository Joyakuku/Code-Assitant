import 'dart:async';
import 'dart:typed_data';
import 'package:code_assistant/documents.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/project_transfer.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'file_fixture.dart';
import 'fixture.dart';

class StagingFixture extends FileFixture {
  String? activeId;
  bool disconnect = true, before = false, wrong = false;
  @override
  Future<Json> upload(String path, Uint8List data) async {
    final q = Uri.parse(path).queryParameters;
    final action = q['uploadAction'];
    if (action == 'start' && activeId == q['uploadId']) {
      posted.add(path);
      return {
        'name': 'x',
        'path': 'lib/x',
        'size': int.parse(q['total']!),
        'offset': wrong ? 77 : chunkBuffer.length,
      };
    }
    if (action == 'cancel') {
      posted.add(path);
      activeId = null;
      chunkBuffer.clear();
      return {'cancelled': true};
    }
    if (action == 'start') activeId = q['uploadId'];
    if (action == 'append' && disconnect && q['offset'] == '$mib') {
      if (!before) await super.upload(path, data);
      throw TimeoutException('lost');
    }
    return super.upload(path, data);
  }
}

void main() {
  late Workbench w;
  late StagingFixture io;
  ProjectTransfer task() => ProjectTransfer(ProjectReader(w));
  TestDocument source({int firstByte = 0, String name = 'demo'}) =>
      TestDocument(name, Uint8List(2 * mib + 3)..[0] = firstByte);
  setUp(() async {
    io = StagingFixture();
    w = Workbench(io);
    await w.connect(machine);
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  Future<String> pause() async {
    await expectLater(task().upload(source(), 'lib', 'x'), throwsStateError);
    expect(await task().pending(), isNull);
    io.disconnect = false;
    final stage = (await task().staged('lib/x'))!;
    io.posted.clear();
    return stage;
  }

  for (final before in [true, false]) {
    test(
      'reselect and resume when transport lost ${before ? 'before' : 'after'} append',
      () async {
        io.before = before;
        final stage = await pause();
        w.dispose();
        w = Workbench(io);
        await w.connect(machine);
        await expectLater(
          task().upload(source(), 'lib', 'x'),
          throwsStateError,
        );
        expect(io.posted, isEmpty);
        final file = source();
        await task().upload(file, 'lib', 'x', resumeMarker: stage);
        expect(io.content, file.bytes);
        final requests = io.posted.map((s) => Uri.parse(s).queryParameters);
        expect(requests.map((q) => q['uploadId']).toSet(), {io.activeId});
        expect(
          requests
              .where((q) => q['uploadAction'] == 'append')
              .map((q) => q['offset']),
          [if (before) '$mib', '${2 * mib}'],
        );
        expect(await task().staged('lib/x'), isNull);
      },
    );
  }
  for (final fault in ['source', 'data', 'position', 'marker', 'session']) {
    test('reject changed $fault without publishing', () async {
      final stage = await pause();
      if (fault == 'session') await w.open(w.chats[1]);
      if (fault == 'position') io.wrong = true;
      final file = source(
        firstByte: fault == 'data' ? 1 : 0,
        name: fault == 'source' ? 'different' : 'demo',
      );
      await expectLater(
        task().upload(
          file,
          'lib',
          'x',
          resumeMarker: fault == 'marker' ? 'x' : stage,
        ),
        throwsStateError,
      );
      expect(
        io.posted.where((p) => !p.contains('uploadAction=start')),
        isEmpty,
      );
      if (fault != 'session') expect(await task().staged('lib/x'), stage);
    });
  }
  test('explicit discard removes only the unpublished staging data', () async {
    final stage = await pause();
    await task().discard('lib/x', stage);
    expect(io.posted.single, contains('uploadAction=cancel'));
    expect(await task().staged('lib/x'), isNull);
    expect(io.activeId, isNull);
  });
  test('lost final receipt cannot be resumed as an append', () async {
    final stage = await pause();
    io.lostFinish = true;
    await expectLater(
      task().upload(source(), 'lib', 'x', resumeMarker: stage),
      throwsStateError,
    );
    expect(await task().staged('lib/x'), isNull);
    expect(await task().pending(), isNotNull);
    await expectLater(
      task().upload(source(), 'lib', 'x', resumeMarker: stage),
      throwsStateError,
    );
    expect(
      io.posted.where((p) => p.contains('uploadAction=finish')),
      hasLength(1),
    );
  });
}
