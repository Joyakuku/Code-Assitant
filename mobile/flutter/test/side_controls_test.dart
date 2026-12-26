import 'dart:async';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'side_fixture.dart';

class _Children extends SideFixture {
  bool directoryOffline = false;
  @override
  Future<Json> request(String path, [Json? body]) async {
    if (body == null && directoryOffline && path.contains('side-chat')) {
      throw TimeoutException('directoryOffline');
    }
    return super.request(path, body);
  }
}

void main() {
  late _Children io;
  late Workbench w;
  late SideSpace space;
  Future<void> connect() async {
    io = _Children();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('只留在主聊');
    space = SideSpace(w);
  }

  Future<void> finish() async {
    expect(w.draft, '只留在主聊');
    w.dispose();
    await io.events.close();
    await io.ledger.events.close();
  }

  Future<void> tap(WidgetTester t, String label) async {
    final target = find.text(label).last;
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<SideReader> start(WidgetTester t, {bool temporary = false}) async {
    final thread = (await space.directory()).find(
      temporary ? SideFixture.temporary : SideFixture.saved,
    )!;
    final reader = SideReader(space, thread);
    await t.pumpWidget(MaterialApp(home: SideConversation(reader)));
    await t.pumpAndSettle();
    return reader;
  }

  testWidgets(
    'tabs separate temporary sessions and decline closing without a mutation',
    (t) async {
      await connect();
      await t.pumpWidget(MaterialApp(home: SidePage(space)));
      await t.pumpAndSettle();
      expect(find.text('对比两种缓存策略'), findsOneWidget);
      expect(find.text('临时验证方案'), findsNothing);
      await tap(t, '临时侧聊');
      expect(find.text('临时验证方案'), findsOneWidget);
      expect(find.text('对比两种缓存策略'), findsNothing);
      await t.tap(find.byTooltip('结束临时侧聊 · 临时验证方案'));
      await t.pumpAndSettle();
      expect(find.text('结束并清除'), findsOneWidget);
      await tap(t, '取消');
      expect(io.writes, isEmpty);
      expect(io.children[SideFixture.temporary], isTrue);
      await t.pumpWidget(const SizedBox());
      await finish();
    },
  );

  testWidgets(
    'transient directory interruption retains last list but bars creation',
    (t) async {
      await connect();
      await t.pumpWidget(MaterialApp(home: SidePage(space)));
      await t.pumpAndSettle();
      io.directoryOffline = true;
      await t.tap(find.byTooltip('刷新侧聊'));
      await t.pumpAndSettle();
      expect(find.text('对比两种缓存策略'), findsOneWidget);
      expect(find.text('侧聊列表未更新，请刷新重试'), findsOneWidget);
      expect(
        t.widget<TextButton>(find.widgetWithText(TextButton, '新建侧聊')).onPressed,
        isNull,
      );
      io.directoryOffline = false;
      await tap(t, '刷新侧聊');
      expect(find.text('侧聊列表未更新，请刷新重试'), findsNothing);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await finish();
    },
  );

  testWidgets(
    'expired child hides prior input and never creates a replacement',
    (t) async {
      await connect();
      await start(t, temporary: true);
      await t.enterText(find.byType(TextField).last, '仅临时');
      await t.pumpAndSettle();
      io.children.remove(SideFixture.temporary);
      await t.tap(find.byTooltip('刷新对话'));
      await t.pumpAndSettle();
      expect(find.text('侧聊已失效'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      await tap(t, '刷新侧聊');
      expect(io.writes, isEmpty);
      expect(io.children.containsKey(SideFixture.temporary), isFalse);
      await t.pumpWidget(const SizedBox());
      await finish();
    },
  );

  testWidgets('read-only side can search and never offers a write', (t) async {
    await connect();
    io.metaChanges['readOnly'] = true;
    await start(t);
    expect(find.text('此侧聊当前仅可阅读'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tap(t, '侧聊操作');
    expect(find.text('搜索侧聊内容'), findsOneWidget);
    for (final action in ['添加侧聊附件', '侧聊消息队列', '侧聊模型和思考强度', '停止侧聊任务']) {
      expect(find.text(action), findsNothing);
    }
    await t.pumpWidget(const SizedBox());
    await finish();
    expect(io.writes, isEmpty);
  });

  testWidgets(
    'only a verified live turn exposes queue and steer; cancel preserves text',
    (t) async {
      await connect();
      io.live = true;
      final r = await start(t);
      await t.enterText(find.byType(TextField).last, '补充一个问题');
      await t.pumpAndSettle();
      expect(find.text('排队发送'), findsOneWidget);
      await tap(t, '补充当前任务');
      await tap(t, '取消');
      await tap(t, '侧聊操作');
      expect(find.text('停止侧聊任务'), findsOneWidget);
      await tap(t, '停止侧聊任务');
      await tap(t, '取消');
      expect(r.draft, '补充一个问题');
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await finish();
    },
  );

  testWidgets('unknown side message checks its own receipt without a repost', (
    t,
  ) async {
    await connect();
    final r = await start(t);
    await t.enterText(find.byType(TextField).last, '仅发到侧聊');
    await t.pumpAndSettle();
    io.lose = true;
    await t.tap(find.byTooltip('发送到侧聊'));
    await t.pumpAndSettle();
    io.lose = false;
    expect(find.text('侧聊发送结果待确认'), findsOneWidget);
    final marker = await space.pending(r.key);
    expect(marker, isNotNull);
    await tap(t, '侧聊操作');
    await tap(t, '查询侧聊发送回执');
    expect(find.textContaining('仍未确认送达'), findsOneWidget);
    await tap(t, '返回');
    expect(await space.pending(r.key), marker);
    expect(io.writes, hasLength(1));
    expect(r.draft, '仅发到侧聊');
    await t.pumpWidget(const SizedBox());
    await finish();
  });
}
