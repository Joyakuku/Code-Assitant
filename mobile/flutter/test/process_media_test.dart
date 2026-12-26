import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/details.dart';
import 'package:code_assistant/history_image.dart';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_process.dart';
import 'package:code_assistant/passive_scope.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'process_fixture.dart';

void main() {
  late ProcessFixture io;
  late Workbench w;
  late Reading reading;
  late OfflineShelf shelf;
  setUp(() async {
    io = ProcessFixture();
    w = Workbench(io);
    await w.connect(machine);
    reading = Reading(w, w.messages[1]);
    shelf = (await w.library.shelf(w.host, scope: w.scope))!;
    io.calls.clear();
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  Future<SavedChat> save({bool include = true, bool files = false}) async {
    final capture = OfflineCapture(w);
    await capture.capture(
      history: false,
      processes: include,
      attachments: files,
      progress: (_) {},
    );
    return shelf.read((await shelf.list()).single);
  }

  Future<HistoryImage> source({
    Reading? target,
    bool body = false,
    bool Function()? active,
  }) async {
    final reader = target ?? reading;
    final page = await reader.process(next: 'cmd');
    final step = rows(page['rows']).single;
    return HistoryImage(
      reader,
      0,
      step: ProcessStepSource(
        reader,
        step,
        next: 'cmd',
        active: active ?? () => true,
      ),
      body: body ? await reader.body(step, 0, null) : null,
    );
  }

  test(
    'baseline process fingerprint for multiple pages agrees with original timeline',
    () async {
      final result = await gatewayProjection([
        '-B',
        '-c',
        r'''
import json
from bridge.features.sessions import sync
from bridge.features.sessions.timeline import Timeline
t=Timeline()
steps=[dict(id=str(n),role='activity',kind='commandExecution',title='步骤 🌙 '+str(n),timestamp=1000+n,toolName='查找',text='命令',output='已完成',status='completed') for n in range(25)]
t.update(dict(id='11111111-1111-4111-8111-111111111111',sequence=1,requests=[],status='idle',turns=[dict(id='t',status='completed',messages=[dict(id='q',role='user',text='检查'),*steps,dict(id='a',role='assistant',phase='final_answer',text='完成')])]),conversation=True)
p=sync.read(t,'recent')['rows'][1]
a=sync.read(t,'process',key=p['key'])
b=sync.read(t,'process',key=p['key'],after=a['next'])
print(json.dumps([p,a,b]))
''',
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final data = rows(jsonDecode(result.stdout));
      expect(data.first['processCount'], 25);
      expect(
        processFingerprint([
          ...rows(data[1]['rows']),
          ...rows(data[2]['rows']),
        ]),
        data.first['version'],
      );
      io.messages[1] = data.first;
      io.extra = data[1];
      await w.refresh();
      final root = w.messages[1];
      final job = OfflineProcessReader(
        w.api,
        w.view!,
        current: () => true,
        remaining: archiveLimit,
        keys: {},
      );
      io.split = true;
      io.extra = {};
      io.baseline = data;
      final rowsAll = await job.collect(root);
      expect(rowsAll.length, 25);
      expect(rowsAll.last['title'], '步骤 🌙 24');
    },
  );
  test('opt in only, even when storing all prior history', () async {
    final capture = OfflineCapture(w);
    await capture.capture(history: true, progress: (_) {});
    expect(io.reads, 0);
    final saved = await shelf.read((await shelf.list()).single);
    expect(saved.messages, saved.readerRows);
    expect(jsonEncode(saved.messages), isNot(contains('flutter test')));
    expect(io.writes, isEmpty);
  });
  for (final tail in [true, false]) {
    test(
      'complete offline group and unicode body in source order from tail=$tail',
      () async {
        io.atTail = tail;
        final saved = await save();
        expect(saved.messages.length, 3);
        expect(saved.readerRows.length, 5);
        expect(saved.readerRows[2]['text'], 'flutter test\n\n全部通过 🌙');
        expect(saved.readerRows[3]['attachments'], [
          {'name': '验收结果.png'},
        ]);
        expect(saved.readerRows[2]['activityOutputOffset'], 14);
        expect(io.reads, 2);
        expect(
          io.calls.where((v) => v.contains(tail ? 'before=pic' : 'after=cmd')),
          hasLength(1),
        );
        expect(jsonEncode(saved.readerRows), isNot(contains(io.digest)));
        expect(io.writes, isEmpty);
      },
    );
  }
  for (final reason in [
    'count',
    'gap',
    'same',
    'turn',
    'version',
    'group',
    'wrong owner',
    'cursor',
    'bad body',
    'watch',
    'lost receipt',
    'malformed',
  ]) {
    test('reject $reason without replacing the old copy', () async {
      final old = await save(include: false);
      switch (reason) {
        case 'count':
          io.messages[1]['processCount'] = 3;
        case 'gap':
          io.secondPage = {'gaps': true};
        case 'same':
          io.secondPage = {
            'rows': [io.command],
          };
        case 'turn':
          io.stepExtra = {'turnId': 't2'};
        case 'version':
          io.stepExtra = {'version': '3' * 24};
        case 'group':
          io.stepExtra = {'title': '另一个操作'};
        case 'wrong owner':
          io.secondPage = {'owner': 'other'};
        case 'cursor':
          io.stepExtra = {'detailCursor': 'other'};
        case 'bad body':
          io.bodyExtra = {'version': 'e' * 24};
        case 'watch':
          io.watchVersion = 'c' * 24;
        case 'lost receipt':
          io.secondPage = {'pending': true};
        case 'malformed':
          io.secondPage = {
            'rows': [io.photo, 'bad'],
          };
      }
      await expectLater(save(), throwsStateError);
      expect((await shelf.list()).single.header, old.entry.header);
      expect(io.writes, isEmpty);
    });
  }
  test('stop during reading does not start the next page or publish', () async {
    final capture = OfflineCapture(w);
    final gate = io.gate = Completer<void>();
    final waiting = capture.capture(
      history: false,
      processes: true,
      progress: (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(io.reads, 1);
    capture.cancelled = true;
    gate.complete();
    await expectLater(waiting, throwsStateError);
    expect(io.reads, 1);
    expect(await shelf.list(), isEmpty);
  });
  test('append refuses a new message shadowing a retained step', () async {
    final prior = await save();
    await expectLater(
      shelf.append(
        w.view!,
        [
          ...w.messages,
          {'key': 'cmd', 'role': 'assistant', 'text': 'later'},
        ],
        prior.entry,
        scope: w.scope,
        current: () => true,
      ),
      throwsStateError,
    );
    expect((await shelf.list()).single.header, prior.entry.header);
  });
  test(
    'manifest cannot substitute a different original for a tool image',
    () async {
      final prior = await save();
      io.originalDigest = '1' * 64;
      await expectLater(save(files: true), throwsStateError);
      expect((await shelf.list()).single.header, prior.entry.header);
      expect(io.offsets, isEmpty);
    },
  );
  test('archive budget checked before fetching more detail', () async {
    final job = OfflineProcessReader(
      w.api,
      w.view!,
      current: () => true,
      remaining: 12,
      keys: {},
    );
    await expectLater(job.collect(reading.root), throwsStateError);
    expect(io.reads, 1);
  });
  test(
    'saved steps and their file survive automatic append and disconnect',
    () async {
      io.revealInBody = true;
      io.onlyPicture = true;
      final saved = await save(files: true);
      final pic = rows(saved.readerRows[3]['attachments']).single;
      expect(pic['digest'], io.digest);
      expect(io.writes, hasLength(1));
      expect(
        await shelf.append(
          w.view!,
          [
            ...w.messages,
            {'key': 'new', 'role': 'assistant', 'text': '之后'},
          ],
          saved.entry,
          scope: w.scope,
          current: () => true,
        ),
        isTrue,
      );
      await w.disconnect();
      io.offline = true;
      io.calls.clear();
      final next = await shelf.read((await shelf.list()).single);
      expect(next.readerRows.length, 6);
      expect(next.readerRows.last['text'], '之后');
      expect(await shelf.attachment(next.entry, pic), io.content);
      expect(io.calls, isEmpty);
    },
  );
  test(
    'step images replay only the selected page before and after the binary request',
    () async {
      final photo = await source();
      expect(await photo.load(), io.content);
      expect(io.calls.where((v) => v.contains('after=cmd')), hasLength(3));
      expect(
        io.calls.where((v) => v.contains('/desktop-images/')).single,
        contains(first),
      );
      expect(io.writes, isEmpty);
    },
  );
  test('body-only image on an empty page retains the step source', () async {
    io.revealInBody = true;
    io.onlyPicture = true;
    final photo = await source(body: true);
    expect(await photo.load(), io.content);
    expect(io.calls.where((v) => v.contains('mode=body')), hasLength(3));
  });
  test('same file name with wrong tool image digest is rejected', () async {
    io.imageExtra = {'desktopId': 'f' * 64};
    final photo = await source();
    await expectLater(photo.load(), throwsStateError);
    expect(io.ranges, hasLength(1));
  });
  for (final reason in [
    'turn',
    'version',
    'name',
    'type',
    'id',
    'duplicate',
    'closed',
    'watch',
    'account',
    'response',
  ]) {
    test('process image refuses changed $reason', () async {
      bool active = true;
      final photo = await source(active: () => active);
      switch (reason) {
        case 'turn':
          io.stepExtra = {'turnId': 't2'};
        case 'version':
          io.stepExtra = {'version': 'd' * 24};
        case 'name':
          io.imageExtra = {'name': 'other.png'};
        case 'type':
          io.imageExtra = {'type': 'file'};
        case 'id':
          io.imageExtra = {'desktopId': '1' * 64};
        case 'duplicate':
          io.extra = {
            'rows': [io.photo, io.photo],
          };
        case 'closed':
          active = false;
        case 'watch':
          io.watchVersion = '3' * 24;
        case 'account':
          io.account = 'e' * 64;
        case 'response':
          io.stepExtra = {'interaction': 'response'};
      }
      await expectLater(photo.load(), throwsA(anything));
      if (reason != 'watch') expect(io.ranges, isEmpty);
      expect(io.writes, isEmpty);
    });
  }
  test(
    'window-only process image cannot be exported or outlive the window',
    () async {
      final window = WindowReader(w, w.chats[1]);
      await window.load();
      final photo = await source(
        target: Reading.window(window, window.messages[1]),
      );
      expect(await photo.load(), io.content);
      expect(photo.path, contains(second));
      await expectLater(photo.export(io.content), throwsStateError);
      window.cancelled = true;
      expect(photo.current, isFalse);
    },
  );
  testWidgets(
    'open image returned only by tool body, navigate back, read split command',
    (t) async {
      io.revealInBody = true;
      io.onlyPicture = true;
      w.preferences = w.preferences.change(
        expandInput: false,
        expandOutput: false,
      );
      await t.pumpWidget(MaterialApp(home: DetailPage(reading, reading.root)));
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f.hitTestable());
        await t.pumpAndSettle();
      }

      await tap(find.text('查看步骤全文'));
      expect(find.text('命令详情'), findsOneWidget);
      expect(find.text('flutter test').hitTestable(), findsOneWidget);
      expect(find.text('复制命令'), findsNothing);
      await tap(find.textContaining('继续读取步骤'));
      expect(find.text('运行结果'), findsOneWidget);
      expect(find.text('全部通过 🌙').hitTestable(), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      await tap(find.text('下一页过程'));
      expect(find.text('验收结果.png'), findsNothing);
      await tap(find.text('查看步骤全文'));
      await t.tap(find.text('验收结果.png').hitTestable());
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      expect(find.byType(HistoryImagePage), findsOneWidget);
      expect(io.ranges, hasLength(1));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
