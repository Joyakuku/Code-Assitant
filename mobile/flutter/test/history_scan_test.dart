import 'dart:async';
import 'package:code_assistant/history_scan.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'deep_fixture.dart';
import 'fixture.dart';

class _DeepResume extends DeepFixture {
  int? capability = 1;
  int ordinaryReads = 0;
  final windows = <Json>[];
  final pending = <Object>[];
  String login = 'c' * 64;
  String identity = 'i';
  Completer<void>? gate;

  @override
  Future<Json> request(String path, [Json? body]) async {
    if (Uri.parse(path).path.endsWith('/sync')) ordinaryReads++;
    if (path == '/api/session/resume') {
      windows.add(Map.of(body!));
      await gate?.future;
      if (pending.isNotEmpty) {
        final answer = pending.removeAt(0);
        if (answer is! Json) throw answer;
        return {
          'entry': 'deepseek',
          'host': 'local',
          'status': 'preparing',
          ...answer,
        };
      }
      final members = await super.request(
        '/api/desktop-sessions/deepseek/list',
      );
      final wire = await super.request(
        '/api/desktop-sessions/deepseek/sync?sessionId=$first&mode=recent&limit=50',
      );
      return {
        'entry': 'deepseek',
        'host': 'local',
        'status': 'ready',
        'member': members['sessions'][0],
        'page': {...wire, 'rows': [], 'index': [], 'unchanged': []},
      };
    }
    final result = await super.request(path, body);
    if (path == '/api/auth') {
      result['sessionSync']['identity'] = identity;
      result['listCacheIdentity'] = login;
      result['sessionResume'] = 1;
      if (capability != null) result['sessionResumeScan'] = capability;
    }
    return result;
  }
}

