import 'dart:async';
import 'dart:math';
import 'package:code_assistant/answers.dart';
import 'package:code_assistant/side_chat.dart';
import 'side_fixture.dart';
import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

final Json events = jsonDecode(
  File('../../tests/fixtures/mobile-timeline.json').readAsStringSync(),
);
List<Json> records(List keys) => [
  for (final key in keys)
    {
      'key': key,
      'version': '1' * 24,
      'turnId': key,
      'role': 'user',
      'originalQuestion': true,
      'text': 'row $key',
    },
];

class WindowFixture extends Fixture {
  Json frame = {};
  Json? earlier;
  Completer<void>? pause;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final result = await super.request(path, body);
    final mode = Uri.parse(path).queryParameters['mode'];
    if (mode == 'older' && earlier != null) {
      await pause?.future;
      return earlier!;
    }
    if (mode != 'recent') return result;
    return {
      ...result,
      'rows': records(frame['recent'] ?? events['initial']),
      'before': frame['before'] ?? 'a',
      if (frame['pending'] == true) 'pending': true,
      if (frame['denied'] == true) 'readable': false,
    };
  }
}

void main() {
  testBoundaries();
  testRepair();
  for (final c in rows(events['cases'])) {
    test('active reading window survives ${c["name"]}', () async {
      final io = WindowFixture();
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
      });
      await w.connect(machine);
      await w.remember(ReadingPosition.at(w.messages[1], 17));
      io.frame = c;
      await w.refresh(directory: false);
      final keys = w.messages.map((x) => x['key']).toList();
      if (c['denied'] != true) expect(keys, containsAllInOrder(c['visible']));
      expect(keys.toSet().length, keys.length);
      if (c['denied'] == true) {
        expect(w.view, isNull);
        expect(keys, isEmpty);
      } else {
        expect(w.readableLocation?.key, events['anchor']);
        expect(w.readableLocation?.offset, 17);
        expect(keys.last, c['tail']);
      }
      expect(io.writes, isEmpty);
    });
  }
}

class SideWindowFixture extends SideFixture {
  bool burst = false;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    if (!path.contains('mode=recent') || !children.keys.any(path.contains)) {
      return data;
    }
    return {
      ...data,
      'rows': records(burst ? ['p', 'q', 'r'] : events['initial']),
      'before': burst ? 'p' : 'a',
    };
  }
}

