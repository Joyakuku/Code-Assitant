import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'startup_fixture.dart';

class _Handoff extends StartupFixture {
  Completer<void>? directory, recent, olderGate;
  bool paged = false, revokeOlder = false;
  bool pendingHistory = false, rejectMember = false;
  final reads = <String>[];
  @override
  Future<Json> request(String path, [Json? body]) async {
    final url = Uri.parse(path), q = url.queryParameters;
    if (url.path == '/api/sessions' && body == null) {
      final member = q.containsKey('member');
      reads.add(member ? 'member' : 'list');
      if (member && rejectMember) throw TimeoutException('member');
      if (!member) await directory?.future;
    }
    if (q['mode'] == 'recent') {
      reads.add('recent');
      await recent?.future;
    }
    if (q['mode'] == 'older' && paged) {
      reads.add('older');
      await olderGate?.future;
      if (revokeOlder) {
        return {
          'meta': {'readable': false},
        };
      }
      return {
        'before': '',
        'rows': [
          {'key': 'old', 'role': 'user', 'version': '1', 'text': '原先回看的消息'},
        ],
      };
    }
    final result = await super.request(path, body);
    if (q['mode'] == 'recent' && pendingHistory) {
      result['meta']['loadingHistory'] = true;
      result['rows'] = <Json>[];
    }
    return result;
  }
}

