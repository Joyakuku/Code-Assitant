import 'package:code_assistant/main.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'delta_fixture.dart';
import 'fixture.dart';
import 'side_fixture.dart';

void main() {
  Future<void> tap(WidgetTester t, String label) async {
    final f = find.text(label).last;
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  group('pending forms', () {
    late DeltaFixture io;
    late Workbench w;
    late ProviderContainer container;
    setUp(() async {
      io = DeltaFixture();
      container = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      w = container.read(workbenchProvider);
      await w.connect(machine);
    });
    tearDown(() async {
      container.dispose();
      await io.events.close();
    });
    Future<void> start(WidgetTester t) async {
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<void> ask(WidgetTester t) async {
      io.asyncQuestions = io.skipped = true;
      await w.refresh();
      await t.pumpAndSettle();
    }

    testWidgets('a held request cannot suppress a later live question', (
      t,
    ) async {
      await start(t);
      io.asyncQuestions = io.skipped = true;
      await w.refresh();
      w.questionForms.hold(w.view!.cards);
      await t.pumpAndSettle();
      expect(find.text('稍后回答'), findsNothing);
      io.alter = (p) {
        final meta = p['meta'];
        meta['requests'].add(<String, dynamic>{
          ...meta['requests'].last as Map,
          'id': 'later',
          'params': {
            'questions': [
              {
                'id': 'next',
                'question': '这次要验证哪一端？',
                'options': [
                  {'label': '手机'},
                ],
              },
            ],
          },
        });
        meta['approvalVersions'].add({
          'id': 'later',
          'version': 'c' * 24,
          'scope': 'd' * 24,
        });
      };
      await w.refresh();
      await t.pumpAndSettle();
      expect(w.view!.cards, hasLength(2));
      expect(find.text('这次要验证哪一端？'), findsOneWidget);
      expect(find.text('稍后回答'), findsOneWidget);
      await tap(t, '稍后回答');
      expect(io.bodies, isEmpty);
    });
    for (final deferred in [true, false]) {
      testWidgets(
        'warm resume at the end offers only new questions, deferred=$deferred',
        (t) async {
          await start(t);
          if (deferred) {
            await ask(t);
            await tap(t, '稍后回答');
          }
          await w.disconnect(pause: true);
          await t.pump();
          io.asyncQuestions = io.skipped = true;
          await w.resumeSession();
          await t.pumpAndSettle();
          expect(w.view?.cards, isNotEmpty, reason: w.error);
          expect(find.text('稍后回答'), deferred ? findsNothing : findsOneWidget);
          if (!deferred) await tap(t, '稍后回答');
          expect(io.bodies, isEmpty);
          await w.disconnect();
          await t.pump();
        },
      );
    }
    testWidgets('typing is uninterrupted, blur offers pending question', (
      t,
    ) async {
      await start(t);
      await t.enterText(find.byType(TextField).last, '主聊编辑中');
      await ask(t);
      expect(find.byType(AlertDialog), findsNothing);
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      expect(find.text('稍后回答'), findsOneWidget);
      await tap(t, '稍后回答');
      expect(w.draft, '主聊编辑中');
      expect(io.bodies, isEmpty);
    });
    for (final back in [true, false]) {
      testWidgets(
        'defer via ${back ? "back" : "barrier"} persists selections only in memory',
        (t) async {
          io.alter = (p) {
            final q = p['meta']['requests'].first['params']['questions'].first;
            q['options'] = [
              {'label': '消息队列'},
            ];
          };
          await ask(t);
          await start(t);
          await t.enterText(find.byType(TextFormField), '敏感临时回答');
          await tap(t, '消息队列');
          if (back) {
            await t.binding.handlePopRoute();
          } else {
            await t.tapAt(const Offset(5, 5));
          }
          await t.pumpAndSettle();
          await w.refresh();
          await t.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(io.vault.toString(), isNot(contains('敏感临时回答')));
          await tap(t, '继续回答');
          expect(
            t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
            isTrue,
          );
          await tap(t, '消息队列');
          expect(find.text('敏感临时回答'), findsOneWidget);
          expect(io.bodies, isEmpty);
        },
      );
    }
    for (final change in [
      'version',
      'scope',
      'question',
      'missing',
      'permission',
      'session',
    ]) {
      testWidgets(
        '$change invalidates an open form and cannot revive its draft',
        (t) async {
          await ask(t);
          await start(t);
          await t.enterText(find.byType(TextFormField), '未提交答案');
          final previous = io.version;
          final scope = io.scope;
          switch (change) {
            case 'version':
              io.version = 'f' * 24;
            case 'scope':
              io.scope = 'a' * 24;
            case 'question':
              io.alter = (p) =>
                  p['meta']['requests']
                          .first['params']['questions']
                          .first['question'] =
                      '新问题';
            case 'missing':
              io.asyncQuestions = false;
            case 'permission':
              io.alter = (p) => p['meta']['access']['canApprove'] = false;
            case 'session':
              await w.open(w.chats.firstWhere((c) => c.id == second));
          }
          await w.refresh();
          await t.pumpAndSettle();
          expect(find.text('未提交答案'), findsNothing);
          expect(find.text('提交回答'), findsNothing);
          expect(find.text('请求已变化'), findsOneWidget);
          io.version = previous;
          io.scope = scope;
          io.alter = null;
          io.asyncQuestions = true;
          await w.refresh();
          await t.pumpAndSettle();
          expect(find.text('未提交答案'), findsNothing);
          await tap(t, '关闭');
          expect(find.byType(TextFormField), findsOneWidget);
          expect(find.text('未提交答案'), findsNothing);
          expect(io.bodies, isEmpty);
          await t.pumpWidget(const SizedBox.shrink());
          await w.disconnect();
        },
      );
    }
    testWidgets('stale server echo cannot submit a second answer', (t) async {
      await ask(t);
      await start(t);
      await t.enterText(find.byType(TextFormField), '一次');
      await t.pump();
      await tap(t, '提交回答');
      await w.refresh();
      await t.pumpAndSettle();
      expect(io.bodies, hasLength(1));
      expect(find.text('回答已提交，等待更新'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      io.version = '5' * 24;
      await w.refresh();
      await t.pumpAndSettle();
      expect(find.text('稍后回答'), findsOneWidget);
      expect(find.text('一次'), findsNothing);
    });
    testWidgets('read-only popup, no automatic approval prompt', (t) async {
      io.approval = true;
      await w.refresh();
      await start(t);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('查看待审批操作'), findsOneWidget);
      await tap(t, '查看待审批操作');
      await tap(t, '稍后');
      expect(io.bodies, isEmpty);
    });
    testWidgets('unknown receipt blocks a second answer', (t) async {
      io.overrideReceipt = {'status': 'requested'};
      await ask(t);
      await start(t);
      await t.enterText(find.byType(TextFormField), '一次');
      await t.pump();
      await tap(t, '提交回答');
      await w.refresh();
      await t.pumpAndSettle();
      expect(w.pending, isNotEmpty);
      expect(io.bodies, hasLength(1));
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        t
            .widget<TextButton>(
              find.ancestor(
                of: find.text('继续回答'),
                matching: find.byWidgetPredicate((w) => w is TextButton),
              ),
            )
            .onPressed,
        isNull,
      );
    });
  });
  testWidgets(
    'DeepSeek versionless question retains selected option and uses native envelope',
    (t) async {
      final io = Fixture()..question = true;
      final c = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(() async {
        c.dispose();
        await io.events.close();
      });
      final w = c.read(workbenchProvider);
      await w.connect(machine);
      await w.choose(w.api.entries.last);
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const AssistantApp()),
      );
      await t.pumpAndSettle();
      await tap(t, '默认');
      await tap(t, '稍后回答');
      await w.refresh();
      await t.pumpAndSettle();
      await tap(t, '继续回答');
      expect(
        t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      await tap(t, '提交回答');
      expect(io.bodies.single['answers']['q1']['answers'], ['默认']);
      expect(find.text('回答已提交，等待更新'), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
      await w.disconnect();
    },
  );
  for (final temporary in [false, true]) {
    testWidgets('side question defer and submit, temporary=$temporary', (
      t,
    ) async {
      final io = SideFixture()
        ..live = true
        ..ask = true;
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
        await io.ledger.events.close();
      });
      await w.connect(machine);
      await w.edit('主聊原文');
      io.metaChanges = {
        'requests': [
          {
            'id': 'req',
            'supported': true,
            'method': 'item/tool/requestUserInput',
            'params': {
              'questions': [
                {'id': 'q', 'question': '要走哪种流程？'},
              ],
            },
          },
        ],
      };
      final space = SideSpace(w);
      final reader = SideReader(
        space,
        (await space.directory()).items.singleWhere(
          (e) => e.temporary == temporary,
        ),
      );
      await t.pumpWidget(MaterialApp(home: SideConversation(reader)));
      await t.pumpAndSettle();
      expect(find.text('要走哪种流程？'), findsOneWidget);
      await t.enterText(find.byType(TextFormField), '分步执行');
      await tap(t, '稍后回答');
      expect(io.bodies, isEmpty);
      await tap(t, '继续回答侧聊问题');
      expect(find.text('分步执行'), findsOneWidget);
      await tap(t, '提交回答');
      expect(io.bodies.single['response']['answers']['q'], ['分步执行']);
      expect(w.draft, '主聊原文');
      expect(io.vault.toString(), isNot(contains('分步执行')));
      await t.pumpWidget(const SizedBox.shrink());
      await w.disconnect();
    });
  }
}
