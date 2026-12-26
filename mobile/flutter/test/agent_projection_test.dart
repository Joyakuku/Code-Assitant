import 'dart:convert';

import 'package:code_assistant/agent_notice.dart';
import 'package:code_assistant/answers.dart';
import 'package:code_assistant/chat_timeline.dart';
import 'package:code_assistant/details.dart';
import 'package:code_assistant/inline_process.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/turn_folding.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'archive_fixture.dart';
import 'fixture.dart';
import 'process_fixture.dart';

const _title = '子智能体已完成';

void main() {
  late Json done, user, reply;
  setUpAll(() async {
    final result = await gatewayProjection([
      '-B',
      '-c',
      r'''
from bridge.features.sessions.model import normalize_item
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions import sync
import json
rows=[dict(type='userMessage', id='u', content=[dict(type='text',text='子智能体已完成')]),
      dict(type='commandExecution',id='cmd', command='echo PASS', aggregatedOutput='PASS', status='completed'),
      dict(type='subAgentActivity', id='a',kind='completed',agentThreadId='33333333-3333-4333-8333-333333333333',agentPath='/team/demo'),
      dict(type='agentMessage', id='r', phase='final_answer',text='子智能体已完成'),
      dict(type='collabAgentToolCall',id='collab', tool='wait',status='completed', receiverThreadIds=['33333333-3333-4333-8333-333333333333'], agentsStates={'33333333-3333-4333-8333-333333333333':{'agentNickname':'demo','status':'completed'}})]
t=Timeline()
messages=[normalize_item(x, include_body=False) for x in rows]
t.update(dict(id='11111111-1111-4111-8111-111111111111',sequence=1,requests=[],status='idle',turns=[dict(id='t',status='completed',messages=messages)]),conversation=True)
wire=sync.read(t,'recent',limit=50)
print(json.dumps(wire['rows']))
''',
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final wire = rows(jsonDecode(result.stdout));
    user = wire.first;
    done = wire.singleWhere((row) => row['kind'] == 'subAgentActivity');
    reply = wire.singleWhere((row) => row['role'] == 'assistant');
    expect(wire.last['kind'], 'collabAgentToolCall');
    expect(pureAgentNotice(wire.last), isFalse);
  });

  test(
    'gateway self cursor is ordinary metadata, original question and answer survive',
    () {
      expect(done['title'], _title);
      expect(done['text'], '');
      expect(done['detailCursor'], done['key']);
      expect(pureAgentNotice(done), isTrue);
      expect(pureAgentNotice({...done, 'detailCursor': 'foreign'}), isFalse);
      expect(pureAgentNotice({...done, 'status': 'failed'}), isFalse);
      expect(pureAgentNotice({...done, 'text': _title}), isFalse);
      expect(pureAgentNotice({...done, 'role': 'user'}), isFalse);
      final raw = [user, reply, done];
      final original = jsonEncode(raw);
      expect(visibleAgentRows(raw), [user, reply]);
      expect(TurnLayout.local(raw).items, [user, reply]);
      expect(collectAnswers(raw)[reply['key']]!.parts.single, same(reply));
      expect([user['text'], reply['text']], [_title, _title]);
      expect(jsonEncode(raw), original);
      final tracker = AgentNoticeTracker();
      expect(tracker.accept('owner', first, [user]), isEmpty);
      expect(tracker.accept('owner', first, [user, done]).single.name, 'demo');
      expect(tracker.accept('owner', first, raw), isEmpty);
    },
  );

  test(
    'only a reduced local copy may use its marker or a proven legacy step',
    () {
      final old = <String, dynamic>{
        for (final key in ['key', 'version', 'role', 'kind', 'title', 'text'])
          key: done[key],
      };
      expect(savedAgentNotice(old), isFalse);
      expect(savedAgentNotice({...old, 'status': 'completed'}), isTrue);
      expect(savedAgentNotice({...old, 'status': 'failed'}), isFalse);
      final local = {...old, 'completionNotice': true};
      expect(visibleAgentRows([local]), [local]);
      expect(visibleAgentRows([local], saved: true), isEmpty);
      final shell = <String, dynamic>{
        'kind': 'processPage',
        'role': 'activity',
        'steps': [local],
      };
      expect(visibleAgentRows([shell], saved: true), isEmpty);
      expect(
        savedAgentRowHidden({...shell, 'processAlert': 'failed'}),
        isFalse,
      );
      expect(savedAgentNotice({...local, 'text': 'reply'}), isFalse);
      expect(savedAgentNotice({...local, 'role': 'assistant'}), isFalse);
      expect(savedAgentNotice({...local, 'status': 'failed'}), isFalse);
      expect(
        savedAgentNotice({
          ...local,
          'completionNotice': false,
          'status': 'completed',
        }),
        isFalse,
      );
    },
  );

  testWidgets(
    'project only after reading raw steps and preserve command source order and failure',
    (t) async {
      final io = ProcessFixture()..split = false;
      final work = Workbench(io);
      addTearDown(() async {
        work.dispose();
        await io.events.close();
      });
      final cmd = {
        ...io.command,
        'text': 'flutter test',
        'truncated': false,
        'status': 'completed',
      };
      final hidden = {...done, 'turnId': 't1'};
      final failed = {
        ...cmd,
        'key': 'other',
        'detailCursor': 'other',
        'text': 'failed check',
        'status': 'failed',
      };
      final steps = [cmd, hidden, failed];
      io.extra = {'rows': steps};
      io.messages[1]['processCount'] = steps.length;
      await work.connect(machine);
      final reading = Reading(work, work.messages[1]);
      final raw = await collectProcess(reading, [], () => true);
      expect(raw, steps);
      expect(TimelineSegment.split(raw).single.items, [cmd, failed]);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [InlineProcess(reading, () {}, turnOpen: false)],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('展开过程预览'));
      await t.pumpAndSettle();
      expect(find.text('已运行 2 条命令'), findsOneWidget);
      expect(find.text('执行失败'), findsOneWidget);
      expect(find.text(_title), findsNothing);
      expect(find.text('flutter test'), findsOneWidget);
      await t.pumpWidget(MaterialApp(home: DetailPage(reading, reading.root)));
      await t.pumpAndSettle();
      expect(find.text(_title), findsNothing);
      expect(find.text('运行测试'), findsNWidgets(2));
      expect(raw[1]['key'], done['key']);
      await t.pumpWidget(const SizedBox());
      await work.disconnect();
      expect(io.writes, isEmpty);
    },
  );

  testWidgets(
    'a verified process made solely of notices leaves no empty disclosure',
    (t) async {
      final io = ProcessFixture()..split = false;
      final work = Workbench(io);
      addTearDown(() async {
        work.dispose();
        await io.events.close();
      });
      io.extra = {
        'rows': [
          {...done, 'turnId': 't1'},
        ],
      };
      io.messages[1]['processCount'] = 1;
      await work.connect(machine);
      final reading = Reading(work, work.messages[1]);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [InlineProcess(reading, () {}, turnOpen: false)],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('展开过程预览'));
      await t.pumpAndSettle();
      expect(io.reads, 1);
      expect(find.text(_title), findsNothing);
      expect(find.text('工具活动'), findsNothing);
      expect(find.byTooltip('完整详情'), findsNothing);
      expect(find.byTooltip('展开过程预览'), findsNothing);
      expect(find.byTooltip('收起过程预览'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await work.disconnect();
    },
  );

  testWidgets(
    'offline overlapping append and expanded steps keep markers but no child ids',
    (t) async {
      final io = ArchiveFixture();
      final work = Workbench(io);
      addTearDown(() async {
        work.dispose();
        await io.events.close();
      });
      await work.connect(machine);
      final host = work.host, snapshot = work.view!;
      final shelf = (await work.library.shelf(host, scope: work.scope))!;
      final group = <String, dynamic>{
        'role': 'activity',
        'key': 'process-abc',
        'kind': 'processPage',
        'title': '执行过程',
        'processCount': 2,
      };
      final hidden = {
        ...done,
        'key': 'inner',
        'id': 'inner',
        'detailCursor': 'inner',
      };
      final cmd = <String, dynamic>{
        'key': 'cmd',
        'role': 'activity',
        'kind': 'commandExecution',
        'title': '运行检查',
        'text': 'echo ok',
      };
      final original = [
        {...user, 'text': '保留提问'},
        group,
        done,
      ];
      await shelf.store(
        snapshot,
        original,
        scope: work.scope,
        earlier: false,
        current: () => true,
        processes: {
          'process-abc': [hidden, cmd],
        },
      );
      final firstSave = (await shelf.list()).single;
      expect(
        await shelf.append(
          snapshot,
          [
            ...original,
            {...reply, 'text': '保留答复'},
          ],
          firstSave,
          scope: work.scope,
          current: () => true,
        ),
        isTrue,
      );
      final entry = (await shelf.list()).single;
      final saved = await shelf.read(entry);
      expect(saved.messages.length, 4);
      expect(saved.readerRows.length, 6);
      expect(
        saved.readerRows.where((r) => r['agentNotice'] == true),
        hasLength(2),
      );
      expect(jsonEncode(saved.messages), isNot(contains('agentEvent')));
      expect(jsonEncode(saved.messages), isNot(contains('/team/demo')));
      expect(
        jsonEncode(saved.messages),
        isNot(contains('33333333-3333-4333-8333-333333333333')),
      );
      await work.disconnect();
      io.calls.clear();
      await t.pumpWidget(
        MaterialApp(home: OfflinePage(work, host, null, work.connection)),
      );
      await t.pumpAndSettle();
      await t.tap(find.text(entry.title));
      await t.pumpAndSettle();
      expect(find.text(_title), findsNothing);
      await t.tap(find.text('执行过程 · 1 条'));
      await t.pumpAndSettle();
      expect(find.text(_title), findsNothing);
      expect(find.text('命令与输出'), findsOneWidget);
      expect(io.calls, isEmpty);
      expect(io.writes, isEmpty);
    },
  );
}
