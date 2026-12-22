import 'dart:async';
import 'dart:io';
import 'package:code_assistant/history_image.dart';
import 'package:code_assistant/reading.dart';
import 'dart:typed_data';
import 'package:code_assistant/attachments.dart';
import 'package:code_assistant/documents.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/project_transfer.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart' show MaterialApp;
import 'package:flutter_test/flutter_test.dart';
import 'file_fixture.dart';
import 'fixture.dart';

void main() {
  late FileFixture io;
  late Workbench w;
  late ProjectReader reader;
  setUp(() async {
    io = FileFixture();
    w = Workbench(io);
    await w.connect(machine);
    reader = ProjectReader(w);
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  TestDocument source([int n = 33]) =>
      TestDocument('图 + #.txt', Uint8List(n)..fillRange(0, n, 57));
  test(
    'picker pauses the transport and waits for foreground authentication',
    () async {
      final selected = Completer<Document?>();
      final future = w.withPicker(() => selected.future);
      w.pausePicker();
      final file = source();
      selected.complete(file);
      await Future<void>.delayed(Duration.zero);
      expect(w.picking, isTrue);
      expect(w.pickerPaused, isTrue);
      await w.resumePicker();
      expect(await future, file);
      expect(w.picking, isFalse);
      expect(io.subscriptions, 2);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'cancelled selection and changed session release any returned document',
    () async {
      expect(await w.withPicker<Document?>(() async => null), isNull);
      final file = source();
      final request = w.withPicker(() async {
        await w.open(w.chats[1]);
        return file;
      });
      await expectLater(request, throwsStateError);
      expect(file.closed, isTrue);
      expect(io.posted, isEmpty);
    },
  );
  test(
    'Windows project images keep the original drive path across draft restore',
    () {
      DraftAttachment reference(String absolute) =>
          DraftAttachment.project('assets/图.png', false, {
            'kind': 'file',
            'name': '图.png',
            'path': 'assets/图.png',
            'absolutePath': absolute,
          });
      final path = r'C:\Project files\assets\图.png';
      final attachment = reference(path);
      expect(DraftAttachment(attachment.row).reference!['absolutePath'], path);
      for (final bad in [
        r'C:assets\图.png',
        r'C:\project\..\assets\图.png',
        r'C:\project\assets\图.png:stream',
        r'C:\project\other\图.png',
        r'\\server\share\assets\图.png',
        r'\\?\C:\project\assets\图.png',
      ]) {
        expect(() => reference(bad), throwsStateError);
      }
    },
  );
  test(
    'attachment-only delivery and project references survive reconnect and isolate drafts',
    () async {
      for (final entry in w.api.entries.take(2)) {
        await w.choose(entry);
        await w.uploadAttachment(w.view!, source());
        final id = w.files.single.id;
        expect(Uri.parse(io.posted.last).queryParameters['name'], '图 + #.txt');
        await w.attachReference(w.view!, 'lib', true);
        await expectLater(
          w.attachReference(w.view!, 'lib', true),
          throwsStateError,
        );
        await w.open(w.chats[1]);
        expect(w.files, isEmpty);
        await w.open(w.chats.first);
        await w.reconnect();
        expect(w.files, hasLength(2));
        expect(w.canSubmit, isTrue);
        await w.act(w.view!, 'send');
        expect(io.bodies.last['attachments'], [id]);
        expect(io.bodies.last['references'], [
          {'path': 'lib', 'absolutePath': '/demo/Atlas/lib'},
        ]);
        expect(w.files, isEmpty);
        await w.reconnect();
        expect(w.files, isEmpty);
      }
      await w.choose(w.api.entries.last);
      expect(canUpload(w.view!), isFalse);
      await expectLater(
        w.uploadAttachment(w.view!, source()),
        throwsStateError,
      );
    },
  );
  test(
    'lost upload persists as GET only and cannot be sent until reconciled',
    () async {
      io.lostUpload = true;
      await expectLater(
        w.uploadAttachment(w.view!, source()),
        throwsStateError,
      );
      await w.reconnect();
      final file = w.files.single;
      expect(file.checking, isTrue);
      await w.edit('test');
      await w.act(w.view!, 'send');
      await expectLater(
        w.uploadAttachment(w.view!, source()),
        throwsStateError,
      );
      expect(io.posted, hasLength(1));
      expect(io.writes, isEmpty);
      await w.checkAttachment(file);
      expect(w.canSubmit, isTrue);
      expect(Uri.parse(io.calls.last).queryParameters['name'], isNull);
      expect(io.posted, hasLength(1));
    },
  );
  test(
    'wrong receipt, changed version, invalid name and changed reference fail closed',
    () async {
      io.badReceipt = true;
      await expectLater(
        w.uploadAttachment(w.view!, source()),
        throwsStateError,
      );
      expect(w.files.single.checking, isTrue);
      await w.removeFile(w.files.single);
      io.uploadVersion = '2' * 24;
      await expectLater(
        w.uploadAttachment(w.view!, source()),
        throwsStateError,
      );
      await expectLater(
        w.uploadAttachment(w.view!, TestDocument('../x', Uint8List(1))),
        throwsStateError,
      );
      await expectLater(
        w.uploadAttachment(
          w.view!,
          TestDocument('x', Uint8List(1), length: 20 * mib + 1),
        ),
        throwsStateError,
      );
      expect(io.posted, hasLength(1));
      await w.attachReference(w.view!, 'README.md', false);
      io.replaceReference = true;
      await w.act(w.view!, 'send');
      expect(io.writes, isEmpty);
      expect(w.files, hasLength(1));
    },
  );
  test('ten-item and combined byte limits enforced before transfer', () async {
    for (int i = 0; i < 10; i++) {
      await w.uploadAttachment(w.view!, source());
    }
    await expectLater(w.uploadAttachment(w.view!, source()), throwsStateError);
    expect(io.posted, hasLength(10));
    expect(
      () => DraftAttachment.validate([
        for (final f in w.files) DraftAttachment({...f.row, 'size': 20 * mib}),
      ]),
      throwsStateError,
    );
  });
  test(
    'project upload checks 1 MiB blocks, chained hash and empty file',
    () async {
      for (final n in [0, 2 * mib + 37]) {
        io.posted.clear();
        final file = source(n);
        final upload = ProjectTransfer(reader);
        expect(await upload.upload(file, 'lib', 'test #.bin'), isFalse);
        expect(io.content, file.bytes);
        expect(
          io.posted.map((p) => Uri.parse(p).queryParameters['uploadAction']),
          [
            'start',
            if (n > 0) ...['append', 'append', 'append'],
            'finish',
          ],
        );
        expect(await upload.pending(), isNull);
        await expectLater(upload.upload(source(), '', 'x'), throwsStateError);
      }
    },
  );
  test(
    'lost publish receipt checks hash by range without a second finish',
    () async {
      io.lostFinish = true;
      await expectLater(
        ProjectTransfer(reader).upload(source(), 'lib', 'x'),
        throwsStateError,
      );
      await w.reconnect();
      final task = ProjectTransfer(ProjectReader(w));
      final marker = (await task.pending())!;
      expect(await task.verifyUpload(marker), isTrue);
      expect(io.ranges, ['bytes=0-0']);
      await expectLater(task.upload(source(), 'lib', 'x'), throwsStateError);
      expect(
        io.posted.where((p) => p.contains('uploadAction=finish')),
        hasLength(1),
      );
      expect(io.posted.last, contains('uploadAction=finish'));
      await task.acknowledge(marker);
      expect(await task.pending(), isNull);
    },
  );
  test(
    'cancel, changed size, bad block receipt, policy and unsafe path never publish',
    () async {
      await expectLater(
        ProjectTransfer(reader).upload(source(), '../', 'x'),
        throwsStateError,
      );
      io.policy = 1;
      await expectLater(
        ProjectTransfer(reader).upload(source(mib + 1), '', 'x'),
        throwsStateError,
      );
      expect(io.posted, isEmpty);
      io.policy = 20;
      await expectLater(
        ProjectTransfer(
          reader,
        ).upload(TestDocument('x', Uint8List(3), length: 2), '', 'x'),
        throwsStateError,
      );
      late ProjectTransfer task;
      task = ProjectTransfer(reader, progress: (_, _) => task.cancel());
      await expectLater(
        task.upload(source(mib + 1), '', 'x'),
        throwsStateError,
      );
      io.badReceipt = true;
      await expectLater(
        ProjectTransfer(reader).upload(source(), '', 'x'),
        throwsStateError,
      );
      expect(
        io.posted.where((p) => p.contains('uploadAction=cancel')),
        hasLength(3),
      );
      expect(
        io.posted.where((p) => p.contains('uploadAction=finish')),
        isEmpty,
      );
    },
  );
  test(
    'verified download uses strong validator, cleans temporary bytes, supports ZIP and empty files',
    () async {
      for (final n in [4 * mib + 13, 17, 0]) {
        final dir = n == 17;
        io.content = Uint8List(n);
        final transfer = ProjectTransfer(reader);
        final info = await transfer.info(dir ? 'lib' : 'test.txt', dir);
        late File cached;
        expect(
          await transfer.download(info, (file, name) async {
            expect(name, dir ? 'lib.zip' : 'test.txt');
            cached = file;
            expect(await file.length(), n);
            return true;
          }),
          isTrue,
        );
        expect(await cached.exists(), isFalse);
        if (dir) expect(io.calls.any((p) => p.contains('archive=1')), isTrue);
      }
      expect(io.validators[1], startsWith('"sha256-'));
    },
  );
  test(
    'mismatched range, tag and content never reach Android export',
    () async {
      for (final mode in ['range', 'hash', 'tag']) {
        io.wrongRange = mode == 'range';
        io.badDigest = mode == 'hash';
        io.changedTag = mode == 'tag';
        if (io.changedTag) io.content = Uint8List(4 * mib + 1);
        final transfer = ProjectTransfer(reader);
        final info = await transfer.info('x', false);
        await expectLater(
          transfer.download(info, (_, _) async => fail('exported')),
          throwsStateError,
        );
      }
    },
  );

  test('picker resumes once and refuses an account switch', () async {
    final selected = Completer<Document>();
    final file = source();
    final future = w.withPicker(() => selected.future);
    w.pausePicker();
    io.account = 'c' * 64;
    selected.complete(file);
    final rejected = expectLater(future, throwsStateError);
    await Future.wait([w.resumePicker(), w.resumePicker()]);
    await rejected;
    expect(w.connected, isFalse);
    expect(file.closed, isTrue);
    expect(io.posted, isEmpty);
  });

  HistoryImage historical(Map<String, dynamic> ref) {
    final message = w.messages.first;
    message['turnId'] = 'turn';
    message['attachments'] = [
      {'type': 'localImage', 'name': 'Atlas.png', ...ref},
    ];
    return HistoryImage(Reading(w, message), 0);
  }

  for (final mismatch in [true, false]) {
    testWidgets(
      'history viewer distinguishes verification and decoding failure ($mismatch)',
      (tester) async {
        io.badDigest = mismatch;
        io.content = Uint8List.fromList([0, 1, 2]);
        final image = historical({'desktopId': '1' * 64});
        await tester.pumpWidget(MaterialApp(home: HistoryImagePage(image)));
        await tester.pumpAndSettle();
        expect(
          find.textContaining(mismatch ? '获取或校验失败' : '无法解码'),
          findsOneWidget,
        );
        expect(io.ranges, hasLength(1));
        expect(io.writes, isEmpty);
      },
    );
  }

  test(
    'history image endpoints use only scoped upload and desktop identifiers',
    () async {
      for (final ref in [
        {'url': 'https://invalid.example/path'},
        {'uploadId': '../evil'},
        {'uploadId': first, 'desktopId': '1' * 64},
        {'uploadId': first, 'type': 'file'},
      ]) {
        await expectLater(historical(ref).load(), throwsStateError);
      }
      expect(io.ranges, isEmpty);
      for (final entry in w.api.entries.take(2)) {
        await w.choose(entry);
        final image = historical({'uploadId': second});
        expect(image.path, contains('/uploads/$second/preview?host='));
        expect(await image.load(), io.content);
        final desktop = historical({'desktopId': '1' * 64});
        expect(desktop.path, contains('/desktop-images/'));
        expect(await desktop.load(), io.content);
        expect(image.current, isFalse);
      }
      expect(io.writes, isEmpty);
    },
  );

  test(
    'image is discarded on invalid hash, stale version or session switch',
    () async {
      final image = historical({'desktopId': '1' * 64});
      io.badDigest = true;
      await expectLater(image.load(), throwsStateError);
      io.badDigest = false;
      io.watchVersion = '2' * 24;
      await expectLater(image.load(), throwsStateError);
      await w.open(w.chats[1]);
      await expectLater(image.load(), throwsStateError);
      expect(io.ranges, hasLength(2));
    },
  );

  test(
    'confirmed name conflict releases marker and cancels only staging',
    () async {
      final transfer = ProjectTransfer(reader);
      io.nameConflict = true;
      await expectLater(
        transfer.upload(source(), 'lib', 'x'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'reason',
            contains('同名文件'),
          ),
        ),
      );
      expect(io.posted.last, contains('uploadAction=cancel'));
      expect(await transfer.pending(), isNull);
      expect(String.fromCharCodes(io.content), 'Atlas project');
      io.nameConflict = false;
      await ProjectTransfer(reader).upload(source(), 'lib', 'other');
    },
  );
}
