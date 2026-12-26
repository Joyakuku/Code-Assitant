import 'dart:async';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'side_fixture.dart';
import 'child_feed_fixture.dart';

void main() {
  late ChildFeedFixture io;
  late Workbench w;
  late SideReader reader;
  Future<void> open(
    WidgetTester t, {
    bool temporary = false,
    bool supported = true,
  }) async {
    io = ChildFeedFixture()..supported = supported;
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('原主聊');
    final space = SideSpace(w);
    reader = SideReader(
      space,
      (await space.directory()).items.singleWhere(
        (s) => s.temporary == temporary,
      ),
    );
    await t.pumpWidget(MaterialApp(home: SideConversation(reader)));
    await t.pumpAndSettle();
    expect(reader.messages.single['text'], io.reply);
  }

  Future<void> finish(WidgetTester t, {bool revoked = false}) async {
    if (revoked) {
      expect(w.connected, isFalse);
      expect(w.displayReading, isNull);
      expect(w.canSubmit, isFalse);
      expect(w.draft, isEmpty);
      expect(io.vault.values, contains('原主聊'));
    } else {
      expect(w.draft, '原主聊');
    }
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
    expect(io.feeds.any((s) => s.hasListener), false);
    w.dispose();
    await io.shutdown();
  }

  Future<void> fire(WidgetTester t, {int events = 1}) async {
    for (int i = 0; i < events; i++) {
      io.feeds.last.add(null);
    }
    await t.pump();
    await t.pump(const Duration(milliseconds: 160));
    await t.pumpAndSettle();
  }

  for (final temporary in [true, false]) {
    testWidgets(
      'side interruption pauses immediately and keeps the same editor temporary=$temporary',
      (t) async {
        await open(t, temporary: temporary);
        final field = find.byType(TextField).last;
        await t.enterText(field, '侧聊原稿');
        await t.pumpAndSettle();
        final editor = t.widget<TextField>(field).controller;
        final rect = t.getRect(field);
        final gate = io.delay = Completer<void>();
        await io.feeds.single.close();
        await t.pump();
        expect(reader.actionsPaused, isTrue);
        await expectLater(reader.verify(reader.view!), throwsStateError);
        await t.tap(find.byTooltip('发送到侧聊'));
        await t.pump();
        expect(find.text('正在恢复连接，可继续编辑草稿'), findsOneWidget);
        await t.enterText(field, '侧聊新稿');
        await t.pump(const Duration(milliseconds: 999));
        expect(find.text('正在恢复连接'), findsNothing);
        await t.pump(const Duration(milliseconds: 1));
        expect(find.text('正在恢复连接'), findsOneWidget);
        expect(t.getRect(field), rect);
        expect(t.widget<TextField>(field).controller, same(editor));
        gate.complete();
        await t.pumpAndSettle();
        expect(reader.actionsPaused, isFalse);
        expect(reader.draft, '侧聊新稿');
        expect(find.text('正在恢复连接'), findsNothing);
        await finish(t);
      },
    );

    testWidgets('single verified stream and burst for temporary=$temporary', (
      t,
    ) async {
      await open(t, temporary: temporary);
      expect(io.watchSpecs.single, {
        'provider': 'codex',
        'entry': '',
        'kind': 'session',
        'id': temporary ? SideFixture.temporary : SideFixture.saved,
        'host': 'local',
      });
      await t.enterText(find.byType(TextField).last, '侧聊输入');
      await t.pumpAndSettle();
      io.reply = '合并后的回复';
      await fire(t, events: 80);
      expect(io.reads, 2);
      expect(reader.messages.single['text'], io.reply);
      expect(reader.draft, '侧聊输入');
      expect(
        t.widget<TextField>(find.byType(TextField).last).controller!.text,
        '侧聊输入',
      );
      expect(io.feeds, hasLength(1));
      await finish(t);
    });
    testWidgets(
      'child permission change while subscribed temporary=$temporary',
      (t) async {
        await open(t, temporary: temporary);
        if (temporary) {
          io.children.remove(SideFixture.temporary);
        } else {
          io.childAccount = 'f' * 64;
        }
        await fire(t);
        expect(reader.invalid, true);
        expect(io.feeds.last.hasListener, false);
        expect(find.byType(TextField), findsNothing);
        await finish(t);
      },
    );
  }
  for (final temporary in [false, true]) {
    testWidgets(
      'a late keyboard callback cannot change the retained draft of an invalid side chat, temporary=$temporary',
      (t) async {
        await open(t, temporary: temporary);
        final field = find.byType(TextField).last;
        await t.enterText(field, '保留编辑');
        await t.pumpAndSettle();
        final change = t.widget<TextField>(field).onChanged!;
        final key = reader.key;
        expect(reader.draft, '保留编辑');
        io.feeds.single.addError(
          GatewayHttpFailure(403, code: 'session_denied'),
        );
        await t.pumpAndSettle();
        expect(reader.invalid, isTrue);
        expect(find.byType(TextField), findsNothing);
        change('迟到的编辑');
        await t.pumpAndSettle();
        expect(reader.draft, '保留编辑');
        await w.sideDraftWrites;
        expect(
          temporary ? w.temporaryDrafts[key] : io.vault['draft:$key'],
          '保留编辑',
        );
        await expectLater(reader.edit('过期'), throwsStateError);
        expect(t.takeException(), isNull);
        await finish(t);
      },
    );
  }
  testWidgets('unsupported gateway uses periodic refresh', (t) async {
    await open(t, supported: false);
    io.reply = '定时读取';
    await t.pump(const Duration(seconds: 11));
    await t.pumpAndSettle();
    expect(io.reads, 2);
    expect(reader.messages.single['text'], io.reply);
    expect(io.feeds, isEmpty);
    await finish(t);
  });
  testWidgets('capability may be revoked on a later verification', (t) async {
    await open(t);
    io.supported = false;
    await fire(t);
    expect(io.feeds.single.hasListener, false);
    expect(reader.supportsStream, false);
    await finish(t);
  });
  testWidgets('one follow-up read after a slow response', (t) async {
    await open(t);
    final gate = io.delay = Completer<void>();
    io.reply = '暂存';
    await fire(t);
    io.reply = '已完成';
    await fire(t, events: 50);
    expect(io.reads, 2);
    gate.complete();
    await t.pump();
    await t.pump(const Duration(milliseconds: 170));
    await t.pumpAndSettle();
    expect(io.reads, 3);
    expect(reader.messages.single['text'], io.reply);
    await finish(t);
  });
  for (final (status, code) in [
    (401, null),
    (403, null),
    (403, 'session_denied'),
  ]) {
    testWidgets('stream denial $status $code overrides late read', (t) async {
      await open(t);
      final gate = io.delay = Completer<void>();
      io.reply = '拒绝后不展示';
      await fire(t);
      io.feeds.single.addError(GatewayHttpFailure(status, code: code));
      await t.pumpAndSettle();
      gate.complete();
      await t.pumpAndSettle();
      expect(reader.invalid, true);
      expect(reader.messages.single['text'], isNot(io.reply));
      expect(find.byType(TextField), findsNothing);
      await t.pump(const Duration(seconds: 30));
      expect(io.feeds, hasLength(1));
      expect(io.reads, 2);
      await finish(t, revoked: code == null);
    });
  }
  for (final status in [400, 401, 403, 404, 410]) {
    testWidgets('withdraw on verified child HTTP $status', (t) async {
      await open(t);
      io.denial = status;
      await fire(t);
      expect(reader.invalid, true);
      expect(io.feeds.single.hasListener, false);
      expect(find.byType(TextField), findsNothing);
      await finish(t, revoked: status == 401 || status == 403);
    });
  }
  testWidgets('hide behind search and resume with verified child', (t) async {
    await open(t);
    await t.tap(find.text('侧聊操作'));
    await t.pumpAndSettle();
    await t.tap(find.text('搜索侧聊内容'));
    await t.pumpAndSettle();
    expect(io.feeds.single.hasListener, false);
    io.reply = '搜索期间更新';
    await t.pump(const Duration(seconds: 22));
    expect(io.reads, 1);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 200));
    await t.pumpAndSettle();
    expect(reader.messages.single['text'], io.reply);
    expect(io.feeds.where((f) => f.hasListener), hasLength(1));
    await finish(t);
  });
  testWidgets('one retry then polling on immediate EOF', (t) async {
    await open(t);
    for (int i = 0; i < 2; i++) {
      await io.feeds.last.close();
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
    }
    expect(io.feeds, hasLength(2));
    expect(io.feeds.last.hasListener, false);
    io.reply = '定时复核';
    await t.pump(const Duration(seconds: 11));
    await t.pumpAndSettle();
    expect(reader.messages.single['text'], io.reply);
    expect(io.feeds, hasLength(2));
    await finish(t);
  });
}
