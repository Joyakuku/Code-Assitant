import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'resume_latency_test.dart' show ResumeFixture;

class _Evidence extends ResumeFixture implements ForegroundNetworkWake {
  final available = StreamController<void>.broadcast();
  @override
  Stream<void> get networkReady => available.stream;
  String directory = 'ready';
  AuthFailure? rejected;
  bool incomplete = false, preparing = false, revoked = false;
  AuthFailure? streamDenied;
  Completer<void>? exactGate;
  int resumed = 0;

  @override
  Stream<void> updates(List<Json> specs) {
    if (streamDenied != null) throw GatewayIdentityRejected(streamDenied!);
    return super.updates(specs);
  }

  final reads = <String>[];
  bool offlineRoute = false;
  int? limited;

  @override
  Future<void> connect(String host, void Function(String) report) async {
    await super.connect(host, report);
    if (offlineRoute) throw PrivateFailure.fromPhase('route_offline');
  }

  @override
  Future<Json> respond(String path, Json? body) async {
    final uri = Uri.parse(path);
    if (path == '/api/auth' && limited != null) {
      throw GatewayHttpFailure(limited!);
    }
    if (path == '/api/auth' && rejected != null) {
      throw GatewayIdentityRejected(rejected!);
    }
    if (path == '/api/session/resume') {
      resumed++;
      if (preparing || directory != 'ready') {
        return {
          'entry': 'codex',
          'host': 'local',
          'status': preparing ? 'preparing' : 'missing',
        };
      }
    }
    final result = await super.respond(path, body);
    if (path == '/api/auth' && revoked) {
      result['authStatus'] = 'revoked';
    }
    if (path == '/api/auth' && incomplete) {
      result['sessionSync'] = {'version': 1};
    }
    if (uri.path == '/api/sessions') {
      final exact = uri.queryParameters['member'] == first;
      reads.add(exact ? 'member' : 'list');
      if (directory == 'route') throw const PrivateRouteChanged();
      if (exact) await exactGate?.future;
      final members = rows(result['sessions']);
      if (directory == 'short' && !exact || directory == 'absent') {
        result['sessions'] = members.where((r) => r['id'] != first).toList();
      }
      if (directory == 'disconnected') {
        return {'complete': true, 'connected': false, 'sessions': []};
      }
      if (directory == 'pending') {
        return {'pending': true, 'complete': false, 'sessions': []};
      }
      if (directory == 'denied') {
        members.first['access'] = {'readable': false};
        result['sessions'] = members;
      }
    }
    return result;
  }
}

