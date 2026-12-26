import 'dart:async';
import 'package:code_assistant/background.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'side_resume_fixture.dart';

class Host implements BackgroundHost {
  void Function(int, String)? stopped;
  int? armed;
  int starts = 0;
  bool grant = true;
  @override
  void listen(void Function(int, String)? listener) => stopped = listener;
  @override
  Future<bool> arm(String host, String mode, int generation) async {
    armed = generation;
    return true;
  }

  @override
  Future<bool> start(String host, String mode, int generation) async {
    starts++;
    return grant && armed == generation;
  }

  @override
  Future<void> stop(int generation) async {
    if (armed == generation) armed = null;
  }
}

class BackgroundFixture extends ArchivedSideResumeFixture {
  int running = 2, waiting = 1, taskRev = 1, checks = 0;
  bool complete = true, supported = true, restart = false, race = false;
  int? status, childStatus;
  String? childCode;
  bool childRevoked = false;
  bool pendingFinal = false, confirmedEmpty = false;
  bool longAnswer = false;
  bool prose = false;
  Completer<void>? delayed;
  final readsInBackground = <String>[];
  final subscriptionsToTasks = <List<Json>>[];
  final signals = StreamController<void>.broadcast();
  @override
  Stream<void> updates(List<Json> topics) {
    if (topics.first['kind'] != 'tasks') return super.updates(topics);
    subscriptionsToTasks.add(topics);
    scheduleMicrotask(() {
      if (!signals.isClosed) signals.add(null);
    });
    return signals.stream;
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    if (path == '/api/mobile/tasks') {
      checks++;
      return {
        'streamId': (restart ? 'b' : 'a') * 32,
        'revision': taskRev,
        'running': running,
        'waiting': waiting,
        'complete': complete,
      };
    }
    final q = Uri.parse(path).queryParameters;
    if (q['background'] == '1') {
      readsInBackground.add(path);
      final fail = q.containsKey('parent') ? childStatus : status;
      if (fail != null) {
        throw GatewayHttpFailure(
          fail,
          code: q.containsKey('parent') ? childCode : null,
          revoked: q.containsKey('parent') && childRevoked,
        );
      }
      await delayed?.future;
      if (q['mode'] == 'body' && longAnswer) {
        final offset = int.parse(q['offset']!);
        return {
          'version': q['version'],
          'key': q['key'],
          'offset': offset,
          'bodyLength': 4,
          'text': offset == 0 ? '第🌙' : '二页',
          if (offset == 0) 'next': 2,
        };
      }
      if (q['mode'] == 'watch') {
        if (pendingFinal) return {'pendingFinal': true};
        if (race) {
          race = false;
          taskRev++;
          running = 1;
        }
        return {'version': 'rev-$taskRev'};
      }
    }
    final data = await super.request(path, body);
    if (path == '/api/auth' && supported) {
      if (prose) data['sessionProse'] = 1;
      data['backgroundTasks'] = 1;
      data['updateTopics'] = [...data['updateTopics'], 'tasks'];
    }
    if (q['prose'] == '1') data['separateProse'] = 1;
    if (q['background'] == '1') {
      if (confirmedEmpty) data['noPendingRequests'] = true;
      data['readOnly'] = true;
      data['meta']
        ..remove('requests')
        ..['status'] = 'idle'
        ..['connected'] = true;
      if (pendingFinal) {
        data['pendingFinal'] = true;
      } else {
        data['sourceVersion'] = 'rev-$taskRev';
      }
    }
    return data;
  }
}

