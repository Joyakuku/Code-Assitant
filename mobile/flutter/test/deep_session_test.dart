import 'dart:async';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/session_action.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'deep_session_fixture.dart';
import 'fixture.dart';

void main() {
  late DeepSessionFixture io;
  late Workbench w;
  const sid = DeepSessionFixture.other;
  setUp(() async {
    io = DeepSessionFixture()..deepSample();
    w = Workbench(io);
    await w.connect(machine);
    await w.choose(w.api.entries.last);
    await w.edit('保留当前输入');
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  Future<SessionIntent> prepare(SessionAction action, {Chat? target}) async {
    final intent = SessionIntent(w, target ?? w.chats[1], action);
    await intent.prepare();
    return intent;
  }

  test(
    'pin on a named entry sends only the original session id and boolean',
    () async {
      io.entry = 'deepseek:${'b' * 32}';
      await w.api.discover();
      await w.choose(w.api.entries.single);
      final intent = await prepare(SessionAction.pin);
      await intent.execute();
      expect(io.bodies.single, {'sessionId': sid, 'pinned': true});
      expect(io.writes.single, endsWith('/pin?entry=deepseek%3A${'b' * 32}'));
      await expectLater(intent.execute(), throwsStateError);
    },
  );
  test(
    'native rename preserves editor and never activates the other chat',
    () async {
      await (await prepare(SessionAction.rename)).execute(input: '整理草稿');
      expect(
        io.bodies.single.keys,
        unorderedEquals(['id', 'title', 'sessionId']),
      );
      expect(io.customTitle, '整理草稿');
      expect(w.selected!.id, first);
      expect(w.draft, '保留当前输入');
      expect(
        io.reads.where((p) => Uri.parse(p).queryParameters['sessionId'] == sid),
        isEmpty,
      );
    },
  );
  test(
    'native title refuses ambiguous spaces, format controls and long input',
    () async {
      for (final value in ['一  二', '名字\u200b', '名字\u202e', '🙂' * 121]) {
        await expectLater(
          (await prepare(SessionAction.rename)).execute(input: value),
          throwsStateError,
        );
      }
      expect(io.writes, isEmpty);
    },
  );
  test(
    'organization rechecks native target and encodes the session in reads only',
    () async {
      final move = await prepare(SessionAction.project);
      expect(move.preview['projects'].single['name'], '安卓开发');
      await move.execute(input: 'p');
      expect(
        io.reads
            .where((p) => p.contains('organization'))
            .every((p) => Uri.parse(p).queryParameters['sessionId'] == sid),
        isTrue,
      );
      expect(io.bodies.single['expectedId'], isNull);
      expect(io.bodies.single['targetId'], 'p');
      final remove = await prepare(SessionAction.project);
      await remove.execute();
      expect(io.bodies.last['expectedId'], 'p');
      expect(io.bodies.last['targetId'], isNull);
      expect(w.draft, '保留当前输入');
    },
  );
  test(
    'bridge scope, changed destination or project and no-op moves are rejected',
    () async {
      io.native = false;
      await expectLater(prepare(SessionAction.project), throwsStateError);
      io.native = true;
      final move = await prepare(SessionAction.project);
      io.destination = '不同的项目';
      await expectLater(move.execute(input: 'p'), throwsStateError);
      final next = await prepare(SessionAction.project);
      io.projectId = 'another';
      await expectLater(next.execute(input: 'p'), throwsStateError);
      io.projectId = 'p';
      await expectLater(
        (await prepare(SessionAction.project)).execute(input: 'p'),
        throwsStateError,
      );
      expect(io.writes, isEmpty);
    },
  );
  test(
    'archived listing is separate, recovery never reconnects or selects the target',
    () async {
      await (await prepare(SessionAction.archive)).execute();
      expect(io.bodies.single.containsKey('disconnect'), isFalse);
      await w.refresh();
      expect(w.chats, hasLength(1));
      final chat = (await w.api.directory(
        w.entry!,
        archived: true,
      )).chats.single;
      expect(SessionAction.values.where((a) => a.allowed(chat)), [
        SessionAction.archive,
      ]);
      final restore = await prepare(SessionAction.archive, target: chat);
      await restore.execute();
      expect(io.bodies.last['archived'], isFalse);
      expect(io.writes, hasLength(2));
      expect(w.draft, '保留当前输入');
      expect(w.selected!.id, first);
    },
  );
  test(
    'missing runtime, pending approvals, work or lost permissions block archive',
    () async {
      for (final change in [
        {'runtimeKnown': false},
        {'status': 'active'},
        {
          'requests': [{}],
        },
        {
          'queued': [{}],
        },
        {
          'capabilities': {'archive': true},
        },
        {'readOnly': true},
        {'cwd': '/other'},
        {'owner': 'other'},
      ]) {
        io.overrides = {};
        final action = await prepare(SessionAction.archive);
        io.overrides = change;
        await expectLater(action.execute(), throwsStateError);
      }
      expect(io.writes, isEmpty);
      expect(SessionAction.delete.allowed(w.chats.last), isFalse);
    },
  );
  test('resume requires a detached session and an explicit write', () async {
    await expectLater(prepare(SessionAction.resume), throwsStateError);
    io.detached = true;
    await w.refresh();
    await w.api.recent(w.chats.last);
    final intent = await prepare(SessionAction.resume);
    expect(io.writes, isEmpty);
    await intent.execute();
    expect(io.writes.single, endsWith('/resume'));
    expect(io.bodies.single.keys, unorderedEquals(['id', 'sessionId']));
    expect(w.selected!.id, first);
  });
  test(
    'native fork uses completed sequence, not Codex forkable or key',
    () async {
      final intent = await prepare(SessionAction.fork);
      await intent.execute(point: intent.points.single);
      expect(io.writes.single, endsWith('/deepseek/fork'));
      expect(
        io.bodies.single.keys,
        unorderedEquals(['id', 'sessionId', 'messageId']),
      );
      expect(io.bodies.single['messageId'], '42');
      expect(intent.branch?.id, DeepSessionFixture.branch);
    },
  );
  test(
    'changed sequence, account and unsafe integers cannot create a fork',
    () async {
      final intent = await prepare(SessionAction.fork);
      io.anchor = '44';
      await expectLater(
        intent.execute(point: intent.points.single),
        throwsStateError,
      );
      final second = await prepare(SessionAction.fork);
      io.account = 'c' * 64;
      await expectLater(
        second.execute(point: second.points.single),
        throwsStateError,
      );
      for (final seq in ['9007199254740992', '-1', '1e3', '1.0', '']) {
        io.anchor = seq;
        await expectLater(prepare(SessionAction.fork), throwsStateError);
      }
      expect(io.writes, isEmpty);
    },
  );
  test(
    'wrong branch directory never opens a fallback and leaves a pending marker',
    () async {
      io.invalidBranch = true;
      final intent = await prepare(SessionAction.fork);
      await expectLater(
        intent.execute(point: intent.points.single),
        throwsStateError,
      );
      expect(intent.branch, isNull);
      expect(await intent.pending(), isNotNull);
      expect(w.selected!.id, first);
    },
  );
  test(
    'unknown or mismatched writes require acknowledgement and cannot replay',
    () async {
      for (final lose in [true, false]) {
        final intent = await prepare(SessionAction.rename);
        io.lose = lose;
        io.wrong = !lose;
        await expectLater(intent.execute(input: '标题'), throwsA(anything));
        await expectLater(prepare(SessionAction.pin), throwsStateError);
        await intent.acknowledge((await intent.pending())!);
      }
      expect(io.writes, hasLength(2));
    },
  );
  test(
    'switch while awaiting receipt discards result, retains lock and draft',
    () async {
      io.receipt = Completer<void>();
      final intent = await prepare(SessionAction.rename);
      final pending = intent.execute(input: '更新');
      while (io.writes.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      await w.choose(w.api.entries.first);
      io.receipt!.complete();
      await expectLater(pending, throwsStateError);
      expect(io.vault[intent.key], isNotNull);
      expect(w.entry!.deep, isFalse);
    },
  );
}
