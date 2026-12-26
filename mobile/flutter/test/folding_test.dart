import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/answers.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/inline_process.dart';
import 'package:code_assistant/activity_copy.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/passive_scope.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/session_window.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/side_position.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/turn_folding.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'folding_fixture.dart';
import 'side_fixture.dart';
import 'side_reply_fixture.dart';
import 'turn_fixture.dart';

void main() {
  late Workbench w;
  late FoldingFixture io;
  late ProviderContainer store;
  late TurnChoices choices;
  setUp(() async {
    io = FoldingFixture();
    choices = TurnChoices();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    store.dispose();
    await io.events.close();
  });
  TurnLayout project(List<Json> items, {Snapshot? view}) =>
      choices.project(view ?? w.view!, items, collectAnswers(items));
  test(
    'baseline timeline authorizes the segment and its exact elapsed time',
    () async {
      final result = await gatewayProjection([
        '-B',
        '-c',
        r'''
import json
from bridge.features.sessions import sync
from bridge.features.sessions.timeline import Timeline
t=Timeline()
t.update(dict(id='11111111-1111-4111-8111-111111111111',sequence=1,requests=[],status='idle',
    turns=[dict(id='t',status='completed',startedAt=1000,completedAt=79000,messages=[
      dict(id='u',role='user',kind='userMessage',text='检查'),
      dict(id='c',role='assistant',kind='agentMessage',phase='commentary',text='核对'),
      dict(id='r',role='reasoning',kind='reasoning',text='摘要'),
      dict(id='cmd',role='activity',kind='commandExecution',text='flutter test'),
      dict(id='a',role='assistant',phase='final_answer',kind='agentMessage',text='已完成')])]),conversation=True)
p=sync.read(t,'recent',limit=50)
key=p['rows'][1]['processCursor']
mode,options=sync.parse_query({'mode':['process'],'key':[key],'limit':['20']})
print(json.dumps([p,sync.read(t,mode,**options)]))
''',
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final pages = rows(jsonDecode(result.stdout));
      final s = Snapshot(w.view!.chat, pages.first);
      final items = rows(s.wire['rows']), layout = project(items, view: s);
      expect(items[1]['processCount'], 3);
      expect(items[1]['reasoningCount'], 1);
      expect(items[1]['processCursor'], items[1]['key']);
      expect(layout.headers.values.single.label, '用时 1 分 18 秒');
      expect(layout.items, [items.first, items.last]);
      expect(rows(pages.last['rows']).map((m) => m['text']), [
        '核对',
        '摘要',
        'flutter test',
      ]);
    },
  );
  test(
    'keeps file changes and the full answer visible with original object identity',
    () {
      final fixture = TurnFixture();
      addTearDown(fixture.events.close);
      final data = fixture.messages;
      data.add({...data.last, 'key': 'a2', 'text': '第二段'});
      final folded = project(data);
      expect(folded.items, [data[0], data[2], data[3], data[4]]);
      expect(folded.items[1], same(fixture.event));
      choices.toggle(folded.headers.values.single);
      expect(project(data).items, data);
      expect(data, hasLength(5));
    },
  );
  test('opening a result is scoped to the exact key, version and binding', () {
    final items = w.messages;
    choices.reveal = const ReadingPosition('process-abc', 'stale', 0);
    expect(project(items).items, hasLength(2));
    choices.reveal = ReadingPosition.at(items[1]);
    expect(project(items).items, hasLength(3));
    final other = Snapshot(w.view!.chat, {
      ...w.view!.wire,
      'meta': {...w.view!.meta, 'cwd': '/another'},
    });
    expect(project(items, view: other).items, hasLength(2));
    choices.toggle(project(items).headers.values.single);
    expect(project(items).items, hasLength(2));
  });
  test(
    'no empty disclosure, inconsistent or negative clock shows no duration',
    () {
      final data = [w.messages.first, w.messages.last];
      expect(project(data).headers.values.single.count, 0);
      expect(
        elapsedLabel([
          {'turnStartedAt': 1000, 'turnCompletedAt': 1001},
        ]),
        '用时不到 1 秒',
      );
      expect(
        elapsedLabel([
          {'turnStartedAt': 1000, 'turnCompletedAt': 3601000},
        ]),
        '用时 1 小时',
      );
      expect(
        elapsedLabel([
          {'turnStartedAt': 1000, 'turnCompletedAt': 999},
        ]),
        isEmpty,
      );
      expect(
        elapsedLabel([
          ...data,
          {'turnCompletedAt': 9352},
        ]),
        isEmpty,
      );
      expect(
        elapsedLabel([
          {'turnStartedAt': '1000', 'turnCompletedAt': 5000},
        ]),
        isEmpty,
      );
    },
  );
  for (final flag in <Json>[
    {'processAlert': 'approval'},

    {'status': 'cancelled'},
    {'status': 'waitingForApproval'},
    {'turnError': 'failure'},
    {'turnCompletionKnown': false},
    {'turnStatus': 'inProgress'},
    {'requestId': 'a'},
    {
      'attachments': [
        {'name': 'x'},
      ],
    },
  ]) {
    test('retain step with $flag', () {
      final data = [
        w.messages.first,
        {...w.messages[1], ...flag},
        w.messages.last,
      ];
      expect(project(data).items, data);
    });
  }
  test(
    'gaps, pending requests, partial answers and split or repeated turns are never folded',
    () {
      final source = w.view!, items = w.messages;
      for (final extra in <Json>[
        {'gaps': true},
        {
          'meta': {
            ...source.meta,
            'requests': [
              {'id': 'p'},
            ],
          },
        },
        {
          'meta': {...source.meta, 'status': 'active'},
        },
      ]) {
        expect(
          project(
            items,
            view: Snapshot(source.chat, {...source.wire, ...extra}),
          ).items,
          items,
        );
      }
      for (final data in [
        items.sublist(1),
        [
          ...items.take(2),
          {...items.last, 'truncated': true},
        ],
        [
          ...items.take(2),
          {...items.last, 'phase': 'commentary'},
        ],
        [
          ...items,
          {'role': 'user', 'key': 'new', 'turnId': 'other'},
          ...items,
        ],
      ]) {
        expect(project(data).items, data);
      }
    },
  );
  test('a mobile submission receipt is not a pending approval', () async {
    final result = await gatewayProjection([
      '-B',
      '-c',
      r'''
import json
from bridge.features.sessions import sync
from bridge.features.sessions.model import normalize_item
from bridge.features.sessions.timeline import Timeline
t = Timeline()
messages = [
    normalize_item(dict(type='userMessage', id='q', clientUserMessageId='mobile-receipt',
                        content=[dict(type='text',text='安装')])),
    normalize_item(dict(type='agentMessage', id='c', phase='commentary', text='正在安装')),
    normalize_item(dict(type='agentMessage', id='a', phase='final_answer', text='已安装')),
]
t.update(dict(id='11111111-1111-4111-8111-111111111111',sequence=1,requests=[],status='idle',
              turns=[dict(id='t',status='completed',messages=messages)]), conversation=True)
print(json.dumps(sync.read(t,'recent',limit=50)))
''',
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final s = Snapshot(w.view!.chat, obj(jsonDecode(result.stdout)));
    final data = rows(s.wire['rows']);
    expect(data.first['requestId'], 'mobile-receipt');
    expect(project(data, view: s).items, [data.first, data.last]);
    for (final status in [
      'accepted',
      'waitingForApproval',
      'pending',
      'cancelled',
    ]) {
      final q = {...data.first, 'status': status};
      final items = [q, ...data.skip(1)];
      expect(
        project(items, view: s).items,
        status == 'accepted' ? [q, data.last] : items,
      );
    }
    final pending = Snapshot(s.chat, {
      ...s.wire,
      'meta': {
        ...s.meta,
        'requests': [
          {'id': 'approval'},
        ],
      },
    });
    expect(project(data, view: pending).items, data);
    expect(data.first['requestId'], 'mobile-receipt');
  });
  test(
    'gateway answers and progress around accepted steering fold together',
    () async {
      final result = await gatewayProjection([
        '-B',
        '-c',
        r'''
import json
from bridge.features.sessions import sync
from bridge.features.sessions.model import normalize_item
from bridge.features.sessions.timeline import Timeline
def user(key, text, steer=False):
    item = dict(type='steeringUserMessage' if steer else 'userMessage', id=key,
                clientUserMessageId='receipt-'+key)
    if steer:
        item['status']='accepted'
    item['input' if steer else 'content']=[dict(type='text', text=text)]
    return normalize_item(item)
def choice(key):
    payload=json.dumps([dict(questionItemId=key,question='选择哪项？',answer='第二项')])
    return user(key, '<send_user_message_question_reply>\n'+payload+'\n</send_user_message_question_reply>',True)
messages=[user('q','修复恢复'),normalize_item(dict(type='agentMessage', id='c',phase='commentary',text='核对中')),
          choice('first'),user('s','也要保留性能',True),choice('second'),
          normalize_item(dict(type='agentMessage',id='a',phase='final_answer',text='已修复'))]
t=Timeline()
t.update(dict(id='11111111-1111-4111-8111-111111111111',sequence=1,requests=[],status='idle',
              turns=[dict(id='t',status='completed',messages=messages)]), conversation=True)
print(json.dumps(sync.read(t,'recent',limit=50)))
''',
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final s = Snapshot(w.view!.chat, obj(jsonDecode(result.stdout)));
      final data = rows(s.wire['rows']);
      expect(data.map((r) => r['kind']), [
        'userMessage',
        'processPage',
        'steeringUserMessage',
        'processPage',
        'agentMessage',
      ]);
      expect(data[2]['requestId'], 'receipt-s');
      expect(data[2]['originalQuestion'], false);
      final folded = project(data, view: s);
      expect(folded.items.map((r) => r['text']), ['修复恢复', '也要保留性能', '已修复']);
      expect(folded.headers.values.single.count, 2);
      choices.toggle(folded.headers.values.single);
      final open = project(data, view: s);
      expect(open.items, data);
      choices.toggle(open.headers.values.single);
      for (final flag in <Json>[
        {'kind': 'userMessage', 'status': null},
        {'status': 'accepted', 'requestId': null},
        {'status': 'pending'},
        {'status': 'waitingForApproval'},
        {'status': 'cancelled'},
        {'status': 'unknown'},
        {'kind': 'approval'},
        {'originalQuestion': null},
        {
          'requests': [
            {'id': 'request'},
          ],
        },
      ]) {
        final items = [...data]..[2] = {...data[2], ...flag};
        expect(
          project(items, view: s).items,
          flag.containsKey('requestId') || flag['kind'] == 'userMessage'
              ? [items.first, items[2], items.last]
              : items,
          reason: '$flag',
        );
      }
    },
  );
  test(
    'a cursor does not fold a missing final body, verified completion does',
    () {
      final data = [
        ...w.messages.take(2),
        {
          ...w.messages.last,
          'truncated': true,
          'detailCursor': w.messages.last['key'],
        },
      ];
      expect(project(data).items, data);
      final projected = choices.project(
        w.view!,
        data,
        collectAnswers(data),
        complete: (row) => row == data.last,
      );
      expect(projected.headers.values.single.count, 1);
      expect(projected.items, [data.first, data.last]);
    },
  );
  test('a failed tool does not invalidate a completed turn', () {
    final data = [
      w.messages.first,
      {...w.messages[1], 'processAlert': 'failed'},
      w.messages.last,
    ];
    expect(project(data).items, [data.first, data.last]);
    expect(processWarning(data[1]), '执行失败');
  });
  Future<void> start(
    WidgetTester t, {
    bool running = false,
    bool pure = false,
    String warning = '',
  }) async {
    t.view.physicalSize = const Size(390, 835);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    io.populate(running: running, pure: pure, warning: warning);
    await w.refresh();
    await w.edit('保留输入');
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets(
    'main folds without reading, turn opens commentary before commands, locate reveals exact result',
    (t) async {
      await start(t);
      expect(io.processReads, 0);
      expect(find.text('检查了请求顺序'), findsNothing);
      await tap(t, find.byKey(const ValueKey('展开思考与执行')));
      expect(find.text('检查了请求顺序'), findsOneWidget);
      expect(find.text('flutter test'), findsNothing);
      await tap(t, find.byTooltip('展开过程预览'));
      expect(find.text('flutter test'), findsOneWidget);
      await tap(t, find.byKey(const ValueKey('收起思考与执行')));
      expect(find.text('检查了请求顺序'), findsNothing);
      expect(w.locate(w.generation, ReadingPosition.at(w.messages[1])), isTrue);
      await t.pumpAndSettle();
      expect(find.text('检查了请求顺序').hitTestable(), findsOneWidget);
      expect(w.draft, '保留输入');
    },
  );
  testWidgets('a saved process offset cannot expand a completed answer', (
    t,
  ) async {
    await w.remember(ReadingPosition.at(w.messages[1], 1200));
    await start(t);
    expect(io.processReads, 0);
    expect(find.byKey(const ValueKey('展开思考与执行')), findsOneWidget);
    expect(find.text(io.public, findRichText: true), findsNothing);
    expect(find.text(io.messages.first['text']).hitTestable(), findsOneWidget);
  });
  testWidgets('completed steering never mounts inline process until opened', (
    t,
  ) async {
    final extra = {
      ...io.messages.first,
      'kind': 'steeringUserMessage',
      'key': 'extra',
      'text': '保留我的补充',
      'originalQuestion': false,
      'requestId': 'receipt',
      'status': 'accepted',
    };
    io.messages.insert(2, extra);
    await w.refresh();
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    expect(io.processReads, 0);
    expect(find.text('保留我的补充'), findsOneWidget);
    await tap(t, find.byKey(const ValueKey('展开思考与执行')));
    expect(find.text('flutter test'), findsNothing);
    await tap(t, find.byTooltip('展开过程预览'));
    expect(find.text('flutter test'), findsOneWidget);
    await tap(t, find.byKey(const ValueKey('收起思考与执行')));
    expect(find.text('flutter test'), findsNothing);
    expect(find.text('保留我的补充'), findsOneWidget);
  });
  testWidgets(
    'live commentary updates, raw command and reasoning require disclosure',
    (t) async {
      await start(t, running: true);
      expect(find.text(io.public, findRichText: true), findsOneWidget);
      expect(find.text('flutter test'), findsNothing);
      expect(find.text('检查请求序号是否递增'), findsNothing);
      expect(find.text('1 条思考摘要'), findsNothing);
      expect(find.text('已运行 1 条命令'), findsOneWidget);
      expect(find.byTooltip('展开过程预览'), findsOneWidget);
      expect(find.byTooltip('完整详情'), findsNothing);
      await w.refresh();
      await t.pumpAndSettle();
      expect(io.processReads, 1);
      io.populate(running: true, stamp: '2');
      io.public = '新的检查进度';
      await w.refresh();
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 650));
      await t.pumpAndSettle();
      expect(find.text(io.public, findRichText: true), findsOneWidget);
      await tap(t, find.text('已运行 1 条命令'));
      expect(find.text('flutter test'), findsOneWidget);
      await tap(t, find.byTooltip('收起过程预览'));
      expect(find.text('flutter test'), findsNothing);
      io.populate(stamp: '3');
      await w.refresh();
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('展开思考与执行')), findsOneWidget);
      expect(w.draft, '保留输入');
    },
  );
  testWidgets('failure marks only the affected compact command', (t) async {
    await start(t, running: true, warning: 'failed');
    expect(find.textContaining('失败'), findsNothing);
    expect(find.byIcon(Icons.more_horiz), findsNothing);
    await tap(t, find.text('已运行 1 条命令'));
    expect(find.text('执行失败'), findsOneWidget);
    final row = find
        .ancestor(of: find.text('flutter test'), matching: find.byType(InkWell))
        .first;
    expect(t.getSize(row).height, inInclusiveRange(35, 42));
    expect(
      find.descendant(of: row, matching: find.byIcon(Icons.chevron_right)),
      findsNothing,
    );
    expect(
      t.getTopLeft(find.byTooltip('收起过程预览')).dx -
          t.getTopRight(find.text('已运行 1 条命令')).dx,
      lessThan(12),
    );
    await tap(t, find.byTooltip('收起过程预览'));
    expect(find.textContaining('失败'), findsNothing);
  });
  testWidgets('command details open in a sheet without inline copy controls', (
    t,
  ) async {
    await start(t);
    await tap(t, find.byKey(const ValueKey('展开思考与执行')));
    await tap(t, find.byTooltip('展开过程预览'));
    expect(find.text('flutter test'), findsOneWidget);
    expect(find.text('全部通过'), findsNothing);
    expect(find.byType(ActivityCopy), findsNothing);
    await tap(t, find.text('flutter test'));
    await t.pumpAndSettle();
    expect(find.text('全部通过'), findsOneWidget);
    expect(find.text('复制命令'), findsNothing);
    expect(find.text('复制输出'), findsNothing);
    expect(find.text('检查请求序号是否递增'), findsOneWidget);
    expect(w.preferences.expandInput, isTrue);
    expect(w.preferences.expandOutput, isTrue);
  });
  for (final text in ['', '已有摘要']) {
    testWidgets('summary has no tool actions even if truncated: $text', (
      t,
    ) async {
      io.summary = {'text': text, 'truncated': true};
      await start(t, pure: true);
      await tap(t, find.byKey(const ValueKey('展开思考与执行')));
      expect(find.text('思考摘要'), findsNothing);
      expect(find.text('复制完整内容'), findsNothing);
      expect(find.text('查看完整步骤'), findsNothing);
      expect(find.text('查看完整执行记录'), findsNothing);
      expect(find.byTooltip('复制完整答复'), findsOneWidget);
      if (text.isNotEmpty) {
        expect(find.text('$text…'), findsOneWidget);
      } else {
        expect(find.byTooltip('收起过程预览'), findsNothing);
        expect(find.byTooltip('展开过程预览'), findsNothing);
      }
      await tap(t, text.isEmpty ? find.byTooltip('完整详情') : find.text('完整详情'));
      expect(find.byTooltip('复制'), findsNothing);
      expect(find.text('复制完整内容'), findsNothing);
      expect(find.text('查看步骤全文'), findsOneWidget);
    });
  }
  testWidgets('pure reasoning reads only after deliberate disclosure', (
    t,
  ) async {
    await start(t, running: true, pure: true);
    expect(io.processReads, 0);
    await tap(t, find.byTooltip('展开过程预览'));
    expect(io.processReads, 1);
    expect(find.text('检查请求序号是否递增'), findsOneWidget);
  });
  testWidgets('approval alert and manual retry remain visible at large font', (
    t,
  ) async {
    t.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await start(t, warning: 'approval');
    expect(find.text('审批记录'), findsOneWidget);
    io.bad = true;
    await tap(t, find.byTooltip('展开过程预览'));
    expect(find.text(io.public, findRichText: true), findsNothing);
    io.bad = false;
    await tap(t, find.text('重新读取过程'));
    expect(find.text('flutter test'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'scroll away retires a pending read and returning fetches fresh progress',
    (t) async {
      io.populate(running: true);
      await w.refresh();
      final gate = io.processGate = Completer<void>();
      final sc = ScrollController();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              controller: sc,
              child: Column(
                children: [
                  const SizedBox(height: 900),
                  InlineProcess(
                    Reading(w, w.messages[1]),
                    () {},
                    turnOpen: false,
                  ),
                  const SizedBox(height: 900),
                ],
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(io.processReads, 0);
      sc.jumpTo(720);
      await t.pumpAndSettle();
      expect(io.processReads, 1);
      sc.jumpTo(0);
      await t.pumpAndSettle();
      gate.complete();
      await t.pumpAndSettle();
      expect(find.text(io.public, findRichText: true), findsNothing);
      io.public = '回到可见区域';
      sc.jumpTo(720);
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 650));
      await t.pumpAndSettle();
      expect(io.processReads, 2);
      expect(
        find.text(io.public, findRichText: true).hitTestable(),
        findsOneWidget,
      );
      await t.pumpWidget(const SizedBox.shrink());
      sc.dispose();
    },
  );
  testWidgets(
    'manual disclosure coalesces rapid version changes during a slow read',
    (t) async {
      final gate = io.processGate = Completer<void>();
      await start(t, running: true);
      await t.tap(find.byTooltip('展开过程预览'));
      for (final v in ['2', '3', '4']) {
        io.populate(running: true, stamp: v);
        io.public = '第$v次进展';
        await w.refresh();
        await t.pump();
        await t.pump(const Duration(milliseconds: 650));
        expect(io.processReads, 1);
      }
      gate.complete();
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 650));
      await t.pumpAndSettle();
      expect(io.processReads, 2);
      expect(find.text('第4次进展', findRichText: true), findsOneWidget);
      expect(find.text('第3次进展', findRichText: true), findsNothing);
    },
  );
  for (final action in ['collapse', 'navigation', 'background', 'completion']) {
    testWidgets('pending preview dropped on $action', (t) async {
      final gate = io.processGate = Completer<void>();
      await start(t, running: true);
      expect(io.processReads, 1);
      if (action == 'collapse') {
        await t.tap(find.byTooltip('展开过程预览'));
        await t.pump();
        await t.tap(find.byTooltip('收起过程预览'));
      }
      if (action == 'navigation') {
        io.populate();
        await w.open(w.chats[1]);
        expect(w.selected?.id, second);
      }
      if (action == 'background') await w.disconnect(pause: true);
      if (action == 'completion') {
        io.populate(stamp: '4');
        await w.refresh();
      }
      await t.pump();
      gate.complete();
      await t.pumpAndSettle();
      expect(find.text(io.public, findRichText: true), findsNothing);
      expect(find.text('flutter test'), findsNothing);
      if (action == 'navigation') {
        expect(w.selected?.id, second);
        await w.disconnect(pause: true);
      }
    });
  }
  testWidgets(
    'read-only window has its own disclosure without changing original bookmark',
    (t) async {
      final reader = WindowReader(w, w.chats[1]);
      final mark = ReadingPosition.at(w.messages.first);
      await w.remember(mark);
      await t.pumpWidget(MaterialApp(home: SessionWindow(reader, () {})));
      await t.pumpAndSettle();
      await tap(t, find.byKey(const ValueKey('展开思考与执行')));
      expect(find.text('flutter test'), findsNothing);
      await tap(t, find.byTooltip('展开过程预览'));
      expect(find.text('flutter test'), findsOneWidget);
      expect(
        io.calls.where((p) => p.contains('mode=process')).single,
        contains(second),
      );
      expect(w.location, same(mark));
      expect(w.selected?.id, first);
    },
  );
  testWidgets('side history restores a collapsed step without opening it', (
    t,
  ) async {
    final transport = SideReplyFixture();
    final work = Workbench(transport);
    addTearDown(() async {
      work.dispose();
      await transport.events.close();
      await transport.ledger.events.close();
    });
    await work.connect(machine);
    final space = SideSpace(work);
    final dir = await space.directory();
    final reader = SideReader(space, dir.find(SideFixture.saved)!);
    await reader.refresh();
    final index = reader.messages.indexWhere(isProcess);
    expect(index, greaterThan(0));
    final saved = SidePosition.at(reader, reader.messages, index, 990);
    await t.pumpWidget(
      MaterialApp(home: SideConversation(reader, initialPosition: saved)),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('展开思考与执行')).hitTestable(), findsOneWidget);
    expect(find.text('检查了缓存实现和读写路径'), findsNothing);
    expect(transport.writes, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
    await work.disconnect();
  });
  testWidgets('side disclosure and search stay on the original child', (
    t,
  ) async {
    final transport = SideReplyFixture();
    final work = Workbench(transport);
    await work.connect(machine);
    await work.edit('主聊草稿');
    final space = SideSpace(work);
    final dir = await space.directory();
    final reader = SideReader(space, dir.find(SideFixture.saved)!);
    await t.pumpWidget(MaterialApp(home: SideConversation(reader)));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('展开思考与执行')), findsOneWidget);
    await tap(t, find.text('侧聊操作'));
    await tap(t, find.text('搜索侧聊内容'));
    await t.enterText(find.byType(TextField), '检查了缓存');
    await t.pumpAndSettle();
    await tap(t, find.text('执行记录'));
    expect(find.text('检查了缓存实现和读写路径'), findsOneWidget);
    expect(work.draft, '主聊草稿');
    expect(transport.writes, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
    work.dispose();
    await transport.events.close();
    await transport.ledger.events.close();
  });
}
