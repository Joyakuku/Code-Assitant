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

  Future<void> finish(WidgetTester t) async {
    expect(w.draft, '原主聊');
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
  for (final status in [401, 403]) {
    testWidgets('stream denial $status overrides late read', (t) async {
      await open(t);
      final gate = io.delay = Completer<void>();
      io.reply = '拒绝后不展示';
      await fire(t);
      io.feeds.single.addError(GatewayHttpFailure(status));
      await t.pumpAndSettle();
      gate.complete();
      await t.pumpAndSettle();
      expect(reader.invalid, true);
      expect(reader.messages.single['text'], isNot(io.reply));
      expect(find.byType(TextField), findsNothing);
      await t.pump(const Duration(seconds: 30));
      expect(io.feeds, hasLength(1));
      expect(io.reads, 2);
      await finish(t);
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
      await finish(t);
    });
  }
  testWidgets('hide behind search and resume with verified child', (t) async {
    await open(t);
    await t.tap(find.byTooltip('搜索侧聊内容'));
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
