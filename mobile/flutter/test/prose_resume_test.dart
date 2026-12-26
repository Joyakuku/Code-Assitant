import 'dart:convert';

import 'package:code_assistant/chat_timeline.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/turn_folding.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixture.dart';
import 'resume_latency_test.dart' show ResumeFixture;

// Only the directory and authority are synthetic. Projection, cursors, row
// versions and 20-step pagination come from the gateway's actual timeline.
Future<Json> _projections() async {
  final result = await gatewayProjection([
    '-B',
    '-c',
    r'''
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions.sync import read
import json

def msg(i, kind, role, text, **kw):
    return dict(id=str(i), kind=kind, role=role, text=text, **kw)

def project(history):
    chat=[msg('q', 'userMessage', 'user', '先检查正文')]
    for i in range(4):
        chat.append(msg('c'+str(i), 'agentMessage', 'assistant', '第%d段进展'%i, phase='commentary'))
        if i==1:
            for k in range(23):
                chat.append(msg('a'+str(k), 'commandExecution', 'activity', '检查%d'%k, status='completed'))
        chat.append(msg('s'+str(i), 'steeringUserMessage', 'user', '第%d次追问'%i, status='accepted'))
    chat.append(msg('z','agentMessage','assistant','已核对',phase='final_answer'))
    turns=[dict(id='root',status='completed',messages=chat)]
    if history:
        for i in range(11):
            turns.append(dict(id='t'+str(i),status='completed',messages=[
                msg('u'+str(i),'userMessage','user','下一个问题'),
                msg('r'+str(i),'agentMessage','assistant','下一轮答复',phase='final_answer')]))
    t=Timeline()
    t.update(dict(id='11111111-1111-4111-8111-111111111111',sequence=1,requests=[],status='idle',turns=turns),conversation=True)
    out={}
    for prose, name in [(False, 'mixed'), (True,'public')]:
        recent=read(t, 'recent', limit=50, prose=prose)
        out[name]=recent
        first=recent
        if history:
            first=read(t, 'older', before=recent['before'],limit=50,prose=prose)
            out[name+'Older']=first
        if prose:
            root=next(r for r in first['rows'] if r.get('kind')=='processPage')
            a=read(t,'process',key=root['key'],limit=20,prose=True)
            out['steps']=[a,read(t,'process',key=root['key'],limit=20,after=a['next'],prose=True)]
    return out
print(json.dumps([project(False), project(True)]))
''',
  ]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
  final cases = jsonDecode(result.stdout) as List;
  return {'recent': cases.first, 'history': cases.last};
}

class _Reader extends ResumeFixture {
  _Reader(this.projections) {
    fast = true;
  }
  final Json projections;
  final reads = <Uri>[];
  bool prose = true;
  bool revoke = false;
  bool damagedDelta = false;
  int resumes = 0;

  Json _page(Json meta, String name, List known, {bool observe = false}) {
    final data = obj(projections[name]);
    final source = rows(data['rows']);
    final same = [
      for (final row in source)
        if (known.contains("${row['key']}:${row['version']}")) row['key'],
    ];
    return {
      ...data,
      'meta': {
        ...meta,
        if (revoke && resumes > 0 && name == 'public')
          'draftAccountIdentity': 'e' * 64,
      },
      'rows': source.where((r) => !same.contains(r['key'])).toList(),
      'unchanged': [
        ...same,
        if (damagedDelta && name == 'public' && known.isNotEmpty) 'unknown',
      ],
      if (observe) 'continuity': (name == 'public' ? 'd' : 'b') * 32,
    };
  }

  @override
  Future<Json> respond(String path, Json? body) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    final data = await super.respond(path, body);
    if (path == '/api/auth') {
      return {...data, 'sessionProse': prose ? 1 : 0, 'sessionContinuity': 1};
    }
    if (path == '/api/session/resume') {
      resumes++;
      return {
        ...data,
        'page': _page(
          obj(data['page']['meta']),
          'mixed',
          body!['known'],
          observe: true,
        ),
      };
    }
    if (!uri.path.endsWith('/sync')) return data;
    reads.add(uri);
    final kind = q['prose'] == '1' ? 'public' : 'mixed';
    if (q['mode'] == 'recent') {
      return _page(
        obj(data['meta']),
        kind,
        uri.queryParametersAll['known'] ?? const [],
        observe: q['continuity'] == '1',
      );
    }
    if (q['mode'] == 'older') {
      expect(q['before'], projections[kind]['before']);
      return obj(projections['${kind}Older']);
    }
    if (q['mode'] == 'process') {
      final pages = rows(projections['steps']);
      expect(q['prose'], '1');
      if (q.containsKey('after')) {
        expect(q['after'], pages.first['next']);
        return pages.last;
      }
      return pages.first;
    }
    return data;
  }
}

