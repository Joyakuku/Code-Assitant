import 'package:code_assistant/answer_controls.dart';
import 'package:code_assistant/answers.dart';
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/draft_usage.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/turn_folding.dart';
import 'package:code_assistant/turn_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/workspace_drawer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'fixture.dart';
import 'side_fixture.dart';
import 'side_reply_fixture.dart';
import 'startup_fixture.dart';
import 'turn_fixture.dart';

class _SideCards extends SideReplyFixture implements ArchivePort {
  final archive = ArchiveFixture();
  @override
  Future<Object?> archiveRequest(Json request) =>
      archive.archiveRequest(request);
}

List<Json> example({int files = 2}) {
  final io = TurnFixture();
  if (files != 2) {
    io.event['fileSummary'] = {
      'basis': 'net',
      'count': files,
      'added': files,
      'removed': 0,
      'files': [
        for (var i = 0; i < files; i++)
          {'path': 'test/change_$i.dart', 'added': 1, 'removed': 0},
      ],
    };
  }
  return [
    io.messages.first,
    {...io.messages.last, 'key': 'opening', 'text': '第一段'},
    {...io.messages.last, 'text': '最终答复'},
    io.event,
  ];
}

void main() {
  void phone(WidgetTester t) {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 890);
    addTearDown(t.view.reset);
  }

  Future<void> show(WidgetTester t, Workbench w) async {
    phone(t);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: w,
            builder: (_, _) => Conversation(w),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Rect checkCard(WidgetTester t, {bool local = false}) {
    final summary = find.byType(ChangeSummary);
    final card = t.getRect(summary);
    expect(card.left, 16);
    expect(card.right, 374);
    final controls = find.descendant(
      of: find.byType(ConversationChanges),
      matching: local ? find.byType(IconButton) : find.byType(AnswerActions),
    );
    if (local) {
      expect(find.byType(AnswerActions), findsNothing);
      expect(controls, findsNWidgets(2));
      for (final button in t.widgetList<IconButton>(controls)) {
        expect(button.onPressed, isNull);
      }
    } else {
      expect(controls, findsOneWidget);
      expect(find.byType(AnswerActions), findsOneWidget);
    }
    expect(t.getTopLeft(controls.first), Offset(card.left, card.bottom));
    expect(t.getRect(controls.first).height, 48);
    return card;
  }

  group('verified adjacent change summary', () {
    late StartupFixture io;
    late Workbench w;
    Future<void> start({int files = 2}) async {
      io = StartupFixture();
      io.messages
        ..clear()
        ..addAll(example(files: files));
      w = Workbench(io);
      await w.connect(machine);
    }

    tearDown(() async {
      w.dispose();
      await io.events.close();
    });

    test('only the original completed same-turn pair is eligible', () async {
      await start();
      final view = w.view!;
      TurnLayout layout(
        List<Json> rows, {
        Json wire = const {},
        bool checked = false,
      }) {
        final snapshot = Snapshot(view.chat, {...view.wire, ...wire});
        return TurnChoices().project(
          snapshot,
          rows,
          collectAnswers(rows),
          complete: (_) => true,
          verified: (_) => checked,
        );
      }

      final [q, first, a, c] = w.messages;
      final normal = layout(w.messages);
      expect(normal.items, w.messages);
      expect(normal.deferred.keys, [a]);
      expect(normal.afterChanges[c]!.parts, [first, a]);
      final paged = [
        q,
        first,
        {...a, 'truncated': true},
        c,
      ];
      expect(layout(paged).deferred, isEmpty);
      expect(layout(paged, checked: true).afterChanges.keys, [c]);
      for (final wire in <Json>[
        {'gaps': true},
        {'hasNewer': true},
        {'readable': false},
        {'pendingFinal': true},
        {
          'meta': {...view.meta, 'connected': false},
        },
        {
          'meta': {...view.meta, 'loadingHistory': true},
        },
        {
          'meta': {...view.meta, 'status': 'active'},
        },
        {
          'meta': {
            ...view.meta,
            'requests': [
              {'id': 'awaiting'},
            ],
          },
        },
      ]) {
        expect(
          layout(w.messages, wire: wire).deferred,
          isEmpty,
          reason: wire.toString(),
        );
      }
      for (final items in <List<Json>>[
        [q, a],
        [a, c],
        [q, c, a],
        [
          q,
          a,
          {...c, 'turnId': 'other'},
        ],
        [
          q,
          a,
          {...c, 'truncated': true},
        ],
        [
          q,
          a,
          {...c, 'turnCompletionKnown': false},
        ],
        [
          q,
          a,
          {...c, 'turnError': true},
        ],
        [
          q,
          a,
          {
            ...c,
            'fileSummary': {...obj(c['fileSummary']), 'count': 3},
          },
        ],
        [
          q,
          {...a, 'version': ''},
          c,
        ],
        [
          q,
          {...a, 'turnStatus': 'inProgress'},
          c,
        ],
        [
          q,
          a,
          {...c, 'key': "${'b' * 24}-1"},
          c,
        ],
        [
          q,
          a,
          {...a, 'key': 'intervening', 'role': 'event'},
          c,
        ],
        [
          q,
          a,
          {
            'key': 'done',
            'version': 'done-version',
            'turnId': 't',
            'turnStatus': 'completed',
            'role': 'activity',
            'kind': 'subAgentActivity',
            'status': 'completed',
            'title': '子智能体已完成',
            'text': '',
            'agentEvent': {
              'event': 'completed',
              'agents': [
                {
                  'id': '33333333-3333-4333-8333-333333333333',
                  'name': 'Review',
                },
              ],
            },
          },
          c,
        ],
      ]) {
        final result = layout(items);
        expect(result.deferred, isEmpty);
        expect(result.afterChanges, isEmpty);
      }
      expect(TurnChoices().project(view, w.messages, {}).afterChanges, isEmpty);
    });

    testWidgets(
      'body and card retain their rows and stable inactive frame through pause',
      (t) async {
        await start();
        final original = [...w.messages];
        final grant = w.answers.values.single;
        await show(t, w);
        final rect = checkCard(t);
        final toolbar = t.widget<AnswerActions>(find.byType(AnswerActions));
        expect(identical(toolbar.answer, grant), isTrue);
        expect(toolbar.key, ValueKey(grant.signature));
        expect(w.messages, original);
        expect(
          t.getBottomLeft(find.text('最终答复', findRichText: true)).dy,
          lessThan(rect.top),
        );
        final frame = w.saveScreen()!;
        await w.screenSaved;
        final restored = await LaunchReading.read(
          io,
          w.host,
          DraftUsage.owner(w.scope),
        );
        expect(restored!.rows, frame.rows);
        final saved = restored.rows;
        final local = TurnLayout.local(saved);
        expect(local.deferred.keys, [saved[saved.length - 2]]);
        expect(local.reserved, [saved.last]);
        expect(local.afterChanges, isEmpty);
        expect(
          TurnLayout.local(saved, gaps: {saved.last['key']}).reserved,
          isEmpty,
        );
        expect(
          TurnLayout.local([
            ...saved.take(saved.length - 1),
            {...saved.last, 'version': 'b' * 24},
          ]).reserved,
          isEmpty,
        );
        await w.disconnect(pause: true);
        await t.pump();
        expect(checkCard(t, local: true), rect);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'workspace records own just one inset and never gain answer controls',
      (t) async {
        await start();
        phone(t);
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(body: WorkspaceDrawer(WorkspaceTarget(w))),
          ),
        );
        await t.pumpAndSettle();
        final records = find.text('本轮记录');
        await t.ensureVisible(records);
        await t.pumpAndSettle();
        await t.tap(records);
        await t.pumpAndSettle();
        final rect = t.getRect(find.byType(ChangeSummary));
        final list = t.getRect(find.byType(ListView));
        expect(rect.left, list.left + 16);
        expect(rect.right, list.right - 16);
        expect(find.byType(ConversationChanges), findsNothing);
        expect(find.byType(AnswerActions), findsNothing);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      },
    );

    testWidgets(
      'expanded large file card keeps its measured rows without saving file paths',
      (t) async {
        await start(files: 12);
        await show(t, w);
        final collapsed = checkCard(t);
        await t.tap(find.text('查看全部 12 个文件'));
        await t.pumpAndSettle();
        final expanded = checkCard(t);
        expect(expanded.height, greaterThan(collapsed.height));
        expect(find.text('change_6.dart'), findsOneWidget);
        await w.disconnect(pause: true);
        await t.pump();
        expect(checkCard(t, local: true), expanded);
        expect(find.text('change_6.dart'), findsNothing);
        expect(find.text('共 12 个文件'), findsOneWidget);
        w.suspended = false;
        await w.connect(machine, resuming: true);
        await t.pumpAndSettle();
        expect(checkCard(t), expanded);
        expect(find.text('change_6.dart'), findsOneWidget);
        io.messages.last = {...io.messages.last, 'version': 'c' * 24};
        await w.refresh(directory: false);
        await t.pumpAndSettle();
        expect(checkCard(t).height, collapsed.height);
        expect(find.text('查看全部 12 个文件'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      },
    );

    testWidgets('moved toolbar quotes only the original final paragraphs', (
      t,
    ) async {
      await start();
      await w.edit('原草稿');
      await show(t, w);
      checkCard(t);
      await t.tap(find.byTooltip('更多答复操作'));
      await t.pumpAndSettle();
      await t.tap(find.text('引用完整答复'));
      await t.pumpAndSettle();
      expect(w.quotes.items.single.text, '第一段\n\n最终答复');
      expect(w.quotes.items.single.source, 'answer');
      expect(w.draft, '原草稿');
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    });

    testWidgets('a stale open menu cannot follow a replacement card', (
      t,
    ) async {
      await start();
      await show(t, w);
      checkCard(t);
      await t.tap(find.byTooltip('更多答复操作'));
      await t.pumpAndSettle();
      io.messages.last = {...io.messages.last, 'version': 'a' * 24};
      await w.refresh(directory: false);
      await t.pumpAndSettle();
      if (find.text('引用完整答复').evaluate().isNotEmpty) {
        await t.tap(find.text('引用完整答复'));
        await t.pumpAndSettle();
      }
      expect(w.quotes.items, isEmpty);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    });
  });

  testWidgets(
    'side toolbar keeps its own reading and draft callback, with a passive frame',
    (t) async {
      phone(t);
      final io = _SideCards();
      io.sent.add({...example(files: 6).last, 'turnId': io.turn});
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
        await io.ledger.events.close();
        await io.archive.events.close();
      });
      await w.connect(machine);
      await w.edit('主聊原文');
      final space = SideSpace(w);
      final reader = SideReader(
        space,
        (await space.directory()).find(SideFixture.saved)!,
      );
      await reader.refresh();
      await reader.edit('侧聊原文');
      await t.pumpWidget(MaterialApp(home: SideConversation(reader)));
      await t.pumpAndSettle();
      checkCard(t);
      final controls = t.widget<AnswerActions>(find.byType(AnswerActions));
      expect(controls.side, reader);
      expect(controls.answer, reader.answers.values.single);
      await t.tap(find.byTooltip('更多答复操作'));
      await t.pumpAndSettle();
      await t.tap(find.text('引用完整答复'));
      await t.pumpAndSettle();
      expect(reader.quotes.items.single.text, io.firstPart + io.lastPart);
      expect(reader.draft, '侧聊原文');
      expect(w.quotes.items, isEmpty);
      expect(w.draft, '主聊原文');
      await t.tap(find.text('查看全部 6 个文件'));
      await t.pumpAndSettle();
      expect(find.text('change_5.dart'), findsOneWidget);
      final rect = checkCard(t);
      await w.disconnect(pause: true);
      await t.pump();
      expect(checkCard(t, local: true), rect);
      expect(find.text('change_5.dart'), findsNothing);
      expect(find.text('共 6 个文件'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
}
