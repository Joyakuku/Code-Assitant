import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/network_timing.dart';
import 'package:code_assistant/main.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/timing.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'resume_latency_test.dart' show ResumeFixture;

class _Gateway extends ResumeFixture {
  final requests = <String>[];
  String? problem;
  Completer<void>? olderGate, resumeGate, clientsGate;
  int resumes = 0, olderAttempts = 0;
  GatewayHttpFailure? historyFailure;
  bool longHistory = false;
  bool negotiate = false;
  List<Json> topics = [];
  @override
  Stream<void> updates(List<Json> specs) {
    topics = specs;
    return super.updates(specs);
  }

  @override
  Future<Json> respond(String path, Json? body) async {
    final uri = Uri.parse(path);
    requests.add(uri.path);
    if (path == '/api/clients') await clientsGate?.future;
    if (uri.queryParameters['mode'] == 'older') {
      olderAttempts++;
      await olderGate?.future;
      if (historyFailure case final failure?) throw failure;
      if (longHistory && olderAttempts <= 4) {
        return {
          'before': 'cursor-$olderAttempts',
          'rows': [
            {
              'key': 'older-$olderAttempts',
              'version': 'v1',
              'role': 'user',
              'text': '过渡',
            },
          ],
        };
      }
    }
    if (path == '/api/session/resume') {
      resumes++;
      final gate = resumeGate;
      resumeGate = null;
      await gate?.future;
      switch (problem) {
        case 'denied':
          throw GatewayHttpFailure(403);
        case 'session_denied':
          throw GatewayHttpFailure(403, code: 'session_denied');
        case 'unavailable':
          throw GatewayHttpFailure(503);
        case 'desktop':
          throw GatewayHttpFailure(409, code: 'desktop_unavailable');
        case 'cursor':
          throw GatewayHttpFailure(409, code: 'sync_cursor_changed');
        case '404':
          throw GatewayHttpFailure(404);
        case 'reload':
        case 'absent':
        case 'revoked':
        case 'conflict':
          return {
            'entry': 'codex',
            'host': 'local',
            'status': problem == 'reload' ? 'preparing' : 'missing',
            'reason': problem,
          };
        case 'preparing':
        case 'missing':
          return {'entry': 'codex', 'host': 'local', 'status': problem};
      }
    }
    final result = await super.respond(path, body);
    if (negotiate && path == '/api/auth') {
      result['sessionContinuity'] = 1;
      result['updateTopics'] = ['list', 'local-list', 'session'];
    }
    if (path == '/api/session/resume') {
      final page = obj(result['page']);
      if (negotiate) page['continuity'] = 'c' * 32;
      switch (problem) {
        case 'cross':
          result['host'] = 'other';
        case 'account':
          page['meta']['draftAccountIdentity'] = 'e' * 64;
        case 'forged':
          result['member']['temporary'] = true;
        case 'readonly':
          page['meta']['access']['canSend'] = false;
        case 'repair':
        case 'broken':
          page['index'][0]['version'] = '8' * 24;
      }
    } else if (uri.queryParameters['mode'] == 'recent' && resumes > 0) {
      result['index'] = [
        for (final row in messages) {...row}..remove('text'),
      ];
      result['unchanged'] = <String>[];
      if (problem == 'broken') result['index'][0]['order'] = 100;
    }
    return result;
  }
}

class _IndexedGateway extends _Gateway implements FrameTransport {
  bool revoked = false, directoryRestricted = false;
  @override
  Stream<Set<int>> observedUpdates(
    List<Json> specs,
    void Function() observed, {
    void Function(Set<int>)? unavailable,
  }) => updates(specs).map((_) {
    observed();
    return {0};
  });

  @override
  Future<Json> respond(String path, Json? body) async {
    final result = await super.respond(path, body);
    if (directoryRestricted && Uri.parse(path).path == '/api/sessions') {
      result['sessions'][0]['access']['readOnly'] = true;
    }
    if (revoked && Uri.parse(path).path == '/api/sessions') {
      result['sessions'] = [];
    }
    return result;
  }
}

