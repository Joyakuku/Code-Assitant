import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/session_action.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

void main() {
  late Fixture io;
  late Workbench w;
  setUp(() async {
    io = Fixture();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('原对话的草稿');
    io.messages.add({
      'role': 'assistant',
      'forkable': true,
      'key': '${'c' * 24}-0',
      'version': io.version,
      'turnId': 'turn',
      'text': '答复',
    });
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  Future<SessionIntent> prepare(SessionAction a) async {
    final intent = SessionIntent(w, w.chats[1], a);
    await intent.prepare();
    return intent;
  }

  for (final action in SessionAction.values.where(
    (a) => a != SessionAction.resume,
  )) {
    test(
      'sidebar ${action.name} targets the other session and consumes one intent',
      () async {
        final intent = await prepare(action);
        expect(io.writes, isEmpty);
        await intent.execute(
          input: action == SessionAction.project
              ? 'p'
              : action == SessionAction.rename
              ? '新名字'
              : '',
          point: intent.points.firstOrNull,
        );
        expect(
          io.writes.single,
          '/api/sessions/$second/${action.route}?host=local',
        );
        await expectLater(intent.execute(), throwsStateError);
        expect(await intent.pending(), isNull);
        expect(w.draft, '原对话的草稿');
        expect(w.selected?.id, first);
        if (action != SessionAction.fork) {
          expect(io.calls.where((p) => p.contains('/$second/sync')), isEmpty);
        }
        final body = io.bodies.single;
        switch (action) {
          case SessionAction.resume:
            fail('DeepSeek only');
          case SessionAction.rename:
            expect(body, {'title': '新名字'});
          case SessionAction.pin:
            expect(body, {'pinned': true});
          case SessionAction.fork:
            expect(body['key'], 'sync.${'c' * 24}-0');
            expect(body['version'], io.version);
          case SessionAction.project:
            expect(body['targetId'], 'p');
            expect(body['kind'], 'project');
            expect(body.containsKey('expectedId'), isTrue);
          case SessionAction.archive:
            expect(body['archived'], true);
          case SessionAction.delete:
            expect(body['scope'], [second]);
            expect(body['confirmed'], isTrue);
        }
      },
    );
  }
  test(
    'changed delete subtree, previous unknown result and running state block deletion',
    () async {
      final intent = await prepare(SessionAction.delete);
      io.scopeChanged = true;
      await expectLater(intent.execute(), throwsStateError);
      io.retryDelete = true;
      await expectLater(prepare(SessionAction.delete), throwsStateError);
      io.retryDelete = false;
      final running = await prepare(SessionAction.delete);
      io.sessionRunning = true;
      await expectLater(running.execute(), throwsStateError);
      await expectLater(prepare(SessionAction.archive), throwsStateError);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'stale metadata, project identity, changed turn and permission revocation',
    () async {
      final rename = await prepare(SessionAction.rename);
      io.customTitle = '电脑端更新';
      await expectLater(rename.execute(input: '改名'), throwsStateError);
      io.customTitle = null;
      final pin = await prepare(SessionAction.pin);
      io.sessionPinned = true;
      await expectLater(pin.execute(), throwsStateError);
      final project = await prepare(SessionAction.project);
      io.projectProvider = 'changed';
      await expectLater(project.execute(input: 'p'), throwsStateError);
      final fork = await prepare(SessionAction.fork);
      io.messages.last = {...io.messages.last, 'version': '9' * 24};
      await expectLater(
        fork.execute(point: fork.points.single),
        throwsStateError,
      );
      io.readOnly = true;
      await expectLater(prepare(SessionAction.rename), throwsStateError);
      expect(io.writes, isEmpty);
    },
  );
  test('lost rename receipt cannot be replayed on reconnect', () async {
    final action = await prepare(SessionAction.rename);
    io.lose = true;
    await expectLater(
      action.execute(input: '重命名'),
      throwsA(isA<TimeoutException>()),
    );
    await w.reconnect();
    await expectLater(prepare(SessionAction.rename), throwsStateError);
    expect(io.writes, hasLength(1));
  });
  test(
    'invalid title and unsupported entry cannot dispatch any command',
    () async {
      expect(validTitle('很长' * 61), isFalse);
      expect(validTitle('🙂' * 120), isTrue);
      expect(validTitle('换\n行'), isFalse);
      await w.choose(w.api.entries.last);
      for (final action in SessionAction.values) {
        expect(action.allowed(w.chats.first), isFalse);
      }
      expect(io.writes, isEmpty);
    },
  );
  testWidgets(
    'long press other session, cancel permanent deletion, then rename without opening',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final app = store.read(workbenchProvider);
      await app.connect(machine);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('对话列表'));
      for (final cancel in [true, false]) {
        await tester.longPress(find.text('检查离线草稿的保存时机'));
        await tester.pumpAndSettle();
        if (cancel) {
          await tap(find.text('永久删除'));
          expect(find.textContaining('此操作无法撤销'), findsOneWidget);
          await tap(find.text('取消'));
          expect(io.writes, isEmpty);
        } else {
          await tap(find.text('重命名'));
          await tester.enterText(find.byType(TextFormField), '新的标题');
          await tester.pumpAndSettle();
          await tap(find.text('保存'));
        }
      }
      expect(find.text('新的标题'), findsOneWidget);
      expect(io.writes.single, contains('/$second/rename'));
      expect(app.selected?.id, first);
      expect(app.draft, '原对话的草稿');
      expect(tester.takeException(), isNull);
      await app.disconnect();
    },
  );
}