void main() {
  late _Handoff io;
  late Workbench w;
  ProviderContainer? active;
  setUp(() async {
    io = _Handoff();
    io.messages
      ..clear()
      ..add({'key': 'anchor', 'version': '1', 'role': 'user', 'text': '留在原位置'});
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('尚未发送');
    io.reads.clear();
  });
  tearDown(() async {
    if (active == null) {
      w.dispose();
    } else {
      active!.dispose();
      active = null;
    }
    await io.events.close();
    WidgetsBindingState.foreground = true;
  });

  void timeline({required bool done}) {
    io.active = !done;
    final turn = <String, dynamic>{
      'turnId': 't',
      'version': '2' * 24,
      'turnStatus': done ? 'completed' : 'inProgress',
    };
    io.messages
      ..clear()
      ..addAll([
        for (int i = 0; i < 32; i++)
          {'key': 'm$i', 'version': '1', 'role': 'user', 'text': '回看第$i条记录'},
        {
          ...turn,
          'key': 'question',
          'role': 'user',
          'kind': 'userMessage',
          'originalQuestion': true,
          'text': '原始问题',
        },
        {
          ...turn,
          'key': 'progress',
          'role': 'assistant',
          'phase': 'commentary',
          'text': '补充前的进度',
        },
        {
          ...turn,
          'key': 'choice',
          'role': 'user',
          'kind': 'userMessage',
          'interaction': 'response',
          'originalQuestion': false,
          'requestId': 'reply',
          'text': '已选答案',
        },
        {
          ...turn,
          'key': 'extra',
          'role': 'user',
          'kind': 'steeringUserMessage',
          'originalQuestion': false,
          'status': 'accepted',
          'text': '我的补充',
        },
        {
          ...turn,
          'key': 'tail',
          'role': 'assistant',
          'phase': 'commentary',
          'text': '补充后的进度',
        },
        if (done)
          {
            ...turn,
            'key': 'answer',
            'role': 'assistant',
            'phase': 'final_answer',
            'text': '最终答复',
          },
      ]);
  }

  test(
    'pause before the next build uses the finished turn projection',
    () async {
      timeline(done: false);
      await w.refresh();
      await w.remember(ReadingPosition.at(w.messages.last, 637));
      timeline(done: true);
      await w.refresh();
      await w.disconnect(pause: true);
      final local = w.launchReading!;
      expect(local.mark?.key, 'tail');
      expect(local.mark?.offset, 637);
      expect(local.rows.map((r) => r['text']), ['补充后的进度', '最终答复']);
      expect(local.mountedRows!.skip(32).map((r) => r['text']), [
        '原始问题',
        '补充前的进度',
        '我的补充',
        '补充后的进度',
        '最终答复',
      ]);
      expect(local.encoded, contains('补充后的进度'));
      expect(local.encoded, isNot(contains('已选答案')));
    },
  );

  test(
    'a partial turn folds only after loading the original question',
    () async {
      timeline(done: true);
      final earlier = io.messages.take(35).toList();
      io.messages.removeRange(0, earlier.length);
      io.older = {'before': '', 'rows': earlier};
      await w.refresh();
      expect(w.answers, isEmpty);
      expect(w.saveScreen()!.rows.map((r) => r['text']), contains('补充后的进度'));
      await w.older();
      expect(w.messages.where((r) => r['key'] == 'question'), hasLength(1));
      final page = w.saveScreen()!;
      expect(page.rows.map((r) => r['text']).toList().reversed.take(5), [
        '最终答复',
        '补充后的进度',
        '我的补充',
        '补充前的进度',
        '原始问题',
      ]);
      expect(page.encoded, contains('进度'));
      expect(page.encoded, isNot(contains('已选答案')));
    },
  );

  for (final mode in ['online', 'reconnect', 'pauseBeforePaint', 'touch']) {
    testWidgets(
      'a completed turn leaves the current history row in place, $mode',
      (t) async {
        t.view.physicalSize = const Size(412, 792);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        timeline(done: false);
        await w.refresh();
        active = ProviderContainer(
          overrides: [workbenchProvider.overrideWith((_) => w)],
        );
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: active!,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        final list = find.byType(CustomScrollView).first;
        await t.drag(list, const Offset(0, 830));
        await t.pumpAndSettle();
        final previous = w.location!;
        expect(previous.key, startsWith('m'));
        timeline(done: true);
        Future<void>? resume;
        if (mode == 'reconnect') {
          await w.disconnect(pause: true);
          await t.pump();
          io.recent = Completer();
          w.suspended = false;
          resume = w.connect(machine, resuming: true);
          await t.pump();
          await t.drag(list, const Offset(0, 370));
          await t.pumpAndSettle();
        }
        final visible = find.textContaining('回看第').hitTestable().first;
        final text = t.widget<EditableText>(visible).controller.text;
        final y = t.getTopLeft(visible).dy;
        final finger = mode == 'touch'
            ? await t.startGesture(t.getCenter(list))
            : null;
        if (mode == 'reconnect') {
          io.recent!.complete();
          await resume;
        } else {
          await w.refresh();
          if (mode == 'pauseBeforePaint') {
            await w.disconnect(pause: true);
          }
        }
        for (int i = 0; i < 4; i++) {
          await t.pump(const Duration(milliseconds: 16));
          // A held pointer can suppress hit testing while the scrollable
          // settles. Compare actual painted coordinates throughout the hold.
          expect(find.text(text), findsOneWidget, reason: 'frame $i');
          expect(
            t.getTopLeft(find.text(text)).dy,
            closeTo(y, 0.5),
            reason: 'frame $i',
          );
        }
        await finger?.up();
        await t.pumpAndSettle();
        expect(find.text(text).hitTestable(), findsOneWidget);
        expect(t.getTopLeft(find.text(text)).dy, closeTo(y, 0.5));
        expect(w.launchReading?.input ?? w.draft, '尚未发送');
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox.shrink());
        await w.disconnect();
      },
    );
  }

  for (final cold in [false, true]) {
    test(
      'recent target uses one directory read, even without member support, cold=$cold',
      () async {
        await w.disconnect(pause: true);
        await w.screenSaved;
        io.rejectMember = true;
        if (cold) {
          w.dispose();
          w = Workbench(io);
          await w.startSavedComputer(() => true);
        } else {
          w.suspended = false;
          await w.connect(machine, resuming: true);
        }
        expect(io.reads, ['list', 'recent']);
        expect(w.view?.chat.id, first);
        expect(w.draft, '尚未发送');
        expect(io.writes, isEmpty);
      },
    );
  }

  testWidgets(
    'a loading snapshot never replaces the warm reader with empty history',
    (t) async {
      await w.disconnect(pause: true);
      final local = w.launchReading!;
      io.pendingHistory = true;
      w.suspended = false;
      final connected = w.connect(machine, resuming: true);
      await t.pump();
      expect(w.launchReading, same(local));
      expect(w.view, isNull);
      expect(w.messages, isEmpty);
      io.pendingHistory = false;
      await t.pump(const Duration(seconds: 1));
      await connected;
      expect(w.view?.chat.id, first);
      expect(w.messages.single['text'], '留在原位置');
      expect(w.draft, '尚未发送');
      expect(io.writes, isEmpty);
      await w.disconnect();
    },
  );

  testWidgets('a stalled history keeps the original text until retry', (
    t,
  ) async {
    await w.disconnect(pause: true);
    final local = w.launchReading!;
    w.suspended = false;
    io.pendingHistory = true;
    final resume = w.connect(machine, resuming: true);
    await t.pump();
    for (final delay in [160, 360, 800, 1600]) {
      expect(w.launchReading, same(local));
      expect(w.view, isNull);
      await t.pump(Duration(milliseconds: delay));
    }
    await resume;
    expect(w.connected, isFalse);
    expect(w.error, '暂时离线');
    expect(w.launchReading, same(local));
    expect(local.input, '尚未发送');
    expect(io.reads, ['list', ...List.filled(5, 'recent')]);
    io.pendingHistory = false;
    await w.retryReading();
    expect(w.view?.chat.id, first);
    expect(w.draft, '尚未发送');
    expect(io.writes, isEmpty);
    await w.disconnect();
  });

  testWidgets('an account change during recheck revokes the old reader', (
    t,
  ) async {
    await w.disconnect(pause: true);
    w.suspended = false;
    io.pendingHistory = true;
    final resume = w.connect(machine, resuming: true);
    await t.pump();
    expect(w.launchReading, isNotNull);
    io.account = 'b' * 64;
    await t.pump(const Duration(milliseconds: 160));
    await resume;
    expect(w.launchReading, isNull);
    expect(w.view, isNull);
    expect(w.draft, isEmpty);
    expect(io.reads, ['list', 'recent', 'recent']);
    expect(io.writes, isEmpty);
    await w.disconnect();
  });

  testWidgets('a second pause cancels a delayed history recheck', (t) async {
    await w.disconnect(pause: true);
    final local = w.launchReading!;
    io.pendingHistory = true;
    w.suspended = false;
    final resume = w.connect(machine, resuming: true);
    await t.pump();
    expect(w.launchReading, same(local));
    await w.disconnect(pause: true);
    io.pendingHistory = false;
    w.suspended = false;
    await w.connect(machine, resuming: true);
    final verified = w.view!;
    await t.pump(const Duration(seconds: 4));
    await resume;
    expect(w.view, same(verified));
    expect(io.reads, ['list', 'recent', 'list', 'recent']);
    expect(io.writes, isEmpty);
    await w.disconnect();
  });

  testWidgets(
    'a delayed older page does not expose a different reading window',
    (t) async {
      io.paged = true;
      await w.older();
      await w.remember(ReadingPosition.at(w.messages.first, 7));
      await w.disconnect(pause: true);
      final local = w.launchReading!;
      expect(local.mark?.key, 'old');
      io.reads.clear();
      io.olderGate = Completer();
      w.suspended = false;
      final resume = w.connect(machine, resuming: true);
      await t.pump();
      expect(io.reads, ['list', 'recent', 'older']);
      expect(w.launchReading, same(local));
      expect(w.view, isNull);
      io.olderGate!.complete();
      await t.pump();
      await resume;
      expect(w.navigation, 0);
      expect(w.location?.offset, 7);
      expect(w.messages.first['key'], 'old');
      expect(w.view?.chat.id, first);
      expect(io.writes, isEmpty);
      await w.disconnect();
    },
  );

  testWidgets('a revoked older page cannot keep a local preview alive', (
    t,
  ) async {
    io.paged = true;
    await w.older();
    await w.remember(ReadingPosition.at(w.messages.first, 7));
    await w.disconnect(pause: true);
    expect(w.launchReading, isNotNull);
    io.revokeOlder = true;
    w.suspended = false;
    await w.connect(machine, resuming: true);
    expect(io.reads.last, 'older');
    expect(w.launchReading, isNull);
    expect(w.view, isNull);
    expect(w.messages, isEmpty);
    expect(w.draft, isEmpty);
    expect(io.writes, isEmpty);
    await w.disconnect();
  });

  testWidgets(
    'foreground frame retains the same reader through each delayed handoff',
    (t) async {
      final scope = ProviderContainer(
        overrides: [workbenchProvider.overrideWith((_) => w)],
      );
      active = scope;
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(412, 792);
      addTearDown(t.view.reset);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      final list = find.byType(CustomScrollView).first;
      final field = find.byType(TextField).last;
      final row = find.text('留在原位置', findRichText: true);
      final input = t.widget<TextField>(field).controller;
      final scroll = t.widget<CustomScrollView>(list).controller!.position;
      final editor = t.getRect(field), anchor = t.getRect(row);
      final model = find.text('GPT-5 · 高');
      final title = find.text(w.selected!.title);
      final project = find.text('Codex  ·  Atlas');
      final heading = t.getRect(title);
      final subtitle = t.getRect(project);
      final controls = t.getRect(model);
      final search = find.widgetWithIcon(IconButton, Icons.search_rounded);
      final searchRect = t.getRect(search);
      final previousSearch = t.widget<IconButton>(search).onPressed!;

      void stable() {
        expect(find.byType(RecoverySurface), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          t.widget<CustomScrollView>(list).controller!.position,
          same(scroll),
        );
        expect(t.widget<TextField>(field).controller, same(input));
        expect(t.getRect(field), editor);
        expect(t.getRect(row), anchor);
        expect(t.getRect(search), searchRect);
        expect(t.widget<IconButton>(search).onPressed != null, w.view != null);
        expect(io.writes, isEmpty);
      }

      io.directory = Completer();
      io.recent = Completer();
      io.gate = Completer();
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
      }
      await t.pump();
      stable();
      expect(t.getRect(title), heading);
      expect(t.getRect(project), subtitle);
      expect(t.getRect(model), controls);
      expect(find.byTooltip('发送'), findsNothing);
      expect(find.byTooltip('对话工具'), findsNothing);
      expect(find.byKey(const ValueKey('composer-tools')), findsOneWidget);
      expect(w.view, isNull);
      await t.enterText(field, '本机新增输入');
      io.gate!.complete();
      await t.pump(const Duration(milliseconds: 900));
      stable();
      expect(t.getRect(model), controls);
      expect(t.getRect(project), subtitle);
      expect(find.byTooltip('取消连接'), findsNothing);
      expect(find.byKey(const ValueKey('composer-tools')), findsOneWidget);
      expect(find.byTooltip('发送'), findsNothing);
      expect(io.reads, ['list']);
      io.directory!.complete();
      await t.pump();
      stable();
      expect(io.reads, ['list', 'recent']);
      expect(w.view, isNull);
      expect(w.chats, hasLength(3));
      io.recent!.complete();
      await t.pump();
      for (var i = 0; i < 16; i++) {
        await t.pump(const Duration(milliseconds: 16));
        stable();
      }
      expect(w.view?.chat.id, first);
      previousSearch();
      await t.pumpAndSettle();
      stable();
      expect(w.draft, '本机新增输入');
      await t.pumpWidget(const SizedBox.shrink());
      await w.disconnect();
    },
  );
}
