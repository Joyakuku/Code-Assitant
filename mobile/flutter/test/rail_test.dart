import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/activity_feed.dart';
import 'package:code_assistant/catalog.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'rail_fixture.dart';

void main() {
  final desktop = Entry('codex', '', false);
  final large = [
    first,
    second,
    for (int i = 0; i < 1001; i++)
      'aaaaaaaa-1111-4111-8111-${i.toString().padLeft(12, '0')}',
  ];
  for (final id in ['codex', cli]) {
    for (final size in [0, 1, 500, 501, 1000, 1003]) {
      test('$id bounded activity subscription scope $size', () {
        final e = Entry(id, '', false);
        final ids = large.take(size).toList();
        final specs = activityTopics(e, [...ids, ...ids]);
        expect(
          specs.length,
          size == 0
              ? 0
              : size <= 500
              ? 1
              : 2,
        );
        expect(
          utf8.encode(jsonEncode({'specs': specs})).length,
          lessThan(60000),
        );
        for (final s in specs) {
          expect(s.keys, unorderedEquals(['kind', 'hosts']));
          expect(s['kind'], 'activity');
          expect(obj(s['hosts']).keys.single, id == cli ? cli : 'local');
          expect(obj(s['hosts']).values.single.length, lessThanOrEqualTo(500));
        }
        expect([
          for (final s in specs) ...obj(s['hosts']).values.single as List,
        ], ids.take(1000));
      });
    }
  }
  test('skip invalid scope', () {
    for (final id in ['deepseek', 'wsl:x', 'unknown', 'codex:']) {
      expect(activityTopics(Entry(id, '', false), [first]), isEmpty);
    }
    expect(activityTopics(desktop, [first, 'bad']), isEmpty);
  });

  late RailFixture io;
  late ActivityFeed feed;
  late Map<String, Activity> states;
  final tick = const Duration(milliseconds: 150);
  Future<void> start(
    WidgetTester t, {
    bool many = false,
    bool supported = true,
    bool revoke = false,
  }) async {
    io = RailFixture()
      ..supported = supported
      ..sessionRunning = true;
    if (revoke) io.noSupportAfter = 1;
    states = {};
    feed = ActivityFeed(
      Gateway(io),
      desktop,
      many ? large : [first, second],
      () => true,
      (data) => states = data,
    )..start();
    await t.pump();
    await t.pump(tick);
    expect(states[first], Activity.running);
  }

  void check(String name, WidgetTesterCallback callback) {
    testWidgets(name, (t) async {
      try {
        await callback(t);
        expect(io.maximum, 1);
        expect(io.writes, isEmpty);
        expect(
          io.calls.where((p) => p != '/api/activity' && p != '/api/auth'),
          isEmpty,
        );
      } finally {
        feed.close();
        await io.shutdown();
      }
    });
  }

  Future<void> change(WidgetTester t) async {
    for (int i = 0; i < 50; i++) {
      io.streams.last.add(null);
    }
    await t.pump();
    await t.pump(tick);
  }

  check(
    'two topic batches, overflow retains badges and refreshes on schedule',
    (t) async {
      await start(t, many: true);
      expect(io.specs.single, hasLength(2));
      expect(io.batches.map((q) => q.length), [500, 500, 3]);
      io.sessionRunning = false;
      io.awaiting = second;
      io.drop = true;
      await change(t);
      expect(io.batches.map((q) => q.length), [500, 500, 3, 500, 500]);
      expect(states[first], isNull);
      expect(states[second], Activity.awaiting);
      expect(states[large.last], Activity.running);
      await t.pump(const Duration(seconds: 20));
      expect(states[large.last], Activity.none);
      expect(io.specs, hasLength(1));
    },
  );
  check('slow read coalesces changes with no parallel activity request', (
    t,
  ) async {
    await start(t);
    final gate = io.gate = Completer<void>();
    await change(t);
    io.sessionRunning = false;
    await change(t);
    await change(t);
    expect(io.batches, hasLength(2));
    gate.complete();
    await t.pump();
    await t.pump(tick);
    expect(io.batches, hasLength(3));
    expect(states[first], Activity.none);
  });
  for (final status in [401, 403]) {
    for (final stream in [true, false]) {
      check(
        'deny $status stream=$stream clears all badges and ignores late results',
        (t) async {
          await start(t);
          if (stream) {
            final gate = io.gate = Completer<void>();
            await change(t);
            io.streams.single.addError(GatewayHttpFailure(status));
            await t.pump();
            expect(states, isEmpty);
            gate.complete();
          } else {
            io.status = status;
            await change(t);
          }
          await t.pump(const Duration(minutes: 1));
          expect(states, isEmpty);
          expect(io.streams.single.hasListener, false);
          expect(io.batches, hasLength(2));
        },
      );
    }
  }
  for (final revoke in [false, true]) {
    check('both auth checks needed for subscription revoke=$revoke', (t) async {
      await start(t, supported: revoke, revoke: revoke);
      expect(io.specs, isEmpty);
      io.noSupportAfter = null;
      io.supported = true;
      await t.pump(const Duration(seconds: 8));
      expect(io.specs, hasLength(1));
      io.supported = false;
      await change(t);
      expect(io.streams.single.hasListener, false);
      await t.pump(const Duration(seconds: 8));
      expect(io.batches, hasLength(4));
    });
  }
  check('closure and stream failure retry once then keep polling', (t) async {
    await start(t);
    await io.streams.single.close();
    await t.pump(const Duration(seconds: 3));
    expect(io.streams, hasLength(2));
    io.streams.last.addError(TimeoutException('simulated'));
    await t.pump();
    await t.pump(const Duration(seconds: 3));
    expect(io.batches, hasLength(3));
    await t.pump(const Duration(seconds: 8));
    expect(io.batches, hasLength(4));
    expect(io.streams, hasLength(2));
  });
  check('read failure clears badges then rechecks capability', (t) async {
    await start(t);
    io.fail = true;
    await change(t);
    expect(states, isEmpty);
    expect(io.streams.single.hasListener, false);
    io.fail = false;
    await t.pump(const Duration(seconds: 8));
    expect(states[first], Activity.running);
    expect(io.streams, hasLength(2));
  });

  for (final entry in [0, 1, 2]) {
    testWidgets(
      'visible drawer entry $entry preserves root and drops covered stream',
      (t) async {
        io = RailFixture()..sessionRunning = true;
        final store = ProviderContainer(
          overrides: [transportProvider.overrideWithValue(io)],
        );
        final w = store.read(workbenchProvider);
        t.view.physicalSize = const Size(390, 820);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        try {
          await w.connect(machine);
          if (entry != 0) await w.choose(w.api.entries[entry]);
          await w.edit('原输入');
          final before = w.selected, subscriptions = io.subscriptions;
          await t.pumpWidget(
            UncontrolledProviderScope(
              container: store,
              child: const AssistantApp(),
            ),
          );
          await t.pumpAndSettle();
          expect(io.specs, isEmpty);
          await t.tap(find.byTooltip('对话列表'));
          await t.pumpAndSettle();
          if (entry == 2) {
            expect(io.specs, isEmpty);
            expect(io.batches, isEmpty);
            return;
          }
          expect(
            obj(io.specs.single.first['hosts']).keys.single,
            entry == 0 ? 'local' : cli,
          );
          final drawer = find.byType(Drawer);
          await t.tap(
            find.descendant(of: drawer, matching: find.text('Atlas')),
          );
          await t.pumpAndSettle();
          io.awaiting = second;
          io.sessionRunning = false;
          await change(t);
          await t.pumpAndSettle();
          expect(find.text('1 待回应'), findsOneWidget);
          expect(io.batches, hasLength(2));
          await t.tap(find.byTooltip('筛选对话'));
          await t.pumpAndSettle();
          expect(io.streams.single.hasListener, false);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(io.streams, hasLength(2));
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(io.streams.last.hasListener, false);
          expect(io.subscriptions, subscriptions);
          expect(w.draft, '原输入');
          expect(w.selected, same(before));
          expect(io.writes, isEmpty);
        } finally {
          await t.pumpWidget(const SizedBox());
          store.dispose();
          await io.shutdown();
        }
      },
    );
  }
}
