import 'package:code_assistant/transport.dart';
import 'package:code_assistant/timing.dart';
import 'dart:async';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_position.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'side_resume_fixture.dart';
import 'side_fixture.dart';

void main() {
  late SideResumeFixture io;
  late Workbench w;
  late SideSpace space;
  Future<void> start({bool advertised = true, bool archive = false}) async {
    io = (archive ? ArchivedSideResumeFixture() : SideResumeFixture())
      ..advertised = advertised;
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('独立主聊输入');
    space = SideSpace(w);
  }

  Future<void> finish() async {
    w.dispose();
    await io.shutdown();
  }

  Future<SideReader> read({bool temporary = false}) async {
    final directory = await space.directory();
    final r = SideReader(
      space,
      directory.items.singleWhere((t) => t.temporary == temporary),
    );
    await r.refresh();
    return r;
  }

  group('side anchor', () {
    setUp(start);
    tearDown(finish);
    for (final temporary in [true, false]) {
      for (final pages in [0, 1, 2, 3, 4]) {
        test('restore $pages pages back, temporary=$temporary', () async {
          final r = await read(temporary: temporary);
          for (int i = 0; i < pages; i++) {
            await r.older();
          }
          final position = SidePosition.at(r, r.messages, 5, 23.5);
          io.extra = 5;
          io.older = 0;
          final next = await read(temporary: temporary);
          final mark = await position.restore(next);
          expect(io.older, pages.clamp(0, 3));
          if (pages == 4) {
            expect(mark, isNull);
          } else {
            expect(mark!.key, 'line-${105 - 25 * pages}');
            expect(mark.offset, 23.5);
          }
          expect(w.draft, '独立主聊输入');
          expect(io.writes, isEmpty);
          expect(io.vault.keys.where((s) => s.startsWith('reading:')), isEmpty);
        });
      }
    }
    for (final temporary in [true, false]) {
      test(
        'a gateway auth rejection revokes the whole session, temporary=$temporary',
        () async {
          final reader = await read(temporary: temporary);
          await reader.edit('独立侧聊输入');
          io.authStatus = 503;
          await expectLater(
            reader.refresh(),
            throwsA(isA<GatewayHttpFailure>()),
          );
          expect(reader.invalid, isFalse);
          expect(reader.draft, '独立侧聊输入');
          expect(w.draft, '独立主聊输入');
          io.authStatus = 403;
          await expectLater(
            reader.refresh(),
            throwsA(isA<GatewayHttpFailure>()),
          );
          expect(reader.invalid, isTrue);
          expect(w.view, isNull);
          expect(w.displayReading, isNull);
          expect(w.temporaryDrafts, isEmpty);
          expect(w.canSubmit, isFalse);
          expect(io.writes, isEmpty);
        },
      );
    }
    test(
      'a malformed identity withdraws the authenticated parent too',
      () async {
        final reader = await read(temporary: true);
        await reader.edit('临时输入');
        io.missingIdentity = true;
        await expectLater(
          reader.refresh(),
          throwsA(isA<GatewayIdentityRejected>()),
        );
        expect(w.connected, isFalse);
        expect(w.view, isNull);
        expect(w.temporaryDrafts, isEmpty);
        expect(io.writes, isEmpty);
      },
    );
    test('a late auth rejection cannot revoke a replacement session', () async {
      final reader = await read();
      final wait = io.authGate = Completer<void>();
      io.authStatus = 403;
      final pending = reader.refresh();
      await Future<void>.delayed(Duration.zero);
      io.authStatus = null;
      await w.disconnect(pause: true);
      await w.resumeSession();
      final current = w.view!;
      wait.complete();
      await expectLater(pending, throwsA(isA<GatewayHttpFailure>()));
      expect(w.view, same(current));
      expect(w.draft, '独立主聊输入');
      expect(io.writes, isEmpty);
    });
    test('changed primary falls back to an unchanged adjacent row', () async {
      final r = await read();
      final mark = SidePosition.at(r, r.messages, 3, 27);
      r.messages[3]['version'] = 'new';
      expect(mark.locate(r)?.key, 'line-104');
      expect(mark.locate(r)?.offset, 0);
      r.messages.removeAt(4);
      expect(mark.locate(r), isNull);
    });
    test('unversioned rows must match their content', () async {
      final r = await read();
      r.messages.last.remove('version');
      final mark = SidePosition.at(r, r.messages, r.messages.length - 1, 11);
      expect(mark.locate(r)?.offset, 11);
      r.messages.last['text'] = 'replaced';
      final previous = r.messages[r.messages.length - 2];
      expect(mark.locate(r)?.key, previous['key']);
      expect(mark.locate(r)?.offset, 0);
      previous['version'] = 'changed';
      expect(mark.locate(r), isNull);
    });
    test('same message IDs cannot cross children or identities', () async {
      final r = await read();
      final mark = SidePosition.at(r, r.messages, 3, 20);
      expect(await mark.restore(await read(temporary: true)), isNull);
      io.childAccount = 'e' * 64;
      expect(await mark.restore(await read()), isNull);
      expect(io.older, 0);
      r.closed = true;
      expect(mark.locate(r), isNull);
    });
  });
  const debounce = Duration(milliseconds: 170);
  Future<void> mount(
    WidgetTester t, {
    bool advertised = true,
    bool archive = false,
  }) async {
    await start(advertised: advertised, archive: archive);
    await t.pumpWidget(MaterialApp(home: SidePage(space)));
    await t.pumpAndSettle();
    expect(find.text(io.title), findsOneWidget);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    expect(io.streams.any((s) => s.hasListener), false);
    await finish();
  }

  Future<void> event(WidgetTester t) async {
    io.streams.last.add(null);
    await t.pump();
    await t.pump(debounce);
    await t.pumpAndSettle();
  }

  testWidgets('stream is opt-in, manual refresh remains available', (t) async {
    await mount(t, advertised: false);
    expect(io.streams, isEmpty);
    io.title = '手动更新';
    await t.tap(find.byTooltip('刷新侧聊'));
    await t.pumpAndSettle();
    expect(find.text(io.title), findsOneWidget);
    await close(t);
  });
  testWidgets('merge burst and retry once after in-flight read', (t) async {
    await mount(t);
    expect(io.specs.single, {
      'kind': 'side-directory',
      'host': 'local',
      'id': first,
      'provider': 'codex',
      'entry': '',
    });
    final wait = io.slow = Completer<void>();
    for (var i = 0; i < 60; i++) {
      io.streams.single.add(null);
    }
    await event(t);
    expect(io.reads, 2);
    io.title = '第二次变更';
    await event(t);
    expect(io.reads, 2);
    wait.complete();
    await t.pump();
    await t.pump(debounce);
    await t.pumpAndSettle();
    expect(io.reads, 3);
    expect(find.text(io.title), findsOneWidget);
    expect(io.writes, isEmpty);
    expect(w.draft, '独立主聊输入');
    await close(t);
  });
  testWidgets('interruption preserves rows, revocation withdraws them', (
    t,
  ) async {
    await mount(t);
    io.interrupted = true;
    await event(t);
    expect(find.text(io.title), findsOneWidget);
    expect(find.textContaining('未更新'), findsOneWidget);
    io.interrupted = false;
    await event(t);
    expect(find.textContaining('未更新'), findsNothing);
    io.permitted = false;
    await event(t);
    expect(find.text(io.title), findsNothing);
    expect(io.streams.single.hasListener, false);
    expect(io.writes, isEmpty);
    await close(t);
  });
  testWidgets('retry limit after immediate stream EOF and manual recovery', (
    t,
  ) async {
    await mount(t);
    for (int i = 0; i < 2; i++) {
      io.streams.last.add(null);
      await io.streams.last.close();
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      await t.pump(debounce);
      await t.pumpAndSettle();
    }
    expect(io.streams, hasLength(2));
    expect(find.textContaining('已中断'), findsOneWidget);
    await t.tap(find.byTooltip('刷新侧聊'));
    await t.pumpAndSettle();
    expect(io.streams, hasLength(3));
    await close(t);
  });
  testWidgets('background and stale completions cannot replace newer data', (
    t,
  ) async {
    await mount(t);
    final wait = io.slow = Completer<void>();
    await event(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(io.streams.first.hasListener, false);
    io.title = '返回后已核对';
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    wait.complete();
    await t.pumpAndSettle();
    expect(find.text(io.title), findsOneWidget);
    expect(io.streams.last.hasListener, true);
    await close(t);
  });
  for (final temporary in [false, true]) {
    testWidgets(
      'side process and paged progress stay put temporary=$temporary',
      (t) async {
        await mount(t, archive: true);
        io
          ..live = true
          ..phase = 'output'
          ..mixed = true;
        if (temporary) {
          await t.tap(find.text('临时侧聊'));
          await t.pumpAndSettle();
        }
        await t.tap(find.text(temporary ? '临时验证方案' : io.title));
        await t.pumpAndSettle();
        final header = find.text('已运行 1 条命令');
        final progress = find.text(
          SideResumeFixture.progress,
          findRichText: true,
        );
        final command = find.text('PRIVATE_COMMAND');
        final editor = find.byType(TextField).last;
        await t.enterText(editor, '侧聊草稿');
        await t.pumpAndSettle();
        await t.tap(header);
        await t.pumpAndSettle();
        await t.drag(find.byType(CustomScrollView), const Offset(0, -160));
        await t.pumpAndSettle();
        expect(command, findsOneWidget);
        expect(find.text('正在输出'), findsOneWidget);
        final top = t.getTopLeft(header).dy;
        final bottom = t.getTopLeft(progress).dy;
        final rect = t.getRect(editor);
        void check(String stage, {bool verified = false}) {
          expect(progress, findsOneWidget, reason: stage);
          expect(t.getTopLeft(header).dy, closeTo(top, .5), reason: stage);
          expect(t.getTopLeft(progress).dy, closeTo(bottom, .5), reason: stage);
          expect(t.getRect(editor), rect, reason: stage);
          expect(t.widget<TextField>(editor).controller!.text, '侧聊草稿');
          expect(
            command,
            verified ? findsOneWidget : findsNothing,
            reason: stage,
          );
          expect(w.launchReading?.input ?? w.draft, '独立主聊输入');
          expect(io.writes, isEmpty);
        }

        await w.disconnect(pause: true);
        await t.pump();
        expect(w.launchReading, isNotNull);
        check('local');
        io.processWait = Completer<void>();
        io.bodyWait = Completer<void>();
        w.suspended = false;
        await w.connect(machine, resuming: true);
        for (final ms in [0, 16, 200, 600]) {
          await t.pump(Duration(milliseconds: ms));
          check('process pending $ms');
        }
        expect(io.processes, 2);
        io.processWait!.complete();
        await t.pumpAndSettle();
        expect(io.bodiesRead, 2);
        check('body pending', verified: true);
        io.bodyWait!.complete();
        await t.pumpAndSettle();
        check('verified', verified: true);
        await close(t);
      },
    );
    for (final scale in [1.0, 2.0]) {
      testWidgets('resume visible child temporary=$temporary text=$scale', (
        t,
      ) async {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await mount(t);
        if (temporary) {
          await t.tap(find.text('临时侧聊'));
          await t.pumpAndSettle();
        }
        final target = find.text(temporary ? '临时验证方案' : io.title);
        await t.ensureVisible(target);
        await t.tap(target);
        await t.pumpAndSettle();
        expect(io.streams.single.hasListener, false);
        final list = find.byType(CustomScrollView);
        await t.drag(list, const Offset(0, 660));
        await t.pumpAndSettle();
        expect(find.byTooltip('回到底部'), findsOneWidget);
        final label = find
            .byWidgetPredicate(
              (v) => v is SelectableText && v.data?.startsWith('第 ') == true,
            )
            .hitTestable()
            .first;
        final value = t.widget<SelectableText>(label).data;
        final before = t.getTopLeft(label).dy;
        io.extra = 4;
        await w.disconnect(pause: true);
        await t.pumpAndSettle();
        w.suspended = false;
        await w.connect(machine, resuming: true);
        await t.pumpAndSettle();
        expect(t.widget<SelectableText>(label).data, value);
        expect(t.getTopLeft(label).dy, closeTo(before, 1));
        expect(io.streams, hasLength(1));
        await t.tap(find.byTooltip('回到底部'));
        await t.pumpAndSettle();
        expect(
          find.textContaining('第 143 条', findRichText: true),
          findsOneWidget,
        );
        await t.pageBack();
        await t.pumpAndSettle();
        expect(io.streams, hasLength(2));
        expect(io.writes, isEmpty);
        expect(w.draft, '独立主聊输入');
        await close(t);
      });
    }
  }

  for (final temporary in [false, true]) {
    testWidgets(
      'side Back keeps the IME dismissed during revalidation temporary=$temporary',
      (t) async {
        t.view.physicalSize = const Size(412, 820);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final state = t.binding.handleAppLifecycleStateChanged;
        state(AppLifecycleState.resumed);
        await mount(t, archive: true);
        if (temporary) {
          await t.tap(find.text('临时侧聊'));
          await t.pumpAndSettle();
        }
        await t.tap(find.text(temporary ? '临时验证方案' : io.title));
        await t.pumpAndSettle();
        final field = find.byType(TextField).last;
        await t.enterText(field, '保持侧聊选区');
        final editor = t.widget<TextField>(field).controller!;
        final node = t.widget<TextField>(field).focusNode!;
        editor.selection = const TextSelection(baseOffset: 4, extentOffset: 1);
        t.view.viewInsets = const FakeViewPadding(bottom: 260);
        await t.pumpAndSettle();
        t.testTextInput.hide();
        t.view.resetViewInsets();
        await t.pumpAndSettle();
        expect(node.hasPrimaryFocus, isTrue);
        t.testTextInput.log.clear();
        state(AppLifecycleState.inactive);
        state(AppLifecycleState.hidden);
        await w.disconnect(pause: true);
        state(AppLifecycleState.paused);
        state(AppLifecycleState.hidden);
        state(AppLifecycleState.inactive);
        state(AppLifecycleState.resumed);
        final gate = (io as ArchivedSideResumeFixture).ownerCheck =
            Completer<void>();
        final running = w.resumeSession();
        await t.pump();
        expect(t.widget<TextField>(field).readOnly, isTrue);
        gate.complete();
        await running;
        await t.pumpAndSettle();
        expect(t.widget<TextField>(field).readOnly, isFalse);
        expect(t.widget<TextField>(field).controller, same(editor));
        expect(t.widget<TextField>(field).focusNode, same(node));
        expect(
          editor.selection,
          const TextSelection(baseOffset: 4, extentOffset: 1),
        );
        expect(
          t.testTextInput.log.map((e) => e.method),
          isNot(contains('TextInput.show')),
        );
        await t.tap(field);
        await t.pump();
        expect(t.testTextInput.isVisible, isTrue);
        expect(io.writes, isEmpty);
        await close(t);
      },
    );
    testWidgets(
      'side editor waits for owner verification temporary=$temporary',
      (t) async {
        await mount(t, archive: true);
        if (temporary) {
          await t.tap(find.text('临时侧聊'));
          await t.pumpAndSettle();
        }
        await t.tap(find.text(temporary ? '临时验证方案' : io.title));
        await t.pumpAndSettle();
        final input = find.byType(TextField).last;
        await t.enterText(input, '保持侧聊选区');
        await t.pumpAndSettle();
        final editor = t.widget<TextField>(input).controller!;
        editor.selection = const TextSelection(baseOffset: 4, extentOffset: 1);
        await w.disconnect(pause: true);
        await t.pump();
        final gate = (io as ArchivedSideResumeFixture).ownerCheck =
            Completer<void>();
        final running = w.resumeSession();
        await t.pump();
        expect(t.widget<TextField>(input).readOnly, isTrue);
        expect(t.widget<TextField>(input).controller, same(editor));
        gate.complete();
        await running;
        await t.pumpAndSettle();
        expect(t.widget<TextField>(input).readOnly, isFalse);
        expect(t.widget<TextField>(input).controller, same(editor));
        expect(
          editor.selection,
          const TextSelection(baseOffset: 4, extentOffset: 1),
        );
        expect(io.writes, isEmpty);
        await close(t);
      },
    );
    testWidgets(
      'side offline keeps reading and edits through retry, temporary=$temporary',
      (t) async {
        await mount(t, archive: true);
        if (temporary) {
          await t.tap(find.text('临时侧聊'));
          await t.pumpAndSettle();
        }
        await t.tap(find.text(temporary ? '临时验证方案' : io.title));
        await t.pumpAndSettle();
        final input = find.byType(TextField).last;
        final editor = t.widget<TextField>(input).controller!;
        await t.enterText(input, '继续撰写');
        await t.pumpAndSettle();
        await w.disconnect(pause: true);
        await t.pump();
        io.interrupted = true;
        await w.resumeSession();
        await t.pumpAndSettle();
        expect(find.text('暂时离线，重试'), findsOneWidget);
        expect(t.widget<TextField>(input).controller, same(editor));
        await t.drag(find.byType(CustomScrollView), const Offset(0, 640));
        await t.pumpAndSettle();
        expect(find.byTooltip('回到底部'), findsOneWidget);
        final line = find.textContaining('检查会话恢复').hitTestable().first;
        final text = t.widget<EditableText>(line).controller.text;
        final y = t.getTopLeft(line).dy;
        await t.enterText(input, '网络中断后的新文字');
        await t.pump();
        expect(io.writes, isEmpty);
        io.interrupted = false;
        await t.tap(find.text('暂时离线，重试'));
        await t.pumpAndSettle();
        expect(find.text('暂时离线，重试'), findsNothing);
        expect(t.widget<TextField>(input).controller, same(editor));
        expect(editor.text, '网络中断后的新文字');
        final sample = w.timing.events.lastWhere(
          (e) => e.stage == Stage.sideResume,
        );
        expect(
          w.timing.events.where((e) => e.id == sample.id).map((e) => e.stage),
          containsAllInOrder([
            Stage.displayed,
            Stage.sessionVerified,
            Stage.sendReady,
            Stage.onlineFrame,
          ]),
        );
        expect(t.getTopLeft(find.text(text)).dy, closeTo(y, .5));
        expect(w.draft, '独立主聊输入');
        expect(io.writes, isEmpty);
        await close(t);
      },
    );
  }

  for (final reason in [
    'removed',
    'account',
    'directory',
    'archive',
    'permission',
  ]) {
    testWidgets('resume rejects changed side $reason', (t) async {
      await mount(t);
      final temp = reason == 'removed';
      if (temp) {
        await t.tap(find.text('临时侧聊'));
        await t.pumpAndSettle();
      }
      await t.tap(find.text(temp ? '临时验证方案' : io.title));
      await t.pumpAndSettle();
      await t.drag(find.byType(CustomScrollView), const Offset(0, 440));
      await t.pumpAndSettle();
      await w.disconnect(pause: true);
      await t.pumpAndSettle();
      switch (reason) {
        case 'removed':
          io.children.remove(SideFixture.temporary);
        case 'account':
          io.childAccount = 'd' * 64;
        case 'directory':
          io.rowChanges = {'cwd': '/new'};
        case 'archive':
          io.rowChanges = {'archived': true};
        case 'permission':
          io.permitted = false;
      }
      w.suspended = false;
      await w.connect(machine, resuming: true);
      await t.pumpAndSettle();
      expect(find.byType(CustomScrollView), findsNothing);
      expect(find.byTooltip('发送到侧聊'), findsNothing);
      expect(io.writes, isEmpty);
      expect(io.older, 0);
      expect(w.draft, '独立主聊输入');
      await close(t);
    });
  }
  testWidgets('manual refresh supersedes slow stream read', (t) async {
    await mount(t);
    io.title = '慢响应';
    final wait = io.slow = Completer<void>();
    await event(t);
    io.title = '新结果';
    await t.tap(find.byTooltip('刷新侧聊'));
    await t.pumpAndSettle();
    expect(find.text(io.title), findsOneWidget);
    wait.complete();
    await t.pumpAndSettle();
    expect(find.text(io.title), findsOneWidget);
    expect(io.streams.where((f) => f.hasListener), hasLength(1));
    await close(t);
  });
  testWidgets('no reconnect after capability withdrawal', (t) async {
    await mount(t);
    io.advertised = false;
    await event(t);
    expect(io.streams.single.hasListener, false);
    final total = io.reads;
    await event(t);
    expect(io.reads, total);
    await close(t);
  });

  for (final code in [null, 'session_denied']) {
    testWidgets(
      'stream denial $code clears directory and cancels stale reads',
      (t) async {
        await mount(t);
        final wait = io.slow = Completer<void>();
        await event(t);
        io.streams.single.addError(GatewayHttpFailure(403, code: code));
        await t.pumpAndSettle();
        expect(find.text(io.title), findsNothing);
        wait.complete();
        await t.pumpAndSettle();
        expect(find.text(io.title), findsNothing);
        if (code == null) {
          expect(w.connected, isFalse);
          expect(w.canSubmit, isFalse);
          expect(w.error, contains('访问已失效'));
        } else {
          expect(w.connected, isTrue);
          expect(find.textContaining('访问已失效'), findsOneWidget);
        }
        expect(io.streams, hasLength(1));
        await close(t);
      },
    );
  }
}
