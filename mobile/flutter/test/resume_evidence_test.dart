import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'resume_latency_test.dart' show ResumeFixture;

class _Evidence extends ResumeFixture {
  String directory = 'ready';
  AuthFailure? rejected;
  bool incomplete = false, preparing = false;
  AuthFailure? streamDenied;
  Completer<void>? exactGate;
  int resumed = 0;

  @override
  Stream<void> updates(List<Json> specs) {
    if (streamDenied != null) throw GatewayIdentityRejected(streamDenied!);
    return super.updates(specs);
  }

  final reads = <String>[];

  @override
  Future<Json> respond(String path, Json? body) async {
    final uri = Uri.parse(path);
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
    if (path == '/api/auth' && incomplete) {
      result['sessionSync'] = {'version': 1};
    }
    if (uri.path == '/api/sessions') {
      final exact = uri.queryParameters['member'] == first;
      reads.add(exact ? 'member' : 'list');
      if (exact) await exactGate?.future;
      final members = rows(result['sessions']);
      if (directory == 'short' && !exact || directory == 'absent') {
        result['sessions'] = members.where((r) => r['id'] != first).toList();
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
  });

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
    for (final state in ['pending', 'absent', 'denied']) {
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
