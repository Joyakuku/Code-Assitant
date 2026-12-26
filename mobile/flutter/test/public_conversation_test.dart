import 'dart:convert';
import 'package:code_assistant/answers.dart';
import 'package:code_assistant/chat_timeline.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/turn_folding.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

class _Projection extends Fixture {
  Object? capability = 1;
  bool acknowledge = true;
  final sync = <Uri>[];
  @override
  Future<Json> request(String path, [Json? body]) async {
    final value = await super.request(path, body);
    if (path == '/api/auth') return {...value, 'sessionProse': capability};
    if (path.contains('/sync?')) {
      final uri = Uri.parse(path);
      sync.add(uri);
      if (uri.queryParameters['prose'] == '1' && acknowledge) {
        return {...value, 'separateProse': 1};
      }
    }
    return value;
  }
}

void main() {
  test(
    'the verified local reader uses a consistent index for prose and ordered process pages only',
    () async {
      final io = _Projection(), work = Workbench(io);
      addTearDown(() async {
        work.dispose();
        await io.events.close();
      });
      await work.connect(machine);
      final chat = work.view!.chat, api = work.api;
      expect(io.sync.last.queryParameters['prose'], '1');
      for (final mode in ['older', 'range', 'process', 'recent']) {
        await api.page(chat, 'mode=$mode');
        expect(io.sync.last.queryParametersAll['prose'], ['1']);
      }
      for (final query in [
        'mode=watch',
        'mode=body',
        'mode=recent&deliveryId=123',
      ]) {
        await api.page(chat, query);
        expect(io.sync.last.queryParameters['prose'], isNull);
      }
      expect(
        api.separateProse(
          Chat(Entry('codex:${'b' * 32}', 'remote', false), chat.row),
        ),
        isFalse,
      );
      expect(
        api.separateProse(Chat(Entry('deepseek', 'other', false), chat.row)),
        isFalse,
      );
      io.acknowledge = false;
      await expectLater(api.page(chat, 'mode=recent'), throwsStateError);
      for (final old in [null, 0, '1', true]) {
        io.capability = old;
        await api.authenticate();
        await api.page(chat, 'mode=recent');
        expect(io.sync.last.queryParameters.containsKey('prose'), isFalse);
      }
      expect(io.writes, isEmpty);
    },
  );
  test(
    'two interruptions and the public assistant replies stay ordered when commands fold',
    () async {
      final io = Fixture(), work = Workbench(io);
      addTearDown(() async {
        work.dispose();
        await io.events.close();
      });
      await work.connect(machine);
      final result = await gatewayProjection([
        '-B',
        '-c',
        r'''
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions.sync import read
import json
def row(key, kind, text, **fields):
    return dict(id=key,kind=kind,text=text,**fields)
messages=[
    row('q','userMessage','检查',role='user'),
    row('a','agentMessage','正在核对',phase='commentary',role='assistant'),
    row('c','commandExecution','真实命令体',role='activity',status='completed'),
    row('s','steeringUserMessage','保留界面',role='user',status='accepted'),
    row('b','agentMessage','现有入口保留',phase='commentary',role='assistant'),
    row('t','steeringUserMessage','也检查速度',role='user',status='accepted'),
    row('z','agentMessage','已核对',phase='final_answer',role='assistant')]
t=Timeline()
t.update(dict(id='11111111-1111-4111-8111-111111111111',sequence=1,requests=[],status='idle',
    turns=[dict(id='turn',status='completed',startedAt=1000,completedAt=79000,messages=messages)]),conversation=True)
print(json.dumps(read(t,'recent',limit=50,prose=True)))
''',
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final view = Snapshot(work.view!.chat, obj(jsonDecode(result.stdout)));
      final data = rows(view.wire['rows']);
      final choices = TurnChoices();
      TurnLayout render() => choices.project(view, data, collectAnswers(data));
      final compact = render();
      expect(compact.items.map((r) => r['text']), [
        '检查',
        '正在核对',
        '保留界面',
        '现有入口保留',
        '也检查速度',
        '已核对',
      ]);
      expect(compact.headers.values.single.count, 1);
      final summary = data[2];
      expect(summary['kind'], 'processPage');
      // Separate prose predates aggregate counts in the mobile branch.
      expect(publicProcessLabel({...summary, 'processStats': null}), isEmpty);
      expect(
        publicProcessLabel({
          ...summary,
          'processStats': {'commands': 1},
        }),
        '已运行 1 条命令',
      );
      expect(
        publicProcessLabel({
          ...summary,
          'processStats': {'commands': 2},
        }),
        isEmpty,
      );
      expect(jsonEncode(data), isNot(contains('真实命令体')));
      choices.toggle(compact.headers.values.single);
      expect(render().items, data);
      expect(collectAnswers(data).values.single.parts, [data.last]);
    },
  );
}
