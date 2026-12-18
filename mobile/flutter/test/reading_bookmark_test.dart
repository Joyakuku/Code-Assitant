import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'bookmark_test.dart' show History;

class SlowStore extends Fixture {
  final started = Completer<void>(), release = Completer<void>();
  final callsByKey = <String>[];
  @override
  Future<void> save(String name, String? value) async {
    if (name == 'reading:slow') {
      callsByKey.add(name);
      if (!started.isCompleted) {
        started.complete();
        await release.future;
      }
    }
    await super.save(name, value);
  }
}

void main() {
  List<Json> example() => [
    for (int i = 0; i < 4; i++)
      {
        'key': 'key-$i',
        'text': '私密消息 $i 🌙',
        'role': 'user',
        if (i.isEven) 'version': 'v$i',
      },
  ];
  for (int index = 0; index < 4; index++) {
    final adjacent = index == 3 ? 2 : index + 1;
    test('bookmark roundtrip at $index retains only coordinates and proof', () {
      final items = example();
      final raw = ReadingPosition.capture(items, index, 14.25).encoded;
      expect(raw, isNot(contains('私密消息')));
      expect(raw, isNot(contains('🌙')));
      final mark = ReadingPosition.parse(raw)!;
      expect(mark.encoded, raw);
      expect(mark.neighbor?.key, items[adjacent]['key']);
      expect(mark.resolve(items, earlier: true)?.offset, 14.25);
      expect(mark.term, isEmpty);
      expect(mark.neighbor?.term, isEmpty);
    });
    for (final action in ['delete', 'replace']) {
      test('$action row $index falls back only to an unchanged neighbor', () {
        final items = example();
        final mark = ReadingPosition.parse(
          ReadingPosition.capture(items, index, 22).encoded,
        )!;
        final other = items[adjacent];
        void change(Json row) {
          if (row.containsKey('version')) {
            row['version'] = 'new';
          } else {
            row['text'] = '改写';
          }
        }

        if (action == 'delete') {
          items.removeAt(index);
        } else {
          change(items[index]);
        }
        final result = mark.resolve(items, earlier: false);
        expect(result?.key, other['key']);
        expect(result?.offset, 0);
        change(other);
        expect(mark.resolve(items, earlier: false), isNull);
      });
    }
  }
  test('duplicate primary or fallback cannot identify a row', () {
    final rows = example();
    final mark = ReadingPosition.capture(rows, 0, 4);
    expect(
      mark.resolve([
        ...rows,
        {...rows.first, 'version': 'new'},
      ], earlier: false),
      isNull,
    );
    expect(mark.resolve([...rows.skip(1), rows[1]], earlier: false), isNull);
  });
  test('unversioned single row never reuses unrelated content', () {
    final row = example()[1];
    final mark = ReadingPosition.parse(
      ReadingPosition.capture([row], 0, 56).encoded,
    )!;
    expect(mark.neighbor, isNull);
    expect(mark.matches({...row}), isTrue);
    for (final field in [
      'role',
      'text',
      'title',
      'output',
      'attachments',
      'turnId',
      'version',
    ]) {
      expect(
        mark.matches({...row, field: 'different'}),
        isFalse,
        reason: field,
      );
    }
  });
  test(
    'old versioned bookmarks remain readable and unverified offsets are ignored',
    () {
      expect(ReadingPosition.parse('["row","v1",42]')?.offset, 42);
      expect(ReadingPosition.parse('["row","",42]'), isNull);
    },
  );
  for (final (i, record) in <Object>[
    [
      2,
      ['a', 'v', ''],
      1,
      ['a', 'v2', ''],
    ],
    [
      2,
      ['a', '', 'abc'],
      1,
      null,
    ],
    [
      2,
      ['a', 'v', 'unexpected'],
      1,
      null,
    ],
    [
      2,
      ['a', 'v', ''],
      1,
      ['b', '', ''],
    ],
    [
      2,
      ['a', 'v', ''],
      1,
      ['b', 'v', '', 9],
    ],
    [
      2,
      ['a', 'v', ''],
      -1,
      null,
    ],
    [
      2,
      ['a', 'v', ''],
      1000001,
      null,
    ],
    [
      2,
      ['', 'v', ''],
      1,
      null,
    ],
    [
      3,
      ['a', 'v', ''],
      1,
      null,
    ],
    [
      2,
      ['a', 'v', ''],
      1,
      'b',
    ],
    [
      2,
      ['a', 'v', ''],
      1,
      null,
      'extra',
    ],
    [
      2,
      ['x' * 4200, 'v', ''],
      1,
      null,
    ],
  ].indexed) {
    test('invalid bookmark $i cannot restore', () {
      expect(ReadingPosition.parse(jsonEncode(record)), isNull);
    });
  }
  for (final clear in [true, false]) {
    test(
      'slow save then ${clear ? 'clear' : 'update'} wins across immediate reopen',
      () async {
        final io = SlowStore();
        final store = ReadingBookmarks(io);
        const mark = ReadingPosition('a', 'v', 9),
            next = ReadingPosition('b', 'v', 20);
        final first = store.save('slow', mark.encoded);
        await io.started.future;
        await store.save('other', mark.encoded);
        expect((await store.read('other'))?.key, 'a');
        final intermediate = store.save('slow', mark.encoded);
        final last = store.save('slow', clear ? null : next.encoded);
        final read = store.read('slow');
        io.release.complete();
        await Future.wait([first, intermediate, last]);
        expect((await read)?.key, clear ? null : 'b');
        expect(io.callsByKey, hasLength(2));
        expect(io.vault['reading:slow'], clear ? null : next.encoded);
        await io.events.close();
      },
    );
  }
  group('main history', () {
    late History io;
    late Workbench w;
    setUp(() async {
      io = History();
      w = Workbench(io);
      await w.connect(machine);
    });
    tearDown(() async {
      expect(io.writes, isEmpty);
      w.dispose();
      await io.events.close();
    });
    Future<void> reopen() async {
      await w.open(w.selected!);
      for (int i = 0; i < 40 && w.seeking; i++) {
        await Future<void>.value();
      }
    }

    test(
      'same key different unversioned content restores the next verified message',
      () async {
        await w.remember(ReadingPosition.capture(w.messages, 0, 34));
        io.messages.first['text'] = '新内容';
        await reopen();
        expect(w.location?.key, 'process-abc');
        expect(w.location?.offset, 0);
        expect(io.count, 0);
        await w.remember(null);
        await reopen();
        expect(w.location, isNull);
      },
    );
    test(
      'deleted target above page boundary prefers exact older result',
      () async {
        final items = [
          {'key': 'old-1', 'version': 'v1'},
          w.messages.first,
        ];
        io.vault['reading:${w.draftKey}'] = ReadingPosition.capture(
          items,
          0,
          24,
        ).encoded;
        await reopen();
        expect(w.location?.key, 'old-1');
        expect(w.location?.offset, 24);
        expect(io.count, 1);
        expect(w.navigation, 1);
      },
    );
    test(
      'verified successor at page boundary waits for the missing anchor',
      () async {
        final items = [
          {'key': 'gone', 'version': 'v1'},
          w.messages.first,
        ];
        io.vault['reading:${w.draftKey}'] = ReadingPosition.capture(
          items,
          0,
          24,
        ).encoded;
        await reopen();
        expect(w.location?.key, 'user');
        expect(w.location?.offset, 0);
        expect(io.count, 1);
        expect(w.navigation, 1);
      },
    );
    test('nearby anchor does not leak across a changed account', () async {
      await w.remember(ReadingPosition.capture(w.messages, 0, 9));
      io.account = 'b' * 64;
      await w.reconnect();
      expect(w.location, isNull);
      expect(io.count, 0);
    });
    test(
      'cancelled fallback scan cannot navigate after its response',
      () async {
        final items = [
          {'key': 'gone', 'version': 'v1'},
          w.messages.first,
        ];
        io.vault['reading:${w.draftKey}'] = ReadingPosition.capture(
          items,
          0,
          24,
        ).encoded;
        io.barrier = Completer<void>();
        await reopen();
        expect(w.seeking, isTrue);
        w.cancelSeek();
        io.barrier!.complete();
        await Future<void>.delayed(Duration.zero);
        expect(w.navigation, 0);
      },
    );
    test(
      'a versionless search result saves proof even without a drag',
      () async {
        final mark = findMessages(w.messages, '项目列表').single.position;
        expect(w.locate(w.generation, mark), isTrue);
        final saved = await w.bookmarks.read(w.draftKey);
        expect(saved?.digest, hasLength(64));
        expect(saved?.term, isEmpty);
        expect(saved?.encoded, isNot(contains('项目列表')));
        w.endSearch();
        expect(w.location?.digest, saved?.digest);
        io.messages.first['text'] = '项目列表更新';
        await reopen();
        expect(w.readableLocation, isNull);
      },
    );
  });
}
