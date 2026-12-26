import 'package:code_assistant/agent_notice.dart';
import 'package:code_assistant/answers.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/turn_folding.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

const child = '33333333-3333-4333-8333-333333333333';
const other = '44444444-4444-4444-8444-444444444444';

Json event(
  String key,
  String state, {
  String id = child,
  String? version,
  bool observed = false,
}) => {
  'key': key,
  'detailCursor': key,
  if (!observed && state == 'completed') 'title': '子智能体已完成',
  'version': version ?? '$key-$state',
  'turnId': 'turn',
  'turnStatus': 'completed',
  'role': 'activity',
  'kind': observed ? 'collabAgentToolCall' : 'subAgentActivity',
  'status': 'completed',
  'text': '',
  'agentEvent': {
    'event': observed ? 'observed' : state,
    'agents': [
      {'id': id, 'name': '/team/Review', if (observed) 'status': state},
    ],
  },
};

void main() {
  final anchor = <String, dynamic>{
    'key': 'question',
    'role': 'user',
    'turnId': 'turn',
    'turnStatus': 'completed',
    'originalQuestion': true,
    'text': 'question',
  };
  final reply = <String, dynamic>{
    'key': 'reply',
    'role': 'assistant',
    'turnId': 'turn',
    'turnStatus': 'completed',
    'phase': 'final_answer',
    'text': 'answer',
  };
  final done = event('done', 'completed');
  late AgentNoticeTracker tracker;
  setUp(() => tracker = AgentNoticeTracker());
  List<AgentNotice> accept(List<Json> rows) =>
      tracker.accept('owner', first, rows);
  test(
    'sendInput requires verified receiver and successful operation, no duplicate status',
    () {
      Json sent(
        String key, {
        String state = 'running',
        String status = 'completed',
        String tool = 'sendInput',
      }) => {
        ...event(key, state, observed: true),
        'status': status,
        'toolName': tool,
        'truncated': true,
        'version': status,
      };
      final calls = <Json>[anchor];
      expect(accept(calls), isEmpty);
      calls.addAll([
        sent('a', tool: 'wait'),
        sent('b', status: 'failed'),
        sent('c', state: 'unknown'),
        sent('d', status: 'inProgress'),
      ]);
      expect(accept(calls), isEmpty);
      calls.last = sent('d');
      expect(accept(calls).single.state, 'interacted');
      expect(visibleAgentRows(calls), calls);
      calls.last = {...sent('d'), 'version': 'rewrite'};
      expect(accept(calls), isEmpty);
      calls.addAll([
        sent('e', tool: 'send_input'),
        event('marker', 'interacted'),
      ]);
      expect(accept(calls).single.state, 'interacted');
      expect(accept(calls), isEmpty);
      calls.add(sent('finish', state: 'completed'));
      expect(accept(calls).single.state, 'completed');
      tracker.reset();
      expect(accept(calls), isEmpty);
    },
  );
  test(
    'initial page, recovery, changed identities and disjoint windows only seed',
    () {
      expect(accept([anchor, done]), isEmpty);
      expect(accept([done, event('again', 'completed')]), isEmpty);
      tracker.reset();
      expect(accept([anchor, done]), isEmpty);
      expect(
        tracker.accept('other', second, [
          anchor,
          done,
          event('new', 'completed', id: other),
        ]),
        isEmpty,
      );
      expect(accept([done]), isEmpty);
      expect(accept([event('disjoint', 'completed', id: other)]), isEmpty);
      expect(accept([anchor, anchor, done]), isEmpty);
      expect(accept([anchor, done]), isEmpty);
    },
  );
  test(
    'receiver versions, historical prefixes and new generations stay distinct',
    () {
      final running = event('call', 'running', observed: true);
      final updated = event('call', 'completed', observed: true);
      expect(accept([anchor]), isEmpty);
      expect(accept([anchor, running]), isEmpty);
      final batch = accept([anchor, updated]);
      expect(batch.single.name, 'Review');
      expect(batch.single.version, 'call:call-completed');
      expect(batch.single.failed, isFalse);
      expect(accept([anchor, updated, done]), isEmpty);
      expect(accept([running, done]), isEmpty);
      expect(accept([updated, done]), isEmpty);
      final earlier = event('earlier', 'started');
      expect(
        accept([earlier, updated, done, event('dup', 'completed')]),
        isEmpty,
      );
      expect(accept([done, earlier, updated]), isEmpty); // reordered
      tracker.reset();
      expect(accept([anchor, done]), isEmpty);
      final again = event('start2', 'started');
      expect(accept([anchor, done, again]).single.state, 'started');
      expect(
        accept([
          anchor,
          {...done, 'version': 'rewrite'},
          again,
        ]),
        isEmpty,
      );
      expect(accept([again, event('done2', 'completed')]).single.id, child);
    },
  );
  test(
    'same names keep distinct ids, tool completion, shutdown and interruption are not successes',
    () {
      final mixed = event('mixed', 'completed', observed: true);
      (mixed['agentEvent']['agents'] as List).add({
        'id': other,
        'name': 'Review',
        'status': 'errored',
      });
      expect(accept([anchor]), isEmpty);
      final batch = accept([anchor, mixed]);
      expect(batch.map((it) => it.id), [child, other]);
      expect(batch.map((it) => it.failed), [false, true]);
      expect(accept([anchor, mixed]), isEmpty);
      expect(pureAgentNotice(mixed), isFalse);
      for (final state in [
        'interrupted',
        'shutdown',
        'unknown',
        'pendingInit',
        'running',
      ]) {
        tracker.reset();
        accept([anchor]);
        expect(
          accept([
            anchor,
            event('status', state, observed: state != 'interrupted'),
          ]),
          state == 'interrupted' || state == 'shutdown'
              ? predicate<List<AgentNotice>>(
                  (batch) => batch.single.state == 'interrupted',
                )
              : isEmpty,
        );
      }
    },
  );
  test(
    'all dedicated lifecycle transitions are transient, even across rolling windows',
    () {
      final wire = [anchor];
      expect(accept(wire), isEmpty);
      for (final row in [
        ('started', '已启动子智能体', 'inProgress'),
        ('interacted', '与子智能体协作', 'completed'),
        ('interrupted', '子智能体已停止', 'interrupted'),
        ('started', '已启动子智能体', 'completed'),
        ('completed', '子智能体已完成', 'completed'),
      ]) {
        final notice = {
          ...event('n${wire.length}', row.$1),
          'status': row.$3,
          'title': row.$2,
        };
        wire.add(notice);
        final batch = accept(wire);
        expect(batch.single.state, row.$1);
        expect(agentNoticeLabel(batch), row.$2);
        expect(accept(wire), isEmpty);
        expect(visibleAgentRows(wire), [anchor]);
        expect(
          visibleAgentRows([
            ...wire,
            {...notice, 'role': 'user', 'text': row.$2},
          ]).last['text'],
          row.$2,
        );
        expect(
          visibleAgentRows([
            ...wire,
            {...notice, 'output': 'details'},
          ]).last['output'],
          'details',
        );
        expect(
          visibleAgentRows([
            {...notice, 'status': 'failed'},
          ]),
          isNotEmpty,
        );
        final reduced = {
          for (final k in ['key', 'version', 'kind', 'title', 'text', 'role'])
            k: notice[k],
          'agentNotice': true,
        };
        expect(visibleAgentRows([reduced], saved: true), isEmpty);
      }
      expect(
        accept([wire.last, event('duplicate', 'completed', observed: true)]),
        isEmpty,
      );
    },
  );
  test(
    'spawn observation and dedicated start share a single capsule and retain the tool',
    () {
      final tool = {
        ...event('spawn', 'pendingInit', observed: true),
        'toolName': 'spawnAgent',
      };
      final started = event('same', 'started');
      accept([anchor]);
      expect(accept([anchor, tool, started]).single.state, 'started');
      expect(
        accept([
          tool,
          started,
          {...started, 'version': 'rename'}..['key'] = 'renamed',
        ]),
        isEmpty,
      );
      expect(visibleAgentRows([tool, started]), [tool]);
      expect(
        agentNoticeLabel(const [
          AgentNotice('a', 'one', 's', 'started'),
          AgentNotice('b', 'two', 'c', 'completed'),
        ]),
        '2 个子智能体有更新',
      );
    },
  );
  test(
    'only dedicated status rows leave presentation, final answer and original keys survive',
    () {
      final original = [anchor, reply, done];
      expect(visibleAgentRows(original), [anchor, reply]);
      expect(TurnLayout.local(original).items, [anchor, reply]);
      expect(original.last, same(done));
      expect(collectAnswers(original)['reply']!.parts, [reply]);
      for (final row in [
        event('x', 'completed', id: 'broken'),
        event('x', 'completed', observed: true),
        {...done, 'role': 'assistant'},
        {...done, 'text': 'normal command'},
        {...done, 'title': '实际任务记录'},
        {...done, 'input': '用户输入'},
        {...done, 'detailCursor': 'another'},
        {...done, 'processCursor': 'another'},
        {...done, 'activityType': 'command'},
        {...done, 'status': 'running'},
        {...done, 'phase': 'final_answer', 'role': 'assistant'},
        {...done, 'text': '子智能体已完成'},
        {...done, 'textRef': 'body'},
        {...done, 'output': 'not a notice'},
        {...done, 'truncated': true},
        {...done, 'status': 'failed'},
        {...done, 'turnError': true},
        {...done, 'requestId': 'request'},
        {...done, 'interaction': 'question'},
        {
          ...done,
          'attachments': [
            {'name': 'file'},
          ],
        },
      ]) {
        expect(pureAgentNotice(row), isFalse, reason: row.toString());
      }
      accept([anchor]);
      expect(
        accept([
          anchor,
          {...event('failed', 'completed'), 'status': 'failed'},
          {...event('running', 'completed'), 'status': 'running'},
          event('invalid', 'completed', id: 'bad'),
          event('self', 'completed', id: first),
        ]),
        isEmpty,
      );
    },
  );
  test(
    'accepted pages publish once, keep raw cursors, and rebase while suspended without extra requests',
    () async {
      final io = Fixture(), w = Workbench(io);
      final delivered = <List<AgentNotice>>[];
      w.agentNotices.addListener(() => delivered.add(w.agentNotices.value));
      try {
        io.messages
          ..clear()
          ..addAll([anchor, reply]);
        await w.connect(machine);
        expect(w.view, isNotNull);
        expect(delivered, isEmpty);
        io.messages.add(done);
        final calls = io.calls.length;
        await w.refresh(directory: false);
        expect(io.calls.length, calls + 1);
        expect(delivered.single.single.id, child);
        expect(w.messages.last['key'], 'done');
        expect(
          TurnChoices()
              .project(w.view!, w.messages, w.answers)
              .items
              .map((it) => it['key']),
          ['question', 'reply'],
        );
        expect(w.answers['reply']!.parts.single['text'], 'answer');
        await w.refresh(directory: false);
        expect(delivered.length, 1);
        await w.disconnect(pause: true, keepReading: true);
        expect(delivered.last, isEmpty);
        io.messages.add(event('background', 'completed', id: other));
        await w.connect(machine, resuming: true);
        expect(delivered.expand((batch) => batch).length, 1);
        expect(io.writes, isEmpty);
      } finally {
        w.dispose();
        await io.events.close();
      }
    },
  );
}