void main() {
  final a = 'af13' * 8, b = 'be19' * 8;
  for (final supported in [true, false]) {
    test(
      'DSH continuation preserves owner and never issues a delivery, negotiated=$supported',
      () async {
        final io = _DeepResume()..capability = supported ? 1 : null;
        final w = Workbench(io);
        try {
          await w.connect(machine);
          await w.choose(w.api.entries.last);
          expect(w.view?.deep, isTrue);
          const position = TextSelection(baseOffset: 3, extentOffset: 1);
          await w.edit('历史编辑', selection: position);
          final key = w.draftKey;
          await w.disconnect(pause: true);
          if (supported) {
            io.pending.addAll([
              {'reason': 'scan', 'scan': a},
              {'reason': 'scan_reset'},
              {'reason': 'scan', 'scan': b},
            ]);
          }
          await w.resumeSession();
          expect(w.view?.deep, isTrue, reason: w.error);
          expect(w.draftKey, key);
          expect(w.draft, '历史编辑');
          expect(w.cursor, position);
          expect(
            io.windows.map((r) => r['scan']),
            supported ? [null, a, null, b] : [null],
          );
          for (final request in io.windows) {
            expect(request['scanWindow'], supported ? 1 : null);
            expect(Map.of(request)..remove('scan'), io.windows.first);
          }
          expect(io.writes, isEmpty);
          expect(
            io.vault.values.whereType<String>().any((v) => v.contains(a)),
            isFalse,
          );
        } finally {
          w.dispose();
          await io.events.close();
        }
      },
    );
  }

  Future<void> start(Workbench w) async {
    await w.connect(machine);
    await w.choose(w.api.entries.last);
    await w.edit('原地编辑');
    await w.disconnect(pause: true);
  }

  Future<void> waitForDirectory(WidgetTester t) async {
    await t.pump();
    for (final ms in [150, 330, 650, 1210]) {
      await t.pump(Duration(milliseconds: ms));
    }
  }

  testWidgets('an interrupted directory holds the unanswered scan position', (
    t,
  ) async {
    final io = _DeepResume();
    final w = Workbench(io);
    try {
      await start(w);
      final before = io.ordinaryReads;
      io.pending.addAll([
        {'reason': 'scan', 'scan': a},
        {'reason': 'directory'},
        {'reason': 'unavailable'},
        GatewayHttpFailure(503),
        {'reason': 'scan', 'scan': b},
        {'reason': 'unavailable'},
      ]);
      final restore = w.resumeSession();
      await waitForDirectory(t);
      await restore;
      expect(io.windows.map((r) => r['scan']), [null, a, a, a, a, b, b]);
      expect(w.view?.deep, isTrue, reason: w.error);
      expect(w.draft, '原地编辑');
      expect(io.ordinaryReads, before);
      expect(io.writes, isEmpty);
      await w.disconnect();
    } finally {
      w.dispose();
      await io.events.close();
    }
  });

  for (final reason in ['continue', 'reset', 'login', 'identity', 'exit']) {
    testWidgets(
      'negotiated resume keeps its scan through a bounded reconnect: $reason',
      (t) async {
        final io = _DeepResume();
        final w = Workbench(io);
        try {
          await start(w);
          final original = w.displayReading;
          final before = io.ordinaryReads;
          io.pending.addAll([
            {'reason': 'scan', 'scan': a},
            for (int i = 0; i < 5; i++) GatewayHttpFailure(503),
            if (reason == 'reset') {'reason': 'scan_reset'},
            {'reason': 'scan', 'scan': b},
          ]);
          final restore = w.resumeSession();
          await waitForDirectory(t);
          await restore;
          expect(w.connected, isFalse);
          expect(w.displayReading, same(original));
          expect(w.canSubmit, isFalse);
          if (reason == 'login') io.login = 'd' * 64;
          if (reason == 'identity') io.identity = 'another';
          if (reason == 'exit') await w.disconnect();
          await t.pump(const Duration(seconds: 3));
          final ready = reason == 'continue' || reason == 'reset';
          expect(w.connected, ready, reason: w.error);
          if (ready) {
            expect(w.view?.deep, isTrue);
            expect(w.draft, '原地编辑');
          } else {
            await t.pump(const Duration(minutes: 3));
            expect(w.canSubmit, isFalse);
            if (reason != 'login') expect(w.displayReading, isNull);
          }
          expect(io.windows.map((r) => r['scan']), [
            null,
            a,
            a,
            a,
            a,
            a,
            if (ready) ...[a, if (reason == 'reset') null, b],
          ]);
          for (final payload in io.windows) {
            expect(Map.of(payload)..remove('scan'), io.windows.first);
          }
          expect(io.ordinaryReads, before);
          expect(io.writes, isEmpty);
          await w.disconnect();
        } finally {
          w.dispose();
          await io.events.close();
        }
      },
    );
  }

  testWidgets('an automatic reconnect cannot allocate 32 more windows', (
    t,
  ) async {
    final io = _DeepResume();
    final w = Workbench(io);
    try {
      await start(w);
      final before = io.ordinaryReads;
      String token(int i) => i.toRadixString(16).padLeft(32, '0');
      io.pending.addAll([
        for (int i = 1; i <= 24; i++) {'reason': 'scan', 'scan': token(i)},
        for (int i = 0; i < 5; i++) {'reason': 'unavailable'},
        for (int i = 25; i <= 27; i++) {'reason': 'scan', 'scan': token(i)},
      ]);
      final restore = w.resumeSession();
      await waitForDirectory(t);
      await restore;
      expect(io.windows, hasLength(29));
      await t.pump(const Duration(seconds: 3));
      await t.pump(const Duration(minutes: 3));
      expect(io.windows, hasLength(32));
      expect(io.windows[29]['scan'], token(24));
      expect(w.connected, isFalse);
      expect(w.canSubmit, isFalse);
      expect(io.ordinaryReads, before);
      expect(io.writes, isEmpty);
      await w.retryReading();
      expect(io.windows, hasLength(33));
      expect(io.windows.last['scan'], isNull);
      expect(w.draft, '原地编辑');
      await w.disconnect();
    } finally {
      w.dispose();
      await io.events.close();
    }
  });

  for (final failure in [
    GatewayHttpFailure(429),
    GatewayHttpFailure(503, revoked: true),
  ]) {
    testWidgets(
      'a continuation stops at HTTP ${failure.status} revocation=${failure.revoked}',
      (t) async {
        final io = _DeepResume();
        final w = Workbench(io);
        try {
          await start(w);
          io.pending.addAll([
            {'reason': 'scan', 'scan': a},
            failure,
          ]);
          await w.resumeSession();
          await t.pump(const Duration(minutes: 3));
          expect(io.windows.map((r) => r['scan']), [null, a]);
          expect(w.connected, isFalse);
          expect(w.canSubmit, isFalse);
          expect(w.displayReading, failure.denied ? isNull : isNotNull);
          expect(io.writes, isEmpty);
          await w.disconnect();
        } finally {
          w.dispose();
          await io.events.close();
        }
      },
    );
  }

  for (final count in [1, 32]) {
    testWidgets(
      'server exhaustion stops read $count without restart or fallback',
      (t) async {
        final io = _DeepResume();
        final w = Workbench(io);
        try {
          await w.connect(machine);
          await w.choose(w.api.entries.last);
          await w.edit('等待用户重试');
          await w.disconnect(pause: true);
          final local = w.displayReading;
          final originalReads = io.ordinaryReads;
          io.pending.addAll([
            for (int i = 1; i < count; i++)
              {'reason': 'scan', 'scan': i.toRadixString(16).padLeft(32, '0')},
            {'reason': 'scan_exhausted'},
          ]);
          final restore = w.resumeSession();
          await t.pump();
          await t.pump(const Duration(minutes: 3));
          await restore;
          expect(w.connected, isFalse);
          expect(w.canSubmit, isFalse);
          expect(w.displayReading, same(local));
          expect(local!.input, '等待用户重试');
          expect(io.windows, hasLength(count));
          expect(io.ordinaryReads, originalReads);
          expect(io.writes, isEmpty);
          await w.retryReading();
          expect(io.windows, hasLength(count + 1));
          expect(io.windows.last['scan'], isNull);
          expect(w.view?.deep, isTrue);
          expect(w.draft, '等待用户重试');
          await w.disconnect();
        } finally {
          w.dispose();
          await io.events.close();
        }
      },
    );
  }

  testWidgets('cancellation during a scan never requests the next token', (
    t,
  ) async {
    final io = _DeepResume();
    final w = Workbench(io);
    try {
      await w.connect(machine);
      await w.choose(w.api.entries.last);
      await w.disconnect(pause: true);
      io.pending.add({'reason': 'scan', 'scan': a});
      final gate = io.gate = Completer<void>();
      final prior = w.resumeSession();
      await t.pump();
      expect(io.windows, hasLength(1));
      await w.disconnect(pause: true);
      gate.complete();
      await prior;
      expect(io.windows, hasLength(1));
      expect(w.canSubmit, isFalse);
      expect(io.writes, isEmpty);
    } finally {
      w.dispose();
      await io.events.close();
    }
  });

  for (final mode in ['repeat', 'malformed', 'reset', 'budget']) {
    test('history scan bounds $mode', () async {
      var calls = 0;
      final scan = HistoryScan();
      final result = scan.read((token) async {
        calls++;
        if (mode == 'reset') return {'scanReset': true};
        return {
          'pending': true,
          'scan': switch (mode) {
            'malformed' => 'BAD',
            'repeat' => a,
            _ => calls.toRadixString(16).padLeft(32, '0'),
          },
        };
      }, current: () => true);
      await expectLater(result, throwsA(isA<TimeoutException>()));
      expect(
        calls,
        mode == 'malformed'
            ? 1
            : mode == 'budget'
            ? 32
            : 2,
      );
    });
  }

  testWidgets('one deadline across a stalled scan', (t) async {
    final gate = Completer<Json>();
    final scan = HistoryScan(budget: const Duration(seconds: 1));
    expect(scan.permits(const Duration(seconds: 2)), isFalse);
    final request = expectLater(
      scan.read((_) => gate.future, current: () => true),
      throwsA(isA<TimeoutException>()),
    );
    await t.pump(const Duration(seconds: 1));
    await request;
    gate.complete({'scan': a});
    await t.pump();
  });
}
