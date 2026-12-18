import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/recent_delta.dart';
import 'package:code_assistant/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

// Load only the baseline timeline and query parser, never the gateway service.
void main() {
  test(
    'baseline sync projection and query parser round trip a real conditional page',
    () async {
      final result = await Process.run('python3', [
        '-B',
        '-c',
        r'''
import json
from bridge.features.sessions import sync
from bridge.features.sessions.timeline import Timeline
turns=[dict(id='demo'+str(i),status='completed',messages=[
    dict(id='q'+str(i),role='user',kind='userMessage',text='问题'),
    dict(id='tool'+str(i),role='activity',kind='commandExecution',text='command'),
    dict(id='a'+str(i),role='assistant',kind='agentMessage',text='答复')]) for i in range(20)]
t=Timeline()
def update(seq):
    t.update(dict(sequence=seq,turns=turns,id='11111111-1111-4111-8111-111111111111',
                  draftAccountIdentity='a'*64),conversation=True)
turns[-1]['status']='inProgress'
update(1)
p=sync.page(t,'recent',limit=50)
mode,opts=sync.parse_query({'mode':['recent'],'limit':['50'],
    'known':[row['key']+':'+row['version'] for row in p['rows']]})
turns[-1]['messages'][-1]['text']='更新的答复'
turns[-1]['status']='completed'
update(2)
print(json.dumps([p,sync.page(t,mode,**opts),sync.page(t,'recent',limit=50)]))
''',
      ], workingDirectory: '../..');
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final pages = rows(jsonDecode(result.stdout));
      final chat = Chat(Entry('codex', 'Codex', true), {'id': first});
      final plan = RecentDelta.prepare(chat, Snapshot(chat, pages.first))!;
      final next = plan.merge(chat, pages[1])!;
      expect(pages[1]['unchanged'], isNotEmpty);
      expect(pages[1]['rows'], isNotEmpty);
      final records = rows(next.wire['rows']);
      expect(records, hasLength(30));
      for (final (i, row) in records.indexed) {
        final original = obj(pages.last['rows'][i]);
        expect(
          {...row}
            ..removeWhere((k, v) => v == null && !original.containsKey(k)),
          original,
        );
      }
      expect(records.last['text'], '更新的答复');
      expect(records.last['turnStatus'], 'completed');
    },
  );
}