void testBoundaries() {
  test('ten windows of streaming input, history and repeated pressure', () {
    final session = SessionStore()..viewportAnchor = 'i4';
    session.editor.change('跨页保持输入', null);
    String key(int i) => 'i$i';
    int index(Json row) => int.parse(str(row['key']).substring(1));
    List<Json> page(int first, int stop) =>
        records([for (int i = first; i < stop; i++) key(i)]);
    session.commit(TimelineWindow(page(0, 20)), '');
    final original = session.rows[4];
    var cursor = '';
    for (int step = 1; step <= 360; step++) {
      final end = 20 + step * 10;
      final candidate = session.timeline.recent(
        page(end - 20, end),
        more: true,
        anchor: session.protectedKey,
      );
      cursor = session.commit(candidate.window, cursor);
      if (step % 9 == 0 && session.timeline.gaps.isNotEmpty) {
        final right = session.timeline.gaps.last;
        final stop = int.parse(right.substring(1));
        final first = max(0, stop - 20);
        final next = session.timeline.fill(
          right,
          page(first, stop),
          more: first > 0,
        );
        cursor = session.commit(next, cursor, incoming: key(first));
      }
      if (step % 12 == 0) {
        cursor = session.commit(session.timeline, cursor, pressure: true);
        expect(session.rows.length, lessThanOrEqualTo(100));
      }
      final items = session.rows;
      expect(items.length, lessThanOrEqualTo(TimelineWindow.maxRows));
      expect(items.singleWhere((r) => r['key'] == 'i4'), same(original));
      expect(index(items.last), end - 1);
      for (var i = 1; i < items.length; i++) {
        final delta = index(items[i]) - index(items[i - 1]);
        expect(delta, greaterThan(0));
        expect(session.timeline.gaps.contains(items[i]['key']), delta > 1);
      }
      expect(session.editor.text, '跨页保持输入');
    }
  });
  test('a mirrored input is visible once without implying a complete turn', () {
    final entries = records(['q', 'second', 'tail']);
    for (final row in entries) {
      row['turnId'] = 't';
      row['turnStatus'] = 'completed';
    }
    entries[1]['originalQuestion'] = false;
    entries[2]
      ..['role'] = 'assistant'
      ..['phase'] = 'final_answer';
    final wire = <String, dynamic>{'before': 'second', 'rows': entries};
    final projected = const TimelineWindow([])
        .recent(TimelineWindow.page(wire), more: true, anchor: null)
        .window
        .withContext(wire);
    expect(projected.items, entries);
    expect(projected.gaps, {'second'});
    expect(collectAnswers(projected.items, breaks: projected.gaps), isEmpty);
    final aligned = projected.fill('second', [entries.first], more: false);
    expect(aligned.gaps, isEmpty);
    final updated = aligned
        .recent(TimelineWindow.page(wire), more: true, anchor: 'q')
        .window
        .withContext(wire);
    expect(updated.items, entries);
    expect(updated.gaps, isEmpty);
  });

  for (final id in [SideFixture.saved, SideFixture.temporary]) {
    test(
      'side burst stays separate from parent, temporary=${id == SideFixture.temporary}',
      () async {
        final io = SideWindowFixture();
        final root = Workbench(io);
        addTearDown(() async {
          root.dispose();
          await io.events.close();
          await io.ledger.events.close();
        });
        await root.connect(machine);
        final space = SideSpace(root);
        final side = SideReader(space, (await space.directory()).find(id)!);
        await side.refresh();
        side.session.viewportAnchor = 'b';
        final held = side.messages[1];
        io.burst = true;
        await side.refresh();
        expect(side.messages[1], same(held));
        expect(side.session.timeline.gaps, {'p'});
        expect(side.messages.last['key'], 'r');
        expect(root.session.timeline.gaps, isEmpty);
        expect(io.writes, isEmpty);
      },
    );
  }

  test(
    'two contiguous pages close a gap without losing the active prefix',
    () async {
      final io = WindowFixture();
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
      });
      await w.connect(machine);
      await w.remember(ReadingPosition.at(w.messages[1], 17));
      final held = w.messages[1];
      io.frame = rows(events['cases']).singleWhere((c) => c['name'] == 'burst');
      await w.refresh(directory: false);
      expect(w.session.timeline.gaps, {'p'});
      io.earlier = {
        'before': 'm',
        'rows': records(['m', 'n', 'o']),
      };
      await w.older(gap: 'p');
      expect(w.session.timeline.gaps, {'m'});
      io.earlier = {'before': 'c', 'rows': records('cdefghijkl'.split(''))};
      await w.older(gap: 'm');
      expect(w.session.timeline.gaps, isEmpty);
      expect(w.messages.map((r) => r['key']).join(), 'abcdefghijklmnopqr');
      expect(w.messages[1], same(held));
      expect(w.readableLocation?.offset, 17);
      expect(io.writes, isEmpty);
    },
  );

  test('a shared turn cannot grant whole-answer actions across a gap', () {
    final messages = <Json>[
      {
        'key': 'q',
        'role': 'user',
        'turnId': 't',
        'turnStatus': 'completed',
        'text': 'q',
      },
      {
        'key': 'a',
        'role': 'assistant',
        'turnId': 't',
        'turnStatus': 'completed',
        'phase': 'final_answer',
        'text': 'a',
      },
    ];
    expect(collectAnswers(messages), contains('a'));
    expect(collectAnswers(messages, breaks: {'a'}), isEmpty);
  });

  test('a late gap page cannot replace a later commit', () async {
    final io = WindowFixture();
    final w = Workbench(io);
    addTearDown(() async {
      w.dispose();
      await io.events.close();
    });
    await w.connect(machine);
    await w.remember(ReadingPosition.at(w.messages[1], 17));
    io.frame = rows(events['cases']).singleWhere((c) => c['name'] == 'burst');
    await w.refresh(directory: false);
    io.pause = Completer();
    io.earlier = {
      'before': 'c',
      'rows': records(['c', 'd', 'late']),
    };
    final pending = w.older(gap: 'p');
    io.frame = {
      'before': 'p',
      'recent': ['p', 'q', 'r', 's'],
    };
    await w.refresh(directory: false);
    io.pause!.complete();
    await pending;
    expect(w.messages.map((r) => r['key']).join(), 'abcdpqrs');
    expect(w.session.timeline.gaps, {'p'});
  });

  test(
    'deterministic range replay, idempotence, bounded rows and pressure',
    () {
      for (final seed in [0, 1, 13, 87, 1001]) {
        final rng = Random(seed);
        final reference = <String>[];
        var view = const TimelineWindow([]);
        for (int step = 0; step < 100; step++) {
          final added = rng.nextInt(9) + 1;
          for (int i = 0; i < added; i++) {
            reference.add('item-${reference.length}');
          }
          final update = reference.skip(max(0, reference.length - 20)).toList();
          final fresh = records(update);
          final candidate = view
              .recent(fresh, more: reference.length > 20, anchor: 'item-1')
              .window;
          view = candidate.bounded('item-1');
          final repeated = view
              .recent(
                records(update),
                more: reference.length > 20,
                anchor: 'item-1',
              )
              .window
              .bounded('item-1');
          expect(repeated.items, view.items, reason: 'seed $seed step $step');
          expect(repeated.gaps, view.gaps);
          expect(view.items.length, lessThanOrEqualTo(TimelineWindow.maxRows));
          final keys = view.items.map((r) => r['key']).toSet();
          expect(keys.length, view.items.length);
          expect(keys, contains(reference.last));
          if (reference.length >= 2) expect(keys, contains('item-1'));
          expect(
            view.items.map((r) => r['key']),
            reference.where(keys.contains),
          );
          for (int i = 1; i < view.items.length; i++) {
            final index = reference.indexOf(view.items[i]['key']);
            expect(
              view.gaps.contains(view.items[i]['key']),
              reference[index - 1] != view.items[i - 1]['key'],
            );
          }
        }
        final trimmed = view.bounded('item-1', pressure: true);
        expect(trimmed.items.length, lessThanOrEqualTo(100));
        expect(trimmed.items[1]['key'], 'item-1');
        expect(trimmed.items.last['key'], reference.last);
      }
    },
  );
}

