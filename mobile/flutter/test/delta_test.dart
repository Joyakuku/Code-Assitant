import 'dart:async';
import 'package:code_assistant/dialogs.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/live_text.dart';
import 'package:code_assistant/preferences.dart';
import 'package:code_assistant/recent_delta.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'delta_fixture.dart';
import 'fixture.dart';
import 'side_fixture.dart';

void main() {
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
    io.calls.clear();
  });
  tearDown(() async {
    container.dispose();
    await io.events.close();
  });
  test('message completion seals reused text inside an active turn', () async {
    final old = w.messages.last;
    io.alter = (p) => p['index'].last['status'] = 'completed';
    await w.refresh(directory: false);
    expect(w.messages.last['status'], 'completed');
    expect(w.messages.last['turnStatus'], 'inProgress');
    expect(w.messages.last['text'], old['text']);
    expect(liveCandidate(w.messages.last), isFalse);
    expect(old['status'], isNot('completed'));
  });
  for (final index in [0, 1, 2]) {
    test(
      'refresh $index reuses bodies, updates status and streaming text',
      () async {
        if (index != 0) await w.choose(w.api.entries[index]);
        final old = w.view!;
        io.done = true;
        await w.refresh(directory: false);
        final q = Uri.parse(io.calls.last).queryParametersAll;
        expect(q['known'], hasLength(3));
        expect(q.toString(), isNot(contains('项目')));
        expect(w.messages.first['text'], io.messages.first['text']);
        expect(w.messages.last['turnStatus'], 'completed');
        expect(old.wire['rows'].last['turnStatus'], 'inProgress');
        io.changed = true;
        await w.refresh(directory: false);
        expect(w.messages.last['text'], '流式内容更新');
        expect(w.view!.wire['unchanged'], hasLength(2));
        expect(io.writes, isEmpty);
      },
    );
  }
  test(
    'null assistant labels preserve the row but real updates replace them',
    () async {
      final original = w.messages.last;
      io.alter = (p) {
        p['index'].last['model'] = null;
        p['index'].last['effort'] = null;
      };
      await w.refresh(directory: false);
      expect(w.messages.last, same(original));
      io.alter = (p) {
        p['index'].last['model'] = 'Updated';
        p['index'].last['effort'] = 'high';
      };
      await w.refresh(directory: false);
      expect(w.messages.last['model'], 'Updated');
      expect(w.messages.last['effort'], 'high');
      io.alter = null;
      await w.refresh(directory: false);
      expect(w.messages.last['model'], isNull);
      expect(w.messages.last['effort'], isNull);
    },
  );
  test('reuse requires unchanged metadata including absent vs null', () async {
    final original = w.messages.first;
    io.changed = true;
    await w.refresh(directory: false);
    expect(w.messages.first, same(original));
    io.alter = (p) => p['index'][0]['timestamp'] = null;
    await w.refresh(directory: false);
    expect(w.messages.first, isNot(same(original)));
    expect(w.messages.first.containsKey('timestamp'), isTrue);
    expect(original.containsKey('timestamp'), isFalse);
    io.alter = null;
    await w.refresh(directory: false);
    expect(w.messages.first.containsKey('timestamp'), isFalse);
  });
  test(
    'retained rows lose file grants when the source stamp disappears',
    () async {
      io.changed = true;
      io.alter = (p) {
        p['sourceVersion'] = 'a' * 24;
        p['rows'].last['text'] = '[note](note.md)';
        p['files'] = [
          {
            'id': 'host-${'c' * 64}',
            'name': 'note.md',
            'reference': 'note.md',
            'scope': 'host',
            'path': '/demo/Atlas/note.md',
            'image': false,
          },
        ];
      };
      await w.refresh(directory: false);
      final original = w.messages.last;
      expect(w.replyFiles.files(original), hasLength(1));
      io.alter = (p) => p.remove('sourceVersion');
      await w.refresh(directory: false);
      expect(w.messages.last, same(original));
      expect(w.replyFiles.files(original), isEmpty);
    },
  );
  test('side reader uses delta only for refresh', () async {
    final side = SideDeltaFixture();
    final root = Workbench(side);
    addTearDown(() async {
      root.dispose();
      await side.events.close();
      await side.ledger.events.close();
    });
    await root.connect(machine);
    final space = SideSpace(root);
    final reader = SideReader(
      space,
      (await space.directory()).find(SideFixture.saved)!,
    );
    await reader.refresh();
    await reader.refresh();
    expect(reader.messages, hasLength(3));
    expect(side.calls.last, contains('&known='));
    await reader.verifyReading();
    expect(side.calls.last, isNot(contains('&known=')));
  });
  test(
    'no conditional reads for control and disabled preference survives restart',
    () async {
      await w.edit('发送');
      expect(await w.act(w.view!, 'send'), isTrue);
      final before = io.calls.takeWhile(
        (p) => !p.contains('/send?') && !p.contains('/delivery?'),
      );
      expect(
        before.where((p) => p.contains('mode=recent')).last,
        isNot(contains('&known=')),
      );
      await w.savePreferences(
        w.connection,
        w.preferences,
        w.preferences.change(delta: false),
      );
      await w.reconnect();
      await w.refresh(directory: false);
      expect(w.preferences.delta, isFalse);
      expect(io.calls.last, isNot(contains('&known=')));
      expect(DisplayPreferences.fallback.delta, isFalse);
    },
  );
  for (final alter in <String, void Function(Json)>{
    'index missing': (r) => r['index'].removeLast(),
    'duplicate key': (r) => r['index'][1] = r['index'][0],
    'invalid order': (r) => r['index'][1]['order'] = -1,
    'bad version': (r) => r['index'][0]['version'] = '8' * 24,
    'unknown reuse': (r) => r['unchanged'][1] = 'invalid',
    'different role': (r) => r['index'][1]['role'] = 'user',
    'repeated unchanged': (r) => r['unchanged'].add(r['unchanged'].first),
  }.entries) {
    test('${alter.key} retries a full read exactly once', () async {
      io.alter = (page) {
        if (page['unchanged'].isNotEmpty) alter.value(page);
      };
      await w.refresh(directory: false);
      expect(io.calls, hasLength(2));
      expect(io.calls.first, contains('known='));
      expect(io.calls.last, isNot(contains('known=')));
      expect(w.messages, hasLength(3));
      expect(w.error, isEmpty);
    });
  }
  for (final key in ['draftAccountIdentity', 'cwd', 'owner', 'readable']) {
    test('revoked or changed $key invalidates existing snapshot', () async {
      io.alter = (page) =>
          page['meta'][key] = key == 'readable' ? false : 'other';
      await w.refresh(directory: false);
      expect(w.view, isNull);
      expect(w.selected, isNull);
      expect(w.messages, isEmpty);
      expect(io.writes, isEmpty);
    });
  }
  test('late delta cannot restore a previous session', () async {
    final barrier = Completer<void>();
    io.hold = barrier;
    final loading = w.refresh(directory: false);
    await w.open(w.chats[1]);
    barrier.complete();
    await loading;
    expect(w.view!.chat.id, second);
    expect(io.calls.where((p) => p.contains('known=')), hasLength(1));
  });
  test('invalid cached rows never enter a URL', () {
    final s = w.view!;
    for (final bad in ['a&host=unknown', 'invalid', 'a' * 250]) {
      final row = {...w.messages.first, 'key': bad};
      expect(
        RecentDelta.prepare(
          s.chat,
          Snapshot(s.chat, {
            ...s.wire,
            'rows': [row],
          }),
        ),
        isNull,
      );
    }
  });
  test(
    'reset retains drafts, computer, alias and uncertain receipts',
    () async {
      final host = w.host, key = w.draftKey;
      await w.edit('保留输入');
      await w.renameComputer(host, '电脑', w.connection);
      await io.save('pending:$key', 'pending');
      await io.save('cookie:$host', 'secret');
      await expectLater(
        w.resetAuthorization(host, w.connection),
        throwsStateError,
      );
      await w.disconnect();
      final stale = w.connection;
      io.failForget = true;
      await expectLater(w.resetAuthorization(host, stale), throwsStateError);
      expect(w.removingComputer, isFalse);
      io.failForget = false;
      await expectLater(w.resetAuthorization(host, stale), throwsStateError);
      await w.resetAuthorization(host, w.connection);
      expect(io.resets, 2);
      expect(w.computers, contains(host));
      expect(await io.read('cookie:$host'), isNull);
      expect(await io.read('draft:$key'), '保留输入');
      expect(await io.read('pending:$key'), 'pending');
      expect(w.alias(host), '电脑');
      expect(io.calls, isEmpty);
    },
  );
  test('invalid question definitions and restricted options fail closed', () {
    final q = <String, dynamic>{'id': 'q', 'question': '题目'};
    for (final invalid in [
      [],
      [q, q],
      [q, 42],
      [
        {...q, 'id': '__proto__'},
      ],
      [
        {...q, 'secret': true},
      ],
      [
        {...q, 'allowCustom': false},
      ],
      [
        {
          ...q,
          'options': [null],
        },
      ],
      [
        {
          ...q,
          'options': [
            {'label': 'x'},
            {'label': 'x'},
          ],
        },
      ],
      [
        {...q, 'options': 'x'},
      ],
      List.filled(33, q),
    ]) {
      expect(validQuestions(invalid), isFalse);
    }
    expect(validQuestions([q]), isTrue);
    final card = {
      'questions': [
        {
          ...q,
          'options': [
            {'label': 'x'},
          ],
          'allowCustom': false,
        },
      ],
    };
    for (final list in [
      [],
      ['y'],
      ['x', 'x'],
      ['x', 'y'],
      [' '],
    ]) {
      expect(
        validReply(card, {
          'answers': {'q': list},
        }, false),
        isFalse,
      );
    }
  });
  test('skip bound to exact question, scope and receipt', () async {
    io.asyncQuestions = true;
    await w.refresh();
    final s = w.view!;
    Json args(String id) => {
      'requestId': 'async',
      'version': s.cards.single['version'],
      'response': {'action': 'skip', 'questionId': id},
    };
    expect(await w.act(s, 'respond', args('unknown')), isFalse);
    io.scope = 'd' * 24;
    expect(await w.act(s, 'respond', args('b')), isFalse);
    expect(io.writes, isEmpty);
    io.overrideReceipt = {'status': 'skipped', 'questionId': 'b'};
    expect(await w.act(w.view!, 'respond', args('b')), isFalse);
    expect(w.pending, isNotEmpty);
    expect(io.writes, hasLength(1));
    await w.refresh();
    expect(io.writes, hasLength(1));
  });
  test(
    'missing async grant or changed question never restores answers',
    () async {
      io.asyncQuestions = true;
      io.scope = '';
      await w.refresh();
      expect(w.view!.cards, isEmpty);
      io.scope = 'a' * 24;
      await w.refresh();
      final before = w.view!.cards.single;
      io.skipped = true;
      await w.refresh();
      final after = w.view!.cards.single, draft = ResponseDraft();
      expect(
        draft.restore(before, {...after, 'scope': 'f' * 24}, 'b'),
        isFalse,
      );
      expect(
        draft.restore(before, {
          ...after,
          'questions': [
            {'id': 'a', 'question': '变化'},
          ],
        }, 'b'),
        isFalse,
      );
      expect(draft.restore(before, after, 'b'), isTrue);
    },
  );
  Future<void> start(WidgetTester t) async {
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const AssistantApp(),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('cancel and confirm authorization reset', (t) async {
    await w.disconnect();
    await start(t);
    Future<void> click(String text) async {
      final f = find.text(text).last;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await t.tap(find.byTooltip('电脑操作').first);
    await t.pumpAndSettle();
    await click('重置授权');
    await click('取消');
    expect(io.resets, 0);
    await t.tap(find.byTooltip('电脑操作').first);
    await t.pumpAndSettle();
    await click('重置授权');
    await click('重置授权');
    expect(io.resets, 1);
    expect(find.text(w.host), findsOneWidget);
  });
  testWidgets('multiple pending cards, skip one and retain unsubmitted input', (
    t,
  ) async {
    io.approval = io.asyncQuestions = true;
    await w.refresh();
    await start(t);
    Future<void> click(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    expect(find.text('回答问题'), findsOneWidget);
    await t.enterText(find.byType(TextFormField).first, '消息列表');
    await click(find.text('稍后回答'));
    await w.refresh();
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(io.bodies, isEmpty);
    await click(find.text('待处理 · 2 项'));
    await click(find.text('优先验证哪个模块？'));
    expect(find.text('消息列表'), findsOneWidget);
    await click(find.text('跳过此题').last);
    await click(find.text('确认跳过'));
    expect(find.text('消息列表'), findsOneWidget);
    expect(find.text('还需要补充什么？'), findsNothing);
    expect(io.bodies.single['response'], {'action': 'skip', 'questionId': 'b'});
    await click(find.text('提交回答'));
    expect(io.bodies.last['response'], {
      'answers': {
        'a': ['消息列表'],
      },
    });
  });
  testWidgets('multi selection and custom answer coexist', (t) async {
    io.asyncQuestions = true;
    io.skipped = true;
    io.alter = (p) {
      final r = p['meta']['requests'].first;
      r['method'] = 'tool/requestUserInput';
      r['params']['questions'].first.addAll({
        'multiSelect': true,
        'options': [
          {'label': '选项 A'},
        ],
      });
    };
    await w.refresh();
    await start(t);
    expect(find.byType(AlertDialog), findsOneWidget);
    await t.pumpAndSettle();
    await t.tap(find.text('选项 A'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField), '更多内容');
    await t.pumpAndSettle();
    await t.tap(find.text('提交回答'));
    await t.pumpAndSettle();
    expect(io.bodies.single['response']['answers']['a'], ['选项 A', '更多内容']);
  });
}
