import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:code_assistant/draft_usage.dart';
import 'package:code_assistant/reading_journal.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'background_sync_test.dart' show BackgroundFixture, Host;
import 'fixture.dart';
import 'startup_fixture.dart';

mixin MemoryFrames implements ReadingPort {
  final frames = <String, List<Uint8List>>{};
  int sequence = 0;
  bool fail = false;
  Completer<void>? writing;
  @override
  Future<List<Uint8List>> readFrames(String host) async => [...?frames[host]];
  @override
  Future<void> eraseFrames(String host) async => frames.remove(host);
  @override
  Future<String?> storeFrame(
    String host,
    String? receipt,
    Uint8List data,
  ) async {
    await writing?.future;
    if (fail) throw StateError('unavailable');
    if (receipt != null && (receipt != '$sequence' || frames[host] == null)) {
      return null;
    }
    if (receipt == null) frames[host] = [];
    frames[host]!.add(data);
    return '${++sequence}';
  }
}

class JournalFixture extends StartupFixture with MemoryFrames {}

class PassiveFixture extends BackgroundFixture with MemoryFrames {}

Json row(int i, [String? text]) => {
  'key': 'row-$i',
  'version': 'v$i',
  'role': 'assistant',
  'text': text ?? '第 $i 条',
};

Json record(String text) => {
  'schema': 2,
  'scope': 's',
  'binding': 'one',
  'rows': [row(1, text)],
  'title': 'demo',
  'mark': null,
  'open': [],
  'gaps': [],
  'newTail': false,
};