class RepairFixture extends Fixture {
  final key = "${'d' * 24}-0";
  final tailKey = "${'e' * 24}-0";
  bool revised = false;
  String mode = 'edit';
  int repairs = 0;
  Completer<void>? pending;
  final started = Completer<void>();

  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    final q = Uri.parse(path).queryParameters;
    if (q['mode'] == 'recent') {
      return {
        ...data,
        'rows': records([if (!revised) key, tailKey]),
        'before': revised ? tailKey : key,
        'sourceVersion': (revised ? '2' : '1') * 24,
      };
    }
    if (q['mode'] != 'range') return data;
    expect(q['start'], key);
    expect(q['end'], key);
    expect(q['limit'], '1');
    if (!started.isCompleted) started.complete();
    await pending?.future;
    repairs++;
    final deleted = mode == 'deleted' || mode == 'weak';
    return {
      ...data,
      if (mode != 'legacy') 'sourceVersion': (mode == 'stale' ? '1' : '2') * 24,
      if (mode == 'denied') 'readable': false,
      if (mode == 'foreign')
        'meta': {...obj(data['meta']), 'owner': 'someone else'},
      'reset': deleted,
      'range': {
        'complete': !deleted,
        if (!deleted) ...{'start': key, 'end': key},
      },
      'deleted': [if (mode == 'deleted') key],
      'rows': [
        if (!deleted)
          {
            ...records([key]).single,
            'text': '修订',
            'version': '3' * 24,
          },
      ],
    };
  }
}

void testRepair() {
  for (final mode in [
    'edit',
    'stale',
    'legacy',
    'deleted',
    'weak',
    'denied',
    'foreign',
    'moved',
  ]) {
    test('history repair requires a live range proof - $mode', () async {
      final io = RepairFixture()..mode = mode;
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
      });
      await w.connect(machine);
      w.session.viewportAnchor = io.key;
      final old = w.messages.first;
      io.revised = true;
      if (mode == 'moved') io.pending = Completer();
      final reading = w.refresh(directory: false);
      if (mode == 'moved') {
        await io.started.future;
        w.session.viewportAnchor = io.tailKey;
        io.pending!.complete();
      }
      await reading;
      expect(io.repairs, 1);
      if (mode == 'deleted') {
        expect(w.messages.single['key'], io.tailKey);
      } else if (mode == 'edit') {
        expect(w.messages.first['text'], '修订');
        expect(w.messages.last['key'], io.tailKey);
      } else if (mode == 'denied' || mode == 'foreign') {
        expect(w.view, isNull);
        expect(w.messages, isEmpty);
      } else {
        expect(w.messages.first, same(old));
      }
      expect(io.writes, isEmpty);
    });
  }
  test('memory pressure retains the pivot, tail, cursor and editor', () async {
    final io = WindowFixture();
    final w = Workbench(io);
    addTearDown(() async {
      w.dispose();
      await io.events.close();
    });
    await w.connect(machine);
    await w.edit('没有发出去的输入');
    w.messages = records(List.generate(270, (i) => 'r$i'));
    w.session.viewportAnchor = 'r70';
    w.trimMemory();
    expect(w.messages.length, lessThanOrEqualTo(100));
    expect(w.messages.last['key'], 'r269');
    expect(w.messages.map((r) => r['key']), contains('r70'));
    expect(w.before, w.messages.first['key']);
    expect(w.session.timeline.gaps, hasLength(1));
    expect(w.draft, '没有发出去的输入');
    expect(io.writes, isEmpty);
  });
}