void main() {
  late BackgroundFixture io;
  late Workbench w;
  late Host host;
  Future<void> start(
    WidgetTester t, {
    String mode = 'smart',
    bool supported = true,
  }) async {
    io = BackgroundFixture()..supported = supported;
    host = Host();
    w = Workbench(io, backgroundHost: host);
    await w.connect(machine);
    expect(w.view, isNotNull, reason: w.error);
    if (mode != 'smart') {
      await w.savePreferences(
        w.connection,
        w.preferences,
        w.preferences.change(background: mode),
      );
    }
    await w.edit('保留编辑');
    await t.pump();
  }

  Future<void> finish(WidgetTester t) async {
    w.dispose();
    await t.pump();
    await io.signals.close();
    await io.shutdown();
  }

  Future<void> hide(WidgetTester t) async {
    w.hideWindow();
    await t.pump();
    if (io.status != 403) expect(w.suspended, isTrue);
    expect(w.canSubmit, isFalse);
  }

  testWidgets(
    'passive mixed history preserves mounted public progress between steering messages',
    (t) async {
      await start(t);
      io.prose = true;
      await w.api.authenticate();
      Json row(String key, String role, String kind, {String? phase}) => {
        'turnId': 'same',
        'turnStatus': 'completed',
        'key': key,
        'version': 'a' * 24,
        'text': key,
        'role': role,
        'kind': kind,
        'phase': ?phase,
      };
      io.messages
        ..clear()
        ..addAll([
          row('q', 'user', 'userMessage'),
          row('c1', 'assistant', 'agentMessage', phase: 'commentary'),
          row('s1', 'user', 'steeringUserMessage'),
          row('c2', 'assistant', 'agentMessage', phase: 'commentary'),
          row('s2', 'user', 'steeringUserMessage'),
        ]);
      await w.refresh(directory: false);
      expect(w.view!.separateProse, isTrue);
      io.messages[1] = row('mixed-1', 'activity', 'processPage');
      io.messages[3] = row('mixed-2', 'activity', 'processPage');
      io.messages.add(
        row('answer', 'assistant', 'agentMessage', phase: 'final_answer'),
      );
      await hide(t);
      expect(io.readsInBackground, isNotEmpty);
      expect(io.readsInBackground.any((p) => p.contains('prose=')), isFalse);
      expect(w.launchReading!.mountedRows!.map((item) => item['key']), [
        'q',
        'c1',
        's1',
        'c2',
        's2',
        'answer',
      ]);
      expect(w.draft, '保留编辑');
      expect(io.writes, isEmpty);
      await finish(t);
    },
  );

  for (final temporary in [false, true]) {
    testWidgets(
      'one root and one side, waiting parks and never polls temporary=$temporary',
      (t) async {
        await start(t);
        final space = SideSpace(w);
        final r = SideReader(
          space,
          (await space.directory()).items.singleWhere(
            (e) => e.temporary == temporary,
          ),
        );
        await r.refresh();
        w.openedSide = r;
        await r.edit('侧聊独立输入');
        io.extra = 1;
        await hide(t);
        expect(host.starts, 1);
        expect(io.subscriptionsToTasks.last.map((s) => s['kind']), [
          'tasks',
          'session',
          'session',
        ]);
        expect(io.readsInBackground, hasLength(2), reason: w.backgroundStatus);
        expect(r.messages.last['key'], 'line-140');
        expect(r.draft, '侧聊独立输入');
        expect(w.draft, '保留编辑');
        io.running = 1;
        io.taskRev++;
        io.signals.add(null);
        await t.pump();
        expect(host.armed, isNotNull);
        io.running = 0;
        io.taskRev++;
        io.signals.add(null);
        await t.pump();
        expect(host.armed, isNull);
        final count = io.checks;
        io.running = 2;
        io.signals.add(null);
        await t.pump(const Duration(minutes: 5));
        expect(io.checks, count);
        expect(io.signals.hasListener, isFalse);
        expect(io.writes, isEmpty);
        await finish(t);
      },
    );
  }
  testWidgets(
    'new task during final watch keeps the host, stable finish parks',
    (t) async {
      await start(t);
      await hide(t);
      io.running = io.waiting = 0;
      io.taskRev++;
      io.race = true;
      io.signals.add(null);
      await t.pump();
      expect(host.armed, isNotNull, reason: w.backgroundStatus);
      io.running = 0;
      io.taskRev++;
      io.signals.add(null);
      await t.pump();
      expect(w.backgroundStatus, contains('待机'));
      expect(host.armed, isNull);
      expect(io.writes, isEmpty);
      await finish(t);
    },
  );
  for (final empty in [false, true]) {
    testWidgets(
      'an unverified tail never becomes a final receipt, empty=$empty',
      (t) async {
        await start(t);
        await hide(t);
        final local = w.launchReading!;
        final initial = local.mountedRows!.first;
        io.messages.clear();
        if (!empty) {
          io.messages.add({
            'key': 'distant',
            'version': '9' * 24,
            'role': 'assistant',
            'text': '新的一页',
            'phase': 'final_answer',
            'editMessageId': 'private',
            'attachments': [
              {'grant': 'not-for-display'},
            ],
          });
        }
        io.taskRev++;
        io.signals.add(null);
        await t.pump();
        expect(local.mountedRows!.first, same(initial));
        if (!empty) {
          expect(local.mountedRows!.last['text'], '新的一页');
          expect(local.mountedGaps, {'distant'});
          expect(
            local.mountedRows!.last.keys,
            isNot(contains('editMessageId')),
          );
          expect(local.mountedRows!.last.keys, isNot(contains('attachments')));
        }
        io.running = io.waiting = 0;
        io.signals.add(null);
        await t.pump();
        expect(host.armed, isNull);
        expect(w.backgroundStatus, contains('补齐'));
        final reads = io.readsInBackground.length;
        await t.pump(const Duration(minutes: 2));
        expect(io.readsInBackground, hasLength(reads));
        expect(io.writes, isEmpty);
        await finish(t);
      },
    );
  }

  testWidgets('unavailable projection leaves the task observer active', (
    t,
  ) async {
    await start(t);
    io.status = 409;
    await hide(t);
    expect(io.signals.hasListener, isTrue);
    expect(w.launchReading, isNotNull);
    io.running = io.waiting = 0;
    io.signals.add(null);
    await t.pump();
    expect(w.backgroundStatus, contains('补齐'));
    await finish(t);
  });
  testWidgets('final deadline invalidates late responses', (t) async {
    await start(t);
    await hide(t);
    io.running = io.waiting = 0;
    io.delayed = Completer();
    io.signals.add(null);
    await t.pump();
    await t.pump(const Duration(seconds: 6));
    expect(host.armed, isNull);
    final status = w.backgroundStatus;
    io.delayed!.complete();
    await t.pump();
    expect(status, contains('补齐'));
    expect(w.backgroundStatus, status);
    await finish(t);
  });
  testWidgets('a denial withdraws retained reading and stops the host', (
    t,
  ) async {
    await start(t);
    io.status = 403;
    await hide(t);
    expect(w.launchReading, isNull);
    expect(host.armed, isNull);
    expect(io.writes, isEmpty);
    await finish(t);
  });
  testWidgets(
    'a later confirmed final row arrives before standby, without polling',
    (t) async {
      await start(t);
      await hide(t);
      io.running = io.waiting = 0;
      io.taskRev++;
      io.pendingFinal = true;
      io.signals.add(null);
      await t.pump();
      final reads = io.readsInBackground.length;
      await t.pump(const Duration(seconds: 3));
      expect(io.readsInBackground, hasLength(reads));
      expect(host.armed, isNotNull);
      io.pendingFinal = false;
      io.messages.add({
        'key': 'answer',
        'version': 'a' * 24,
        'role': 'assistant',
        'text': '第',
        'truncated': true,
        'phase': 'final_answer',
      });
      io.longAnswer = true;
      io.signals.add(null);
      await t.pump();
      expect(w.backgroundStatus, contains('待机'));
      expect(w.launchReading!.mountedRows!.last['text'], '第🌙二页');
      expect(
        io.readsInBackground.where((p) => p.contains('mode=body')),
        hasLength(2),
      );
      expect(io.signals.hasListener, isFalse);
      await finish(t);
    },
  );
  for (final (confirmed, expanded) in [
    (true, false),
    (false, false),
    (true, true),
  ]) {
    testWidgets(
      'background completion requires verified idle and respects manual expansion, confirmed=$confirmed expanded=$expanded',
      (t) async {
        await start(t);
        await hide(t);
        io.running = io.waiting = 0;
        io.confirmedEmpty = confirmed;
        if (expanded) w.launchReading!.open.add(('end', 'q'));
        io.taskRev++;
        for (final (key, role, phase) in [
          ('q', 'user', null),
          ('step', 'assistant', 'commentary'),
          ('process', 'activity', null),
          ('final', 'assistant', 'final_answer'),
        ]) {
          io.messages.add({
            'key': key,
            'role': role,
            'version': 'a' * 24,
            'turnId': 'end',
            'turnStatus': 'completed',
            'kind': switch (role) {
              'user' => 'userMessage',
              'activity' => 'processPage',
              _ => 'agentMessage',
            },
            'phase': ?phase,
            if (role == 'user') 'originalQuestion': true,
            'text': key,
          });
        }
        io.signals.add(null);
        await t.pump();
        final display = w.launchReading!.mountedRows!;
        expect(display.last['key'], 'final', reason: w.backgroundStatus);
        final folded = confirmed && !expanded;
        expect(display.any((row) => row['key'] == 'step'), isTrue);
        expect(
          display.singleWhere((row) => row['key'] == 'q')['summary'],
          folded ? '思考与执行' : null,
        );
        expect(io.writes, isEmpty);
        await finish(t);
      },
    );
  }
  testWidgets('gateway restart and unobserved providers cannot certify idle', (
    t,
  ) async {
    for (final restart in [false, true]) {
      await start(t);
      await hide(t);
      io.running = io.waiting = 0;
      io.complete = false;
      io.taskRev++;
      io.restart = restart;
      io.signals.add(null);
      await t.pump();
      expect(w.backgroundStatus, contains(restart ? '来源已变化' : '范围未确认'));
      expect(host.armed, isNull);
      expect(w.launchReading, isNotNull);
      await finish(t);
    }
  });
  for (final code in [null, 'session_denied']) {
    testWidgets(
      'unscoped or revoked side rejection disables all access, code=$code',
      (t) async {
        await start(t);
        final space = SideSpace(w);
        final reader = SideReader(space, (await space.directory()).items.first);
        await reader.refresh();
        w.openedSide = reader;
        io.childStatus = 403;
        io.childCode = code;
        io.childRevoked = code != null;
        w.hideWindow();
        await t.pump();
        expect(reader.invalid, isTrue);
        expect(w.launchReading, isNull);
        expect(host.armed, isNull);
        expect(w.canSubmit, isFalse);
        await finish(t);
      },
    );
  }

  testWidgets('a revoked side disappears without cancelling the root reader', (
    t,
  ) async {
    await start(t);
    final space = SideSpace(w);
    final reader = SideReader(space, (await space.directory()).items.first);
    await reader.refresh();
    w.openedSide = reader;
    io.childStatus = 403;
    io.childCode = 'session_denied';
    await hide(t);
    await t.pump(Duration.zero);
    expect(reader.invalid, isTrue);
    expect(reader.messages, isEmpty);
    expect(io.subscriptionsToTasks.last.map((s) => s['kind']), [
      'tasks',
      'session',
    ]);
    expect(w.launchReading, isNotNull);
    expect(host.armed, isNotNull);
    await finish(t);
  });
  testWidgets(
    'an older generation cannot stop a new run or replace its editor',
    (t) async {
      await start(t);
      final stale = host.armed!;
      final gate = io.delayed = Completer();
      await hide(t);
      w.showWindow();
      await w.resumeSession();
      await t.pump();
      expect(w.connected, isTrue);
      await w.edit('更新后的输入');
      io.delayed = null;
      await hide(t);
      expect(host.armed, isNotNull);
      expect(host.armed, isNot(stale));
      host.stopped!(stale, 'user');
      gate.complete();
      await t.pump();
      expect(host.armed, isNotNull);
      expect(w.draft, '更新后的输入');
      expect(io.writes, isEmpty);
      await finish(t);
    },
  );
  test(
    'passive channel rejects writes, unmarked reads and unrelated observers',
    () {
      const allowed = PrivateTransport.passiveRequest;
      const route = '/api/sessions/$first/sync?host=local';
      for (final mode in ['recent', 'watch', 'body']) {
        expect(allowed('$route&mode=$mode&background=1', null), isTrue);
        expect(allowed('$route&mode=$mode', null), isFalse);
      }
      for (final path in [
        '/api/terminal',
        '/api/sessions/$first/send',
        '/api/files',
        '/api/projects',
        '$route&mode=recent&background=1&background=0',
        '$route&mode=process&background=1',
      ]) {
        expect(allowed(path, null), isFalse);
        expect(allowed(path, {}), isFalse);
      }
      expect(
        allowed('/api/updates', {
          'specs': [
            {'kind': 'tasks'},
            {'kind': 'session'},
          ],
        }),
        isFalse,
      );
      expect(
        allowed('/api/updates', {
          'specs': [
            {'kind': 'tasks'},
            {'kind': 'queue'},
          ],
        }),
        isFalse,
      );
      expect(
        allowed('/api/updates', {
          'specs': [
            {'kind': 'tasks'},
            for (var i = 0; i < 3; i++) {'kind': 'session', 'background': true},
          ],
        }),
        isFalse,
      );
      expect(
        allowed('/api/updates', {
          'specs': [
            {'kind': 'tasks'},
            {'kind': 'notifications'},
          ],
        }),
        isTrue,
      );
    },
  );
  for (final mode in ['smart', 'always']) {
    testWidgets('focus return rearms $mode after an unclaimed grant', (
      t,
    ) async {
      await start(t, mode: mode);
      final first = host.armed!;
      host.stopped!(first, 'limited');
      expect(host.armed, isNull);
      expect(w.connected, isTrue);
      expect(w.runtime.hidden, isFalse);
      w.showWindow();
      await t.pump();
      expect(host.armed, isNotNull);
      expect(host.armed, isNot(first));
      expect(host.starts, 0);
      await hide(t);
      expect(host.starts, 1);
      expect(io.readsInBackground, isNotEmpty);
      expect(io.writes, isEmpty);
      await finish(t);
    });
  }
  testWidgets('focus return respects a user stop before handoff', (t) async {
    await start(t, mode: 'always');
    host.stopped!(host.armed!, 'user');
    w.showWindow();
    await t.pump();
    expect(host.armed, isNull);
    await hide(t);
    expect(host.starts, 0);
    expect(io.readsInBackground, isEmpty);
    await finish(t);
  });
  for (final mode in ['off', 'legacy', 'always', 'denied']) {
    testWidgets('background gate $mode', (t) async {
      await start(
        t,
        mode: mode == 'legacy'
            ? 'smart'
            : mode == 'denied'
            ? 'always'
            : mode,
        supported: mode != 'legacy',
      );
      host.grant = mode != 'denied';
      io.running = io.waiting = 0;
      await hide(t);
      if (mode == 'always') {
        expect(io.signals.hasListener, isTrue);
        host.stopped!(host.armed!, 'user');
        await t.pump();
        expect(w.backgroundStatus, contains('手动'));
      } else {
        expect(io.readsInBackground, isEmpty);
      }
      expect(host.armed, isNull);
      expect(io.signals.hasListener, isFalse);
      await finish(t);
    });
  }
}