void main() {
  const selection = TextSelection(baseOffset: 3, extentOffset: 1);
  late _Evidence io;
  late Workbench w;

  setUp(() async {
    io = _Evidence();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('保留文字', selection: selection);
    io.reads.clear();
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
    await io.available.close();
  });

  testWidgets('positive authenticated flag cannot override revocation', (
    t,
  ) async {
    await w.disconnect(pause: true);
    io.revoked = true;
    await w.resumeSession();
    await t.pump(const Duration(minutes: 1));
    expect(w.connected, isFalse);
    expect(w.displayReading, isNull);
    expect(w.canSubmit, isFalse);
    expect(io.resumed, 0);
    expect(io.reads, isEmpty);
  });

  for (final preview in [true, false]) {
    testWidgets(
      'an eight-second network handoff resumes once preview=$preview',
      (t) async {
        await t.runAsync(() => w.setLaunchReading(preview));
        await w.disconnect(pause: true);
        final local = w.displayReading;
        io.offlineRoute = true;
        await w.resumeSession();
        await t.pump(const Duration(seconds: 8));
        expect(w.canSubmit, isFalse);
        expect(w.displayReading, same(local));
        expect(io.attempts, hasLength(4));
        io.offlineRoute = false;
        await t.pump(const Duration(seconds: 2));
        expect(w.view?.chat.id, first);
        expect(w.draft, '保留文字');
        expect(w.cursor, selection);
        expect(w.canSubmit, isTrue);
        expect(io.attempts, hasLength(5));
        await w.disconnect();
      },
    );
  }

  testWidgets('a missed retry waits for focus and coalesces repeated resume', (
    t,
  ) async {
    await w.disconnect(pause: true);
    io.offlineRoute = true;
    await w.resumeSession();
    WidgetsBindingState.foreground = false;
    try {
      await t.pump(const Duration(seconds: 12));
      expect(io.attempts, hasLength(2));
      io.offlineRoute = false;
    } finally {
      WidgetsBindingState.foreground = true;
    }
    w.showWindow();
    w.showWindow();
    await t.pump();
    expect(io.attempts, hasLength(3));
    expect(w.canSubmit, isTrue);
    expect(w.cursor, selection);
    await w.disconnect();
  });

  testWidgets(
    'network retry stops after four attempts and cannot cross a manual exit',
    (t) async {
      await w.disconnect(pause: true);
      io.offlineRoute = true;
      await w.resumeSession();
      await t.pump(const Duration(minutes: 3));
      expect(io.attempts, hasLength(6));
      expect(w.displayReading, isNotNull);
      expect(w.canSubmit, isFalse);
      await w.retryReading();
      final attempts = io.attempts.length;
      await w.disconnect();
      io.offlineRoute = false;
      w.showWindow();
      await t.pump(const Duration(minutes: 1));
      expect(io.attempts, hasLength(attempts));
      expect(w.connected, isFalse);
    },
  );

  for (final result in ['online', 'stillOffline', 'cancelled', 'denied']) {
    testWidgets('one route event after prolonged outage result=$result', (
      t,
    ) async {
      await w.disconnect(pause: true);
      final local = w.displayReading;
      io.offlineRoute = true;
      await w.resumeSession();
      await t.pump(const Duration(minutes: 2));
      expect(io.attempts, hasLength(6));
      expect(io.available.hasListener, isTrue);
      expect(w.displayReading, same(local));
      expect(w.canSubmit, isFalse);
      if (result == 'cancelled') await w.disconnect();
      if (result == 'denied') io.revoked = true;
      io.offlineRoute = result == 'stillOffline';
      for (int i = 0; i < 20; i++) {
        io.available.add(null);
      }
      await t.pump();
      expect(io.available.hasListener, isFalse);
      expect(io.attempts, hasLength(result == 'cancelled' ? 6 : 7));
      await t.pump(const Duration(minutes: 5));
      // If the signal races another loss, only five timer slots remain.
      expect(
        io.attempts,
        hasLength(
          result == 'stillOffline'
              ? 12
              : result == 'cancelled'
              ? 6
              : 7,
        ),
      );
      expect(io.available.hasListener, isFalse);
      expect(w.canSubmit, result == 'online');
      if (result == 'online') {
        expect(w.draft, '保留文字');
        expect(w.cursor, selection);
        expect(w.view?.chat.id, first);
      } else {
        expect(w.view, isNull);
        if (result == 'stillOffline') {
          expect(w.displayReading, same(local));
        } else {
          expect(w.displayReading, isNull);
        }
      }
      await w.disconnect();
    });
  }

  testWidgets(
    'network wake, gateway 503 and route flap share the same retry budget',
    (t) async {
      await w.disconnect(pause: true);
      final local = w.displayReading;
      io.offlineRoute = true;
      await w.resumeSession();
      await t.pump(const Duration(minutes: 2));
      expect(io.available.hasListener, isTrue);
      io.offlineRoute = false;
      io.limited = 503;
      for (int i = 0; i < 20; i++) {
        io.available.add(null);
      }
      await t.pump();
      expect(io.attempts, hasLength(7));
      expect(io.available.hasListener, isFalse);
      expect(w.displayReading, same(local));
      expect(w.canSubmit, isFalse);
      io.offlineRoute = true;
      await t.pump(const Duration(seconds: 10));
      expect(io.attempts, hasLength(8));
      expect(io.available.hasListener, isFalse);
      io.offlineRoute = false;
      for (int i = 0; i < 20; i++) {
        io.available.add(null);
      }
      await t.pump(const Duration(seconds: 14));
      expect(io.attempts, hasLength(8));
      io.limited = null;
      await t.pump(const Duration(seconds: 1));
      expect(io.attempts, hasLength(9));
      expect(w.connected, isTrue);
      expect(w.draft, '保留文字');
      expect(w.cursor, selection);
      expect(w.canSubmit, isTrue);
      await t.pump(const Duration(minutes: 5));
      expect(io.attempts, hasLength(9));
      await w.disconnect();
    },
  );

  for (final swapped in [false, true]) {
    testWidgets(
      'initial directory route change rechecks the same owner swapped=$swapped',
      (t) async {
        await w.disconnect();
        io.directory = 'route';
        await w.connect(machine);
        final count = io.attempts.length;
        expect(w.canSubmit, isFalse);
        io.directory = 'ready';
        if (swapped) io.nextIdentity = 'new-owner';
        await t.pump(const Duration(seconds: 2));
        expect(io.attempts, hasLength(count + 1));
        expect(w.connected, !swapped);
        expect(w.view?.chat.id, swapped ? null : first);
        expect(w.canSubmit, !swapped);
        if (swapped) expect(w.displayReading, isNull);
        await w.disconnect();
      },
    );
  }

  for (final status in [400, 401, 403, 409, 429, 501, 505, 511]) {
    testWidgets('no background replay after authentication status $status', (
      t,
    ) async {
      await w.disconnect(pause: true);
      io.limited = status;
      await w.resumeSession();
      final count = io.attempts.length;
      io.limited = null;
      await t.pump(const Duration(minutes: 1));
      expect(io.attempts, hasLength(count));
      expect(w.canSubmit, isFalse);
      await w.disconnect();
    });
  }

  test('a short legacy list still verifies the exact warm target', () async {
    await w.disconnect(pause: true);
    io.directory = 'short';
    await w.resumeSession();
    expect(io.reads, ['list', 'member']);
    expect(w.view?.chat.id, first);
    expect(w.draft, '保留文字');
    expect(w.cursor, selection);
  });

  for (final fast in [false, true]) {
    for (final state in ['pending', 'disconnected', 'absent', 'denied']) {
      test('restore directory $state with sessionResume=$fast', () async {
        io.fast = fast;
        await w.disconnect(pause: true);
        final local = w.displayReading!;
        io.directory = state;
        await w.resumeSession();
        expect(w.canSubmit, isFalse);
        expect(w.view, isNull);
        if (state == 'denied') {
          expect(w.displayReading, isNull);
          expect(w.draft, isEmpty);
          return;
        }
        expect(w.displayReading, same(local));
        expect(local.input, '保留文字');
        expect(w.error, isNot(contains('身份已变化')));
        io.directory = 'ready';
        await w.retryReading();
        expect(w.view?.chat.id, first);
        expect(w.draft, '保留文字');
        expect(w.cursor, selection);
      });
    }
  }

  testWidgets(
    'late membership from an old attempt cannot revoke a newer owner',
    (t) async {
      await w.disconnect(pause: true);
      io.directory = 'short';
      final hold = io.exactGate = Completer<void>();
      final previous = w.resumeSession();
      await t.pump();
      expect(io.reads, ['list', 'member']);
      await w.disconnect(pause: true);
      io.directory = 'ready';
      await w.resumeSession();
      final current = w.view;
      expect(current?.chat.id, first);
      io.directory = 'denied';
      hold.complete();
      await previous;
      expect(w.view, same(current));
      expect(w.draft, '保留文字');
      await w.disconnect();
    },
  );

  testWidgets('denial while opening the ready stream blocks further reads', (
    t,
  ) async {
    io.fast = true;
    await w.disconnect(pause: true);
    io.preparing = true;
    io.streamDenied = AuthFailure.expired;
    final resume = w.resumeSession();
    await t.pump();
    for (final millis in [150, 330, 660, 1300]) {
      await t.pump(Duration(milliseconds: millis));
    }
    await resume;
    expect(io.resumed, 1);
    expect(w.error, contains('登录已过期'));
    expect(w.displayReading, isNull);
    expect(w.canSubmit, isFalse);
  });

  for (final transport in [false, true]) {
    test(
      'recheck retains specific incomplete auth reason transport=$transport',
      () async {
        if (transport) {
          io.rejected = AuthFailure.incomplete;
        } else {
          io.incomplete = true;
        }
        await w.refreshOnline();
        expect(w.error, contains('身份信息不完整'));
        expect(w.accessRevision, 1);
        expect(w.canSubmit, isFalse);
        expect(w.displayReading, isNull);
        expect(w.view, isNull);
      },
    );
  }
}
