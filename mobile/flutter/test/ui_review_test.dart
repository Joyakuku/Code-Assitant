import 'dart:convert';

import 'package:code_assistant/agent_notice.dart';
import 'package:code_assistant/answer_controls.dart';
import 'package:code_assistant/composer_goal.dart';
import 'package:code_assistant/conversation.dart' show ChatBody;
import 'package:code_assistant/document_reader.dart';
import 'package:code_assistant/main.dart' show AssistantApp;
import 'package:code_assistant/reference_inline.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/turn_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/ui_review/review.dart';
import 'fixture.dart' show machine;

void main() {
  Future<void> review(
    WidgetTester t,
    ReviewMode scene,
    Future<void> Function(ReviewSession) verify, {
    Size size = const Size(390, 860),
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final session = ReviewSession(ReviewFixture(scene));
    try {
      await session.start();
      expect(session.work.connected, isTrue, reason: session.work.error);
      expect(session.work.io, same(session.fixture));
      expect(session.work.io, isNot(isA<PrivateTransport>()));
      expect(session.work.alerts, isNull);
      await t.pumpWidget(session.app());
      await t.pumpAndSettle();
      expect(find.byType(AssistantApp), findsOneWidget);
      expect(session.work.view!.separateProse, isTrue);
      await verify(session);
      expect(session.fixture.writes, isEmpty);
      expect(session.fixture.posted, isEmpty);
      expect(t.takeException(), isNull);
    } finally {
      await t.pumpWidget(const SizedBox());
      await session.close();
    }
  }

  for (final size in [
    const Size(360, 780),
    const Size(430, 935),
    const Size(900, 640),
  ]) {
    testWidgets('review idle, first-turn timing and steering at $size', (
      t,
    ) async {
      await review(t, ReviewMode.idle, (session) async {
        expect(find.byType(GoalSummary), findsOneWidget);
        expect(find.text('GPT-5.4 · 高'), findsOneWidget);
        expect(find.text('按需询问'), findsOneWidget);
        expect(find.byTooltip('停止任务'), findsNothing);
        expect(find.text(reviewTitle), findsWidgets);
        final card = t.getRect(find.byType(ChangeSummary));
        final actions = t.getRect(find.byType(AnswerActions));
        expect(actions.top, card.bottom);
        expect(actions.left, card.left);
        expect(
          find.textContaining('检查记录 (line 419)', findRichText: true),
          findsOneWidget,
        );
        final timeline = Scrollable.of(
          t.element(find.byType(ChangeSummary)),
        ).position;
        timeline.jumpTo(timeline.minScrollExtent);
        await t.pumpAndSettle();
        expect(find.text('用时 19 分 29 秒'), findsOneWidget);
        final lines = [
          question,
          firstProgress,
          followup,
          '会保留已有权限',
          lastFollowup,
        ];
        var y = double.negativeInfinity;
        for (final text in lines) {
          final row = find.textContaining(text, findRichText: true);
          expect(row, findsOneWidget, reason: text);
          final current = t.getTopLeft(row).dy;
          expect(current, greaterThan(y), reason: text);
          y = current;
        }
        expect(
          session.work.answers.values.single.parts.single['text'],
          finalText,
        );
        expect(
          utf8.decode(session.fixture.content).split('\n')[418],
          contains('已有权限保持不变'),
        );
        expect(
          session.fixture.calls.where((p) => p.contains('mode=process')),
          isEmpty,
        );
      }, size: size);
    });
  }

  testWidgets(
    'verified project citation opens at line 419 after a fresh range check',
    (t) async {
      await review(t, ReviewMode.idle, (session) async {
        final icon = find.byType(InlineDocumentIcon).last;
        await t.ensureVisible(icon);
        await t.pumpAndSettle();
        await t.tap(icon);
        await t.pumpAndSettle();
        expect(
          session.fixture.calls.where((path) => path.contains('mode=range')),
          isNotEmpty,
        );
        final reader = t.widget<DocumentReader>(find.byType(DocumentReader));
        expect(reader.line, 419);
        expect(reader.text.split('\n')[418], contains('已有权限保持不变'));
        expect(find.text('第 419 行', findRichText: true), findsOneWidget);
        expect(
          find.text('第 419 行，已有权限保持不变。', findRichText: true),
          findsOneWidget,
        );
      });
    },
  );

  testWidgets(
    'review uses actual native process expansion and drawer actions',
    (t) async {
      await review(t, ReviewMode.idle, (session) async {
        final opening = find.byKey(const ValueKey('展开思考与执行'));
        await t.ensureVisible(opening);
        await t.pumpAndSettle();
        await t.tap(opening);
        await t.pumpAndSettle();
        final steps = find.byTooltip('展开过程预览').first;
        await t.ensureVisible(steps);
        await t.pumpAndSettle();
        await t.tap(steps);
        await t.pumpAndSettle();
        expect(
          session.fixture.calls.where((p) => p.contains('mode=process')),
          isNotEmpty,
        );
        expect(find.text('上下文已自动压缩'), findsOneWidget);
        expect(find.text('已运行 6 条命令，已搜索网页 2 次'), findsOneWidget);
        await t.tap(find.byTooltip('会话详情与工作区'));
        await t.pumpAndSettle();
        expect(find.text('项目文件'), findsWidgets);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('对话列表'));
        await t.pumpAndSettle();
        expect(find.byTooltip('新建对话'), findsWidgets);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
      });
    },
  );

  for (final scene in [ReviewMode.single, ReviewMode.batch, ReviewMode.cycle]) {
    testWidgets(
      'review $scene starts a real second turn and deduplicates notices',
      (t) async {
        await review(t, scene, (session) async {
          final work = session.work;
          expect(
            find.textContaining(nextQuestion, findRichText: true),
            findsOneWidget,
          );
          expect(work.messages.last['originalQuestion'], isTrue);
          expect(work.messages.last['turnId'], work.view!.turn);
          expect(find.byTooltip('停止任务'), findsOneWidget);
          expect(work.agentNotices.value, isEmpty);
          final samples = <String>[];
          work.agentNotices.addListener(() {
            if (work.agentNotices.value.isNotEmpty) {
              samples.add(agentNoticeLabel(work.agentNotices.value));
            }
          });
          final expected = switch (scene) {
            ReviewMode.single => ['子智能体已完成'],
            ReviewMode.batch => ['2 个子智能体已完成'],
            _ => ['已启动子智能体', '与子智能体协作', '子智能体已停止', '已启动 2 个子智能体', '2 个子智能体已完成'],
          };
          session.schedule();
          session.schedule();
          final chip = find.byKey(const ValueKey('agent-capsule'));
          for (final (i, label) in expected.indexed) {
            await t.pump(
              Duration(
                milliseconds: i == 0
                    ? (scene == ReviewMode.cycle ? 3000 : 2000)
                    : 1300,
              ),
            );
            await t.pump(const Duration(milliseconds: 260));
            expect(samples.last, label);
            expect(chip, findsOneWidget);
            await t.pump(const Duration(milliseconds: 2200));
            await t.pump(const Duration(milliseconds: 240));
            expect(chip, findsNothing);
            expect(find.text(label), findsNothing);
          }
          await work.refresh(directory: false);
          await t.pumpAndSettle();
          expect(samples, expected);
          expect(chip, findsNothing);
          expect(
            work.messages
                .where((row) => row['agentEvent'] != null)
                .every((row) => row['turnId'] == work.view!.turn),
            isTrue,
          );
        });
      },
    );
  }

  testWidgets(
    'long review preserves the editable draft across keyboard and pause',
    (t) async {
      await review(t, ReviewMode.long, (session) async {
        final w = session.work;
        expect(w.draft, reviewDraft);
        expect(
          w.answers.values.single.parts.single['text'],
          contains('第 64 项检查'),
        );
        final editor = find.byType(TextField).last;
        await t.enterText(editor, '核对后的草稿');
        t.view.viewInsets = const FakeViewPadding(bottom: 250);
        await t.pumpAndSettle();
        expect(w.draft, '核对后的草稿');
        final history = find.ancestor(
          of: find.byType(ChangeSummary),
          matching: find.byType(CustomScrollView),
        );
        await t.drag(history, const Offset(0, 320));
        await t.pumpAndSettle();
        final before = w.location!;
        expect(before.key, w.answers.values.single.key);
        final answer = find.byWidgetPredicate(
          (widget) => widget is ChatBody && widget.row['key'] == before.key,
        );
        final top = t.getTopLeft(answer).dy;
        await w.disconnect(pause: true);
        await t.pump();
        expect(w.launchReading?.input, '核对后的草稿');
        expect(w.launchReading?.mark?.key, before.key);
        expect(t.getTopLeft(answer).dy, closeTo(top, 1));
        w.suspended = false;
        await w.connect(machine, resuming: true);
        await t.pumpAndSettle();
        expect(w.connected, isTrue, reason: w.error);
        expect(w.draft, '核对后的草稿');
        expect(t.getTopLeft(answer).dy, closeTo(top, 1));
        expect(t.widget<TextField>(editor).controller!.text, '核对后的草稿');
      });
    },
  );
}