void main() {
  test('suffix, rewrites, metadata, idempotency and stale receipt', () async {
    final io = JournalFixture(), j = ReadingJournal(io);
    Future<bool> save(Json data) => j.save('host', data, idle: false);
    final base = '🌙' * 1024;
    await save(record(base));
    expect(await save(record(base)), isFalse);
    await save(record('$base增量'));
    final frames = io.frames['host']!;
    expect(frames.last.length, lessThan(200));
    expect(ReadingJournal.restore(frames), record('$base增量'));
    final correction = {...record('改写'), 'newTail': true};
    await save(correction);
    await save({...correction, 'mark': 'new'});
    expect(ReadingJournal.restore(frames), {...correction, 'mark': 'new'});
    expect(jsonDecode(utf8.decode(frames.last)), {'mark': 'new'});
    io.sequence++;
    await save(record('新记录'));
    expect(io.frames['host'], hasLength(1));
    await save({...record('另一会话'), 'binding': 'two'});
    expect(io.frames['host'], hasLength(1));
    expect(ReadingJournal.restore(io.frames['host']!)['binding'], 'two');
    await io.events.close();
  });
  test('suffix chain survives rewrites and dropped keys', () async {
    final io = JournalFixture(), j = ReadingJournal(io);
    final prefix = '🌙' * 4096;
    for (final value in [prefix, '${prefix}a', '${prefix}ab', '改', '改写']) {
      await j.save('h', record(value), idle: false);
    }
    expect(ReadingJournal.restore(io.frames['h']!), record('改写'));
    await j.save('h', {
      ...record(''),
      'rows': [row(2)],
    }, idle: false);
    await j.save('h', record('复用'), idle: false);
    await j.save('h', record('复用键'), idle: false);
    expect(ReadingJournal.restore(io.frames['h']!), record('复用键'));
    await io.events.close();
  });
  test('no detached rows, bad prefix or forged order', () {
    final initial = utf8.encode(jsonEncode(record('hello')));
    for (final data in [
      {
        'set': [
          {...row(1), 'prefix': 4},
        ],
      },
      {
        'order': ['missing'],
      },
      {
        'order': ['row-1', 'row-1'],
      },
      {
        'set': [row(2)],
      },
    ]) {
      expect(
        () => ReadingJournal.restore([initial, utf8.encode(jsonEncode(data))]),
        throwsFormatException,
      );
    }
  });
  test('bounded compaction on idle by bytes or frame count', () async {
    final io = JournalFixture(), j = ReadingJournal(io);
    for (int i = 0; i < 129; i++) {
      await j.save('h', record('$i'), idle: false);
    }
    expect(j.needsCheckpoint, isTrue);
    await j.save('h', record('128'), idle: true);
    expect(io.frames['h'], hasLength(1));
    await j.save('h', record('字' * 100000), idle: false);
    expect(j.needsCheckpoint, isTrue);
    await j.save('h', record('完'), idle: true);
    expect(io.frames['h'], hasLength(1));
    expect(ReadingJournal.restore(io.frames['h']!), record('完'));
    await io.events.close();
  });
  testWidgets(
    'continuous changes commit once per second and pause flushes the suffix',
    (t) async {
      final io = JournalFixture()..active = true;
      io.messages
        ..clear()
        ..add(row(0, '开始'));
      final w = Workbench(io);
      await w.connect(machine);
      await t.pump();
      for (var i = 1; i <= 9; i++) {
        io.messages.last = {...row(0, '开始${'9' * i}'), 'version': 'r$i'};
        await w.refresh(directory: false);
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(io.sequence, 0);
      await t.pump(const Duration(milliseconds: 100));
      expect(io.sequence, 1);
      final host = w.host;
      expect(
        ReadingJournal.restore(io.frames[host]!)['rows'].last['partial'],
        isTrue,
      );
      io.messages.last = {...row(0, '开始9999999999'), 'version': 'later'};
      await w.refresh(directory: false);
      w.hideWindow();
      await t.pump();
      expect(io.sequence, 2);
      expect(
        ReadingJournal.restore(io.frames[host]!)['rows'].last['text'],
        '开始9999999999',
      );
      expect(w.canSubmit, isFalse);
      w.dispose();
      await io.events.close();
    },
  );
  testWidgets(
    'cold restart renders local rows before network and refuses writes',
    (t) async {
      final io = JournalFixture();
      final seed = Workbench(io);
      await seed.connect(machine);
      await seed.edit('合成草稿');
      seed.saveScreen();
      await seed.screenSaved;
      seed.dispose();
      io.gate = Completer<void>();
      final w = Workbench(io);
      final launching = w.startSavedComputer(() => true);
      await t.pump();
      expect(w.displayReading!.rows.last['text'], io.messages.last['text']);
      expect(w.displayReading!.input, '合成草稿');
      expect(w.canSubmit, isFalse);
      expect(io.writes, isEmpty);
      io.gate!.complete();
      await launching;
      expect(w.draft, '合成草稿');
      expect(w.view, isNotNull);
      w.dispose();
      await io.events.close();
    },
  );
  group('launch', () {
    late JournalFixture io;
    late Workbench w;
    late String owner;
    Future<LaunchReading?> cold() =>
        LaunchReading.read(io, w.host, owner, journal: ReadingJournal(io));
    setUp(() async {
      io = JournalFixture();
      w = Workbench(io);
      await w.connect(machine);
      expect(w.view, isNotNull, reason: w.error);
      owner = DraftUsage.owner(w.scope);
      expect(w.localLaunchEnabled, isTrue);
      io.vault['last:${w.scope}'] = w.view!.chat.key;
    });
    tearDown(() async {
      w.dispose();
      await io.events.close();
    });
    test(
      'keeps a distant bookmark, marks gaps and retains last 100 public rows',
      () async {
        w.messages = [
          for (int i = 0; i < 160; i++) row(i),
          {'role': 'tool', 'key': 'secret', 'text': 'FORBIDDEN'},
        ];
        w.location = ReadingPosition.at(w.messages[3], 18);
        w.saveScreen();
        await w.screenSaved;
        final page = (await cold())!;
        expect(page.mark!.offset, 18);
        expect(page.mark!.matches(page.rows.first), isTrue);
        expect(page.rows, hasLength(110));
        expect(page.rows.last['key'], 'row-159');
        expect(page.mountedGaps, contains('row-60'));
        expect(jsonEncode(page.rows), isNot(contains('FORBIDDEN')));
        expect(
          await LaunchReading.read(
            io,
            w.host,
            'different',
            journal: ReadingJournal(io),
          ),
          isNull,
        );
        io.vault.remove('last:${w.scope}');
        expect(await cold(), isNull);
      },
    );
    test(
      'large UTF-16 body keeps a whole trailing character and a visible gap',
      () async {
        w.messages = [row(1, '${'🌙' * 610000}结尾')];
        w.saveScreen();
        await w.screenSaved;
        final page = (await cold())!;
        expect(page.rows.last['text'], endsWith('🌙结尾'));
        expect(page.rows.last['text'], isNot(contains('�')));
        expect(page.mountedGaps, contains('row-1'));
      },
    );
    test(
      'legacy projection remains until a successful commit and opt-out erases both',
      () async {
        final key = 'launch-reading:v1:${w.host}';
        final old = LaunchReading(
          w.scope,
          w.view!.binding,
          'old',
          [row(1)],
          w.preferences,
          null,
          [],
        );
        io.vault[key] = old.encoded;
        expect((await cold())!.title, 'old');
        io.fail = true;
        w.saveScreen();
        await w.screenSaved;
        expect((await cold())!.title, 'old');
        io.fail = false;
        w.saveScreen();
        await w.screenSaved;
        expect(io.vault[key], isNull);
        expect((await cold())!.title, isNot('old'));
        await w.setLaunchReading(false);
        expect(io.frames, isEmpty);
        expect(w.saveScreen(), isNull);
      },
    );
    test('a late save cannot resurrect a cleared record', () async {
      io.writing = Completer<void>();
      w.saveScreen();
      final clearing = w.clearLaunchReading();
      io.writing!.complete();
      await clearing;
      expect(io.frames, isEmpty);
      expect(w.launchReading, isNull);
    });
    test('refused access and temporary conversations are excluded', () {
      w.view!.access['readable'] = false;
      expect(w.saveScreen(), isNull);
      w.view!.access.remove('readable');
      w.view!.meta['temporary'] = true;
      expect(w.saveScreen(), isNull);
    });
  });
  for (final idle in [true, false]) {
    testWidgets(
      'a passive final answer survives a cold read without another request, idle=$idle',
      (t) async {
        final io = PassiveFixture(), host = Host();
        final w = Workbench(io, backgroundHost: host);
        await w.connect(machine);
        await t.pump();
        final owner = DraftUsage.owner(w.scope);
        io.vault['last:${w.scope}'] = w.view!.chat.key;
        await w.edit('独立草稿');
        io.messages.addAll([
          {
            ...row(78, '原问题'),
            'role': 'user',
            'kind': 'userMessage',
            'turnId': 'closing',
            'turnStatus': 'completed',
            'originalQuestion': true,
          },
          {
            ...row(79, '工具详情'),
            'role': 'activity',
            'kind': 'processPage',
            'turnId': 'closing',
            'turnStatus': 'completed',
          },
          {
            ...row(80),
            'kind': 'agentMessage',
            'phase': 'final_answer',
            'turnId': 'closing',
            'turnStatus': 'completed',
          },
        ]);
        w.hideWindow();
        await t.pump();
        expect(w.suspended, isTrue);
        expect(w.canSubmit, isFalse);
        expect(w.launchReading!.revision, greaterThan(0));
        expect(w.launchReading!.mountedRows!.last['key'], 'row-80');
        io.confirmedEmpty = idle;
        io.running = 0;
        if (idle) io.waiting = 0;
        io.taskRev++;
        io.signals.add(null);
        await t.pump();
        await w.screenSaved;
        final before = io.calls.length;
        final page = await LaunchReading.read(
          io,
          w.host,
          owner,
          journal: ReadingJournal(io),
        );
        expect(page!.rows.last['key'], 'row-80');
        expect(
          page.rows.singleWhere((r) => r['key'] == 'row-78')['summary'],
          idle ? '思考与执行' : null,
        );
        expect(jsonEncode(page.rows), isNot(contains('工具详情')));
        expect(jsonEncode(page.rows), isNot(contains('独立草稿')));
        expect(io.calls.length, before);
        expect(w.draft, '独立草稿');
        expect(io.writes, isEmpty);
        w.dispose();
        await t.pump();
        await io.signals.close();
        await io.shutdown();
      },
    );
  }
}