void main() {
  late Json pages;
  late _Reader io;
  late Workbench w;
  setUpAll(() async => pages = await _projections());
  Future<void> open(String name) async {
    io = _Reader(obj(pages[name]));
    w = Workbench(io);
    addTearDown(() async {
      w.dispose();
      await io.events.close();
    });
    await w.connect(machine);
    expect(w.view, isNotNull, reason: w.error);
    await w.edit('保留输入');
    io.reads.clear();
  }

  final text = [
    '先检查正文',
    for (int i = 0; i < 4; i++) ...['第$i段进展', '第$i次追问'],
    '已核对',
  ];
  void ordered() {
    final layout = TurnChoices().project(w.view!, w.messages, w.answers);
    final root = layout.items.where((row) => row['turnId'] == 'root');
    expect(root.map((row) => row['text']), text);
    expect(
      io.reads.where((p) => p.queryParameters['mode'] == 'process'),
      isEmpty,
    );
    expect(io.writes, isEmpty);
    expect(w.draft, '保留输入');
  }

  Future<void> expand() async {
    final group = w.messages.singleWhere(isProcess);
    expect(group['processCount'], 23);
    final steps = await collectProcess(Reading(w, group), [], () => true);
    expect(steps, hasLength(23));
    expect(steps.every((row) => row['kind'] == 'commandExecution'), isTrue);
    expect(
      io.reads.where((p) => p.queryParameters['mode'] == 'process'),
      hasLength(2),
    );
  }

  test(
    'four public replies remain ordered after mixed resume and a checked scalar delta',
    () async {
      await open('recent');
      ordered();
      final point = ReadingPosition.at(
        w.messages.firstWhere((r) => r['text'] == '第2段进展'),
        17,
      );
      await w.remember(point);
      await w.disconnect(pause: true);
      expect(w.launchReading!.mountedRows!.map((row) => row['text']), text);
      await w.resumeSession();
      expect(io.resumes, 1);
      expect(w.view!.separateProse, isTrue);
      expect(io.resumeBody!.containsKey('prose'), isFalse);
      expect(w.view!.wire['continuity'], 'd' * 32);
      expect(w.location?.key, point.key);
      expect(w.location?.offset, 17);
      final recent = io.reads
          .where((p) => p.queryParameters['mode'] == 'recent')
          .single;
      final known = recent.queryParametersAll['known']!;
      expect(known, hasLength(10));
      expect(known.any((value) => value.startsWith('process-')), isFalse);
      expect(w.view!.wire['unchanged'], hasLength(10));
      ordered();
      await expand();
    },
  );
  test(
    'even a process-free resumed tail establishes projection before older pages',
    () async {
      await open('history');
      expect(w.messages.any(isProcess), isFalse);
      await w.disconnect(pause: true);
      await w.resumeSession();
      expect(io.resumes, 1);
      expect(w.view!.separateProse, isTrue);
      await w.older();
      expect(w.error, isEmpty);
      ordered();
      await expand();
    },
  );
  test(
    'a changed capability never sends a stale cursor and rechecks the held position',
    () async {
      await open('history');
      await w.older();
      final group = w.messages.singleWhere(isProcess);
      final position = ReadingPosition.at(w.messages.first, 17);
      await w.remember(position);
      io.prose = false;
      await w.api.authenticate();
      io.reads.clear();
      await expectLater(
        readProcessPage(w.api, w.view!, group),
        throwsStateError,
      );
      expect(io.reads, isEmpty);
      await w.refresh(directory: false);
      expect(w.view!.separateProse, isFalse);
      expect(
        w.messages.where(isProcess).any((r) => r['key'] == group['key']),
        isFalse,
      );
      expect(w.messages.where(position.matches), hasLength(1));
      expect(w.location?.offset, 17);
      expect(
        io.reads.every((p) => !p.queryParameters.containsKey('prose')),
        isTrue,
      );
      io.prose = true;
      await w.api.authenticate();
      io.reads.clear();
      await w.refresh(directory: false);
      expect(w.view!.separateProse, isTrue);
      expect(w.messages.where(isProcess).single['key'], group['key']);
      expect(w.location?.offset, 17);
      ordered();
    },
  );
  test(
    'a damaged projection delta repairs by one public read without replaying a write',
    () async {
      await open('recent');
      io.damagedDelta = true;
      await w.disconnect(pause: true);
      await w.resumeSession();
      final reads = io.reads
          .where((p) => p.queryParameters['mode'] == 'recent')
          .toList();
      expect(reads, hasLength(2));
      expect(reads.first.queryParametersAll['known'], isNotEmpty);
      expect(reads.last.queryParametersAll['known'], isNull);
      expect(reads.every((p) => p.queryParameters['prose'] == '1'), isTrue);
      ordered();
    },
  );
  test(
    'revocation during projection cannot transfer the editor or activate a session',
    () async {
      await open('recent');
      io.revoke = true;
      await w.disconnect(pause: true);
      await w.resumeSession();
      expect(w.view, isNull);
      expect(w.canSubmit, isFalse);
      expect(io.writes, isEmpty);
    },
  );
}