void main() {
  final thisRail = Object();
  late _Gateway io;
  late Workbench w;
  for (final away in [const Duration(seconds: 2), const Duration(hours: 4)]) {
    testWidgets(
      'two-request handoff keeps geometry and selection after $away',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(412, 792);
        addTearDown(t.view.reset);
        final source = _Gateway()..fast = true;
        source.messages.removeRange(1, source.messages.length);
        source.messages.first['text'] = '固定会话位置';
        final app = Workbench(source);
        await app.connect(machine);
        await app.edit(
          '保留文字',
          selection: const TextSelection(baseOffset: 3, extentOffset: 1),
        );
        final container = ProviderContainer(
          overrides: [workbenchProvider.overrideWith((_) => app)],
        );
        addTearDown(() async {
          container.dispose();
          await source.events.close();
        });
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        final row = find.text('固定会话位置', findRichText: true),
            field = find.byType(TextField).last;
        final list = find.byType(CustomScrollView).first;
        final pos = t.widget<CustomScrollView>(list).controller!.position;
        final input = t.widget<TextField>(field).controller!;
        final anchor = t.getRect(row),
            editor = t.getRect(field),
            selection = input.selection;
        void stable() {
          expect(t.getRect(row), anchor);
          expect(t.getRect(field), editor);
          expect(t.widget<TextField>(field).controller, same(input));
          expect(
            t.widget<CustomScrollView>(list).controller!.position,
            same(pos),
          );
          expect(input.selection, selection);
        }

        source.requests.clear();
        final gate = source.resumeGate = Completer();
        final clients = source.clientsGate = Completer();
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]) {
          t.binding.handleAppLifecycleStateChanged(state);
        }
        await t.pump(away);
        for (final state in [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          t.binding.handleAppLifecycleStateChanged(state);
        }
        await t.pump();
        stable();
        expect(app.canSubmit, isFalse);
        expect(source.requests, ['/api/auth', '/api/session/resume']);
        for (var i = 0; i < 5; i++) {
          await t.pump(const Duration(milliseconds: 16));
          stable();
        }
        gate.complete();
        await t.pump();
        stable();
        expect(app.canSubmit, isTrue);
        clients.complete();
        for (var i = 0; i < 12; i++) {
          await t.pump(const Duration(milliseconds: 16));
          stable();
        }
        expect(app.view?.chat.id, first);
        expect(app.draft, '保留文字');
        await t.pumpWidget(const SizedBox.shrink());
        await app.disconnect();
      },
    );
  }
  test(
    'negotiated checkpoint travels only on the exact resumed topic',
    () async {
      io.negotiate = true;
      if (!w.suspended) await w.disconnect(pause: true);
      await w.resumeSession();
      expect(io.resumeBody?['continuity'], 1);
      expect(io.topics.map((v) => v['kind']), ['local-list', 'session']);
      expect(io.topics.first.containsKey('continuity'), isFalse);
      expect(io.topics.last['continuity'], 'c' * 32);
    },
  );

  testWidgets('nested readOnly in a directory event withdraws write access', (
    t,
  ) async {
    final source = _IndexedGateway()
      ..fast = true
      ..negotiate = true;
    final app = Workbench(source);
    try {
      await app.connect(machine);
      await app.edit('之前允许发送');
      expect(app.canSubmit, isTrue);
      source.directoryRestricted = true;
      source.events.add(null);
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(app.canSubmit, isFalse);
      expect(source.writes, isEmpty);
    } finally {
      app.dispose();
      await source.events.close();
    }
  });

  for (final reopen in [false, true]) {
    testWidgets('local membership changes revoke after sidebar cycle=$reopen', (
      t,
    ) async {
      final source = _IndexedGateway()
        ..fast = true
        ..negotiate = true;
      final app = Workbench(source);
      try {
        await app.connect(machine);
        await app.disconnect(pause: true);
        await app.resumeSession();
        expect(source.topics.first['kind'], 'local-list');
        final mounted = app.view;
        if (reopen) {
          app.rail(thisRail, true);
          await app.requestDirectory();
          expect(source.topics.first['kind'], 'local-list');
          final streams = source.subscriptions;
          source.calls.clear();
          source.events.add(null);
          await t.pump();
          await t.pump(const Duration(milliseconds: 500));
          expect(source.calls.single, isNot(contains('member=')));
          expect(app.chats.length, greaterThan(1));
          app.rail(thisRail, false);
          expect(source.subscriptions, streams);
          expect(source.topics.first['kind'], 'local-list');
          expect(app.view, same(mounted));
        }
        source.calls.clear();
        source.events.add(null);
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        expect(source.calls.single, contains('member=$first'));
        expect(app.view, same(mounted));
        source.revoked = true;
        source.events.add(null);
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        expect(app.view, isNull);
        expect(app.canSubmit, isFalse);
        expect(source.writes, isEmpty);
      } finally {
        app.dispose();
        await source.events.close();
      }
    });
  }

  setUp(() async {
    io = _Gateway()..fast = true;
    w = Workbench(io);
    await w.connect(machine);
    await w.edit(
      '保留文字',
      selection: const TextSelection(baseOffset: 3, extentOffset: 1),
    );
    w.timing.network.select(NetworkLevel.light);
    io.requests.clear();
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  testWidgets(
    '500 isolated recoveries keep the scoped target, text and reverse selection',
    (t) async {
      const selection = TextSelection(baseOffset: 3, extentOffset: 1);
      for (final scenario in [
        'short',
        'long',
        'rapid',
        'offline',
        'recreated',
      ]) {
        for (int i = 0; i < 100; i++) {
          if (scenario == 'recreated') {
            w.dispose();
            w = Workbench(io);
            await w.startSavedComputer(() => true);
          } else {
            await w.disconnect(pause: true);
            expect(w.canSubmit, isFalse);
            await t.pump(switch (scenario) {
              'short' => const Duration(seconds: 1),
              'long' => const Duration(hours: 4),
              _ => Duration.zero,
            });
            if (scenario == 'offline') {
              io.problem = 'unavailable';
              await w.resumeSession();
              expect(w.displayReading, isNotNull);
              expect(w.canSubmit, isFalse);
              io.problem = null;
              await w.retryReading();
            } else {
              if (scenario == 'rapid') {
                final gate = io.resumeGate = Completer();
                final stale = w.resumeSession();
                await t.pump();
                await w.disconnect(pause: true);
                gate.complete();
                await stale;
              }
              await w.resumeSession();
            }
          }
          expect(w.view?.chat.id, first, reason: '$scenario $i');
          expect(w.draft, '保留文字', reason: '$scenario $i');
          expect(w.cursor, selection, reason: '$scenario $i');
          expect(io.writes, isEmpty);
        }
      }
      await w.disconnect();
    },
  );
  test(
    'only public scalar text is reusable and new grants replace old grants',
    () async {
      io.messages[0]['toolPayload'] = 'sensitive';
      io.messages[1]['editable'] = true;
      await w.disconnect(pause: true);
      final local = w.launchReading! as WarmReading;
      expect(local.retained.length, 31);
      expect(jsonEncode(local.retained), isNot(contains('sensitive')));
      expect(jsonEncode(local.retained), isNot(contains('editable')));
      io.problem = 'readonly';
      io.messages[1]['editable'] = false;
      io.messages[2]['version'] = '6' * 24;
      io.messages[2]['text'] = '在线更改';
      final gate = io.clientsGate = Completer();
      await w.resumeSession();
      expect(w.view?.chat.id, first);
      expect(w.messages[1]['editable'], isFalse);
      expect(w.messages[2]['text'], '在线更改');
      expect(w.canSubmit, isFalse);
      expect(w.timing.network.offered, 31);
      expect(w.timing.network.reused, 30);
      expect(
        io.resumeBody!['binding'],
        sha256.convert(utf8.encode(local.binding)).toString(),
      );
      expect(jsonEncode(io.resumeBody), isNot(contains('阅读连续性检查')));
      expect(io.requests.take(2), ['/api/auth', '/api/session/resume']);
      expect(w.chats, hasLength(1));
      expect(io.requests, isNot(contains('/api/clients')));
      w.rail(thisRail, true);
      gate.complete();
      await w.requestDirectory();
      expect(w.chats.length, greaterThan(1));
      w.rail(thisRail, false);
      w.timing.network.select(NetworkLevel.off);
      expect(w.timing.network.offered, 0);
      expect(w.timing.network.reused, 0);
    },
  );
  for (final disable in ['preview', 'delta']) {
    test('disabled $disable still uses one full resume page', () async {
      if (disable == 'preview') await w.setLaunchReading(false);
      if (disable == 'delta') w.recovery = w.recovery.change(delta: false);
      await w.disconnect(pause: true);
      if (disable == 'preview') expect(w.launchReading, isNull);
      await w.resumeSession();
      expect(io.resumeBody!['known'], isEmpty);
      expect(w.messages, hasLength(32));
      expect(w.view?.chat.id, first);
    });
  }
  for (final error in [
    'denied',
    '404',
    'cross',
    'account',
    'revoked',
    'conflict',
    'forged',
    'broken',
  ]) {
    test(
      'reject $error without legacy discovery or stale write grants',
      () async {
        await w.disconnect(pause: true);
        io.problem = error;
        await w.resumeSession();
        expect(w.launchReading, isNull);
        expect(w.view, isNull);
        expect(w.canSubmit, isFalse);
        expect(io.requests, isNot(contains('/api/clients')));
        expect(
          io.requests.where((p) => p.endsWith('/sync')).length,
          error == 'broken' ? 1 : 0,
        );
        expect(io.writes, isEmpty);
      },
    );
  }
  test(
    'only one unconditional read repairs a malformed version index',
    () async {
      await w.disconnect(pause: true);
      io.problem = 'repair';
      await w.resumeSession();
      expect(io.requests.where((p) => p.endsWith('/sync')), hasLength(1));
      expect(w.view?.chat.id, first);
      expect(w.timing.events.any((e) => e.stage == Stage.deltaRepair), isTrue);
    },
  );
  for (final reason in ['missing', 'absent', 'reload']) {
    test('$reason rechecks original member before rejoining', () async {
      await w.disconnect(pause: true);
      io.problem = reason;
      await w.resumeSession();
      expect(w.launchReading, isNull);
      expect(w.view?.chat.id, first);
      expect(w.chats, isNotEmpty);
      expect(io.requests.where((p) => p.endsWith('/sync')), isNotEmpty);
    });
  }
  test(
    'offline retry retains input and rejects a late session response',
    () async {
      await w.disconnect(pause: true);
      io.problem = 'unavailable';
      await w.resumeSession();
      final local = w.displayReading!;
      w.typeLocally(local, '最新输入', const TextSelection.collapsed(offset: 2));
      io.problem = null;
      final gate = io.resumeGate = Completer();
      final stale = w.retryReading();
      await Future<void>.delayed(Duration.zero);
      await w.disconnect(pause: true);
      await w.resumeSession();
      final current = w.view;
      expect(current, isNotNull);
      gate.complete();
      await stale;
      expect(w.view, same(current));
      expect(w.draft, '最新输入');
      expect(w.cursor!.extentOffset, 2);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'a changed cursor requires a fresh, exact member and one new page',
    () async {
      await w.disconnect(pause: true);
      io.problem = 'cursor';
      await w.resumeSession();
      expect(w.view?.chat.id, first);
      expect(w.canSubmit, isTrue);
      expect(io.resumes, 1);
      expect(io.requests.where((p) => p == '/api/sessions'), hasLength(1));
      expect(io.requests.where((p) => p.endsWith('/sync')), hasLength(1));
      expect(io.writes, isEmpty);
    },
  );

  testWidgets(
    'desktop preflight outage waits on this gateway and keeps editor',
    (t) async {
      await w.disconnect(pause: true);
      final local = w.displayReading!;
      io.problem = 'desktop';
      final resume = w.resumeSession();
      await t.pump();
      final connection = w.connection;
      expect(w.displayReading, same(local));
      expect(w.canSubmit, isFalse);
      io.problem = null;
      await t.pump(const Duration(milliseconds: 150));
      await resume;
      expect(w.view?.chat.id, first);
      expect(io.resumes, 2);
      expect(w.connection, connection);
      expect(w.cursor!.extentOffset, 1);
      expect(io.writes, isEmpty);
      await w.disconnect();
    },
  );

  testWidgets(
    'warm restore retries a temporary read on its own and keeps local edits',
    (t) async {
      await w.disconnect(pause: true);
      io.problem = 'unavailable';
      await w.resumeSession();
      final local = w.displayReading!;
      const selection = TextSelection(baseOffset: 3, extentOffset: 0);
      w.typeLocally(local, '离线继续', selection);
      expect(w.canSubmit, isFalse);
      io.problem = null;
      await t.pump(const Duration(milliseconds: 1500));
      expect(io.resumes, 2);
      expect(w.draft, '离线继续');
      expect(w.cursor, selection);
      expect(w.canSubmit, isTrue);
      expect(io.writes, isEmpty);
      await w.disconnect();
    },
  );

  testWidgets('warm retry is bounded and cannot cross a manual disconnect', (
    t,
  ) async {
    await w.disconnect(pause: true);
    io.problem = 'unavailable';
    await w.resumeSession();
    await t.pump(const Duration(minutes: 5));
    expect(io.resumes, 11);
    expect(w.displayReading, isNotNull);
    expect(w.canSubmit, isFalse);
    io.problem = null;
    await w.retryReading();
    expect(w.connected, isTrue);
    await w.disconnect(pause: true);
    io.problem = 'unavailable';
    await w.resumeSession();
    final attempts = io.resumes;
    await w.disconnect();
    await t.pump(const Duration(seconds: 45));
    expect(io.resumes, attempts);
    expect(io.writes, isEmpty);
  });

  testWidgets('a session event wakes preparation before the retry timer', (
    t,
  ) async {
    await w.disconnect(pause: true);
    io.problem = 'preparing';
    final running = w.resumeSession();
    await t.pump();
    expect(io.resumes, 1);
    expect(w.view, isNull);
    io.problem = null;
    io.events.add(null);
    await t.pump();
    await running;
    expect(io.resumes, 2);
    expect(w.view?.chat.id, first);
    await w.disconnect();
  });
  testWidgets('changes during a pending resume wake one trailing read', (
    t,
  ) async {
    await w.disconnect(pause: true);
    io.problem = 'preparing';
    final running = w.resumeSession();
    await t.pump();
    final local = w.displayReading!;
    final gate = io.resumeGate = Completer();
    io.events.add(null);
    await t.pump();
    expect(io.resumes, 2);
    for (var i = 0; i < 50; i++) {
      io.events.add(null);
    }
    await t.pump();
    expect(io.resumes, 2);
    gate.complete();
    await t.pump();
    expect(io.resumes, 3);
    expect(w.displayReading, same(local));
    io.problem = null;
    io.events.add(null);
    await t.pump();
    await running;
    expect(w.view?.chat.id, first);
    expect(w.draft, '保留文字');
    expect(io.writes, isEmpty);
    await w.disconnect();
  });
  test('a pending send stays locked until explicitly reconciled', () async {
    final key = w.draftKey;
    io.vault['pending:$key'] = 'unconfirmed';
    await w.disconnect(pause: true);
    await w.resumeSession();
    expect(w.pending, 'unconfirmed');
    expect(w.canSubmit, isFalse);
    expect(io.writes, isEmpty);
  });
  test('a delayed owner check cannot unlock or accept edits early', () async {
    await w.disconnect(pause: true);
    final gate = io.ownerGate = Completer();
    final local = w.launchReading!;
    final running = w.resumeSession();
    await Future<void>.delayed(Duration.zero);
    expect(local.editable, isFalse);
    w.typeLocally(local, '不能保存', const TextSelection.collapsed(offset: 1));
    expect(local.input, '保留文字');
    gate.complete();
    await running;
    expect(w.draft, '保留文字');
    expect(w.cursor!.baseOffset, 3);
    expect(w.cursor!.extentOffset, 1);
  });
  for (final negotiated in [true, false]) {
    testWidgets(
      'failed bookmark page retains verified reader, input and selection, resume=$negotiated',
      (t) async {
        io.fast = negotiated;
        io.older = {
          'before': '',
          'rows': [
            {'key': 'old', 'role': 'user', 'version': '1', 'text': '回看'},
          ],
        };
        await w.older();
        await w.remember(ReadingPosition.at(w.messages.first, 9));
        await w.disconnect(pause: true);
        final local = w.displayReading!;
        io.historyFailure = GatewayHttpFailure(
          409,
          code: 'desktop_unavailable',
        );
        await w.resumeSession();
        expect(w.connected, isTrue);
        expect(w.displayReading, same(local));
        expect(w.joiningWindow, isTrue);
        expect(w.historyPaused, isTrue);
        expect(w.canSubmit, isTrue);
        expect(w.location?.key, 'old');
        final connection = w.connection;
        const selection = TextSelection(baseOffset: 4, extentOffset: 1);
        await w.edit('补读期间编辑', selection: selection);
        io.historyFailure = null;
        await t.pump(const Duration(milliseconds: 550));
        expect(w.historyPaused, isFalse);
        expect(w.displayReading, isNull);
        expect(w.messages.first['key'], 'old');
        expect(w.location?.offset, 9);
        expect(w.connection, connection);
        expect(w.draft, '补读期间编辑');
        expect(w.cursor, selection);
        expect(io.olderAttempts, 3);
        expect(io.writes, isEmpty);
        await w.disconnect();
      },
    );
  }

  test('hitting the three-page budget never jumps to the live tail', () async {
    io.older = {
      'before': '',
      'rows': [
        {'key': 'old', 'version': '1', 'role': 'user', 'text': '历史'},
      ],
    };
    await w.older();
    await w.remember(ReadingPosition.at(w.messages.first, 9));
    await w.disconnect(pause: true);
    final local = w.displayReading!;
    io.longHistory = true;
    await w.resumeSession();
    expect(w.displayReading, same(local));
    expect(w.historyPrompt, contains('继续'));
    expect(io.olderAttempts, 4);
    expect(w.canSubmit, isTrue);
    await w.retryHistory();
    expect(io.olderAttempts, 5);
    expect(w.displayReading, isNull);
    expect(w.messages.first['key'], 'old');
    expect(w.location?.offset, 9);
    expect(w.draft, '保留文字');
    expect(io.writes, isEmpty);
  });

  testWidgets(
    'manual history errors have one retry and cannot trigger reconnect',
    (t) async {
      final connection = w.connection;
      io.historyFailure = GatewayHttpFailure(503);
      await w.older();
      await t.pump(const Duration(seconds: 3));
      expect(io.olderAttempts, 2);
      expect(w.inlineHistoryError, isTrue);
      expect(w.canSubmit, isTrue);
      expect(w.connection, connection);
      io.historyFailure = null;
      await w.retryHistory();
      expect(w.error, isEmpty);
      expect(io.olderAttempts, 3);
      expect(w.draft, '保留文字');
      await w.disconnect();
    },
  );

  test('explicit session denial withdraws only this reader', () async {
    final connection = w.connection;
    io.historyFailure = GatewayHttpFailure(403, code: 'session_denied');
    await w.older();
    expect(w.connected, isTrue);
    expect(w.connection, connection);
    expect(w.view, isNull);
    expect(w.displayReading, isNull);
    expect(w.canSubmit, isFalse);
    expect(io.writes, isEmpty);
  });

  test(
    'scoped resume denial keeps directory without opening another chat',
    () async {
      await w.disconnect(pause: true);
      io.problem = 'session_denied';
      await w.resumeSession();
      expect(w.connected, isTrue);
      expect(w.view, isNull);
      expect(w.displayReading, isNull);
      expect(w.chats, isNotEmpty);
      expect(io.writes, isEmpty);
    },
  );

  test(
    'a second pause during older history keeps the original window',
    () async {
      io.older = {
        'before': '',
        'rows': [
          {'key': 'old', 'role': 'user', 'version': '1', 'text': '回看'},
        ],
      };
      await w.older();
      await w.remember(ReadingPosition.at(w.messages.first, 7));
      await w.disconnect(pause: true);
      final oldPage = w.displayReading!;
      final gate = io.olderGate = Completer();
      final running = w.resumeSession();
      await Future<void>.delayed(Duration.zero);
      expect(w.joiningWindow, isTrue);
      await w.edit('最新选区', selection: const TextSelection.collapsed(offset: 3));
      await w.disconnect(pause: true);
      expect(w.displayReading, same(oldPage));
      expect(oldPage.input, '最新选区');
      io.olderGate = null;
      await w.resumeSession();
      final latest = w.view;
      gate.complete();
      await running;
      expect(w.view, same(latest));
      expect(w.messages.first['key'], 'old');
      expect(w.cursor!.extentOffset, 3);
    },
  );
  test(
    'verified editing and send readiness precede the older window',
    () async {
      io.older = {
        'before': '',
        'rows': [
          {'key': 'old', 'role': 'user', 'version': '1', 'text': '回看'},
        ],
      };
      await w.older();
      await w.remember(ReadingPosition.at(w.messages.first, 7));
      await w.disconnect(pause: true);
      final local = w.displayReading!;
      final gate = io.olderGate = Completer();
      final running = w.resumeSession();
      await Future<void>.delayed(Duration.zero);
      expect(w.displayReading, same(local));
      expect(w.joiningWindow, isTrue);
      expect(w.canSubmit, isTrue);
      expect(io.resumeBody!['anchor'], 'old');
      await w.edit('补读期间编辑');
      gate.complete();
      await running;
      expect(w.location?.offset, 7);
      expect(w.messages.first['key'], 'old');
      expect(w.draft, '补读期间编辑');
      expect(w.joiningWindow, isFalse);
      expect(io.writes, isEmpty);
    },
  );
}
