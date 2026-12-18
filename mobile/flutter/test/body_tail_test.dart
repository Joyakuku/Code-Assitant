import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/body_reader.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/recent_delta.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/conversation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'tail_fixture.dart';

void main() {
  late Workbench w;
  late TailFixture io;
  late String firstText;
  CheckedBody? saved() => w.bodies.lookup(w.view!, w.messages.last);
  Future<CheckedBody> read() =>
      BodyRead(Reading(w, w.messages.last)).load(() => true);
  Future<void> advance({bool done = false}) async {
    io.grow(done: done);
    await w.refresh(directory: false);
  }

  setUp(() async {
    io = TailFixture();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('保留这句话');
    firstText = io.full;
    expect((await read()).text, firstText);
    io.offsets.clear();
    io.requests.clear();
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  });
  test(
    'multiple growth updates and completion read exactly the new suffix',
    () async {
      final expected = <int>[];
      for (final done in [false, false, true]) {
        final old = io.full;
        final at = old.runes.length;
        expected.add(at);
        await advance(done: done);
        final request = io.requests.last;
        expect(Uri.parse(request).queryParameters['tailFrom'], '${io.key}:$at');
        expect(request, isNot(contains('heldText')));
        expect(Uri.decodeFull(request), isNot(contains('第一段')));
        expect(saved()!.complete, isFalse);
        expect(saved()!.text, old);
        expect((await read()).text, io.full);
        expect(io.offsets, expected);
        expect(w.messages.last['text'], io.preview);
      }
      expect(await w.answers[io.key]!.resolve(w, w.generation), io.full);
      expect(io.offsets, expected);
      expect(w.draft, '保留这句话');
      expect(io.requests.where((p) => p.contains('tailFrom')).length, 3);
    },
  );
  test(
    'response edit behind an identical preview forces an unconditional body',
    () async {
      io.chunks[0] = firstText.replaceFirst('第一段', '已改写');
      await advance();
      expect(saved(), isNull);
      expect((await read()).text, io.full);
      expect(io.offsets.first, 0);
    },
  );
  for (final field in <String, dynamic>{
    'key': 'x',
    'length': 0,
    'points': 1,
    'sha256': 'f' * 64,
    'missing': null,
    'sameLength': true,
    'oversize': true,
    'fraction': true,
    'badLength': true,
    'preview': true,
    'phase': true,
    'role': true,
    'files': true,
    'attachments': true,
    'turn': true,
    'kind': true,
    'ref': true,
    'otherLast': true,
  }.entries) {
    test('untrusted prefix or context ${field.key} cannot seed body', () async {
      io.alterDelta = (d) {
        final proof = obj(d['bodyPrefix']);
        void change(String name, dynamic value) {
          rows(d['rows']).last[name] = value;
          rows(d['index']).last[name] = value;
        }

        switch (field.key) {
          case 'missing':
            d.remove('bodyPrefix');
          case 'fraction':
            proof['points'] = firstText.runes.length.toDouble();
          case 'badLength':
            proof['length'] = 1.5;
          case 'sameLength':
            proof['length'] = firstText.runes.length;
          case 'oversize':
            proof['length'] = 262145;
          case 'preview':
            change('text', '改写');
          case 'phase':
            change('phase', 'commentary');
          case 'role':
            change('role', 'user');
          case 'turn':
            change('turnId', 'other');
          case 'kind':
            change('kind', 'plan');
          case 'attachments':
            change('attachments', [
              {'name': 'a'},
            ]);
          case 'files':
            d['files'] = [
              {'id': 'changed'},
            ];
          case 'ref':
            change('textRef', 'a' * 24);
          case 'otherLast':
            final extra = {...io.answer, 'key': '${'f' * 24}-1', 'order': 2};
            d['index'] = [...rows(d['index']), extra];
            d['rows'] = [...rows(d['rows']), extra];
          default:
            proof[field.key] = field.value;
        }
      };
      await advance();
      expect(saved(), isNull);
      expect(io.offsets, isEmpty);
    });
  }
  test(
    'untrusted tail length cannot publish a partial splice as complete',
    () async {
      io.alterDelta = (d) => d['bodyPrefix']['length']++;
      await advance();
      await expectLater(read(), throwsStateError);
      expect(saved(), isNull);
      expect((await read()).text, io.full);
      expect(io.offsets, [firstText.runes.length, 0, firstText.runes.length]);
    },
  );
  test('no prefix hint on identity verification or plain reads', () async {
    await Reading(w, w.messages.last).verifySource();
    expect(io.requests.single, isNot(contains('tailFrom=')));
    w.preferences = w.preferences.change(delta: false);
    await advance();
    expect(io.requests.any((p) => p.contains('known=')), isFalse);
    expect(saved(), isNull);
  });
  test(
    'a gateway rejecting the optional field gets one ordinary delta',
    () async {
      io.reject = 400;
      await advance();
      expect(io.requests.length, 2);
      expect(io.requests.first, contains('tailFrom='));
      expect(io.requests.last, contains('known='));
      expect(io.requests.last, isNot(contains('tailFrom=')));
      expect(saved(), isNull);
      expect((await read()).text, io.full);
      expect(io.offsets.first, 0);
    },
  );
  for (final code in [401, 403, 404, 409, 503]) {
    test('no fallback for status $code', () async {
      io.reject = code;
      await expectLater(
        w.api.refreshPage(w.view!.chat, w.view, () => true, bodies: w.bodies),
        throwsA(isA<HttpException>()),
      );
      expect(io.requests.length, 1);
    });
  }
  test('cancelled optional read cannot retry after a 400', () async {
    io.reject = 400;
    io.pending = Completer();
    var current = true;
    final run = expectLater(
      w.api.refreshPage(w.view!.chat, w.view, () => current, bodies: w.bodies),
      throwsA(isA<HttpException>()),
    );
    while (io.requests.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    current = false;
    io.pending!.complete();
    await run;
    expect(io.requests.length, 1);
  });
  test(
    'clearing the reading epoch while query is pending invalidates proof',
    () async {
      io.pending = Completer();
      final update = advance();
      while (io.requests.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      w.bodies.clear();
      io.pending!.complete();
      await update;
      expect(saved(), isNull);
    },
  );
  test(
    'duplicate updates without an append reuse only the completed text',
    () async {
      await w.refresh(directory: false);
      expect(saved()!.complete, isTrue);
      expect((await read()).text, firstText);
      expect(io.offsets, isEmpty);
    },
  );
  test('only a fully checked result may serve another version', () async {
    await advance();
    expect(saved()!.complete, isFalse);
    io.requests.clear();
    await advance();
    expect(io.requests.first, isNot(contains('tailFrom')));
    expect(saved(), isNull);
  });
  test('incomplete delta fallback does not adopt the optional proof', () async {
    io.alterDelta = (d) => d.remove('index');
    await advance();
    expect(saved(), isNull);
    expect(io.requests.length, 2);
    expect(io.requests.last, isNot(contains('known=')));
  });
  test('never reuse prior files or opaque descriptors with text', () async {
    w.bodies.clear();
    io.alterPiece = (p, i) => p['files'] = [
      {'id': 'other'},
    ];
    await read();
    expect(saved()!.files, isEmpty);
    expect(BodyTail.offer(w.bodies, w.view!), isNull);
  });
  test(
    'after a short answer the next refresh uses only the regular index',
    () async {
      w.bodies.clear();
      io.chunks = ['${io.preview} short'];
      await read();
      expect(BodyTail.offer(w.bodies, w.view!), isNull);
    },
  );
  testWidgets('latest reply stays on screen while the verified suffix loads', (
    t,
  ) async {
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
    io.gateAt = 1;
    io.gate = Completer();
    await advance(done: true);
    await t.pump();
    await t.pump();
    expect(saved()!.text, firstText);
    expect(io.offsets, [firstText.runes.length]);
    io.gate!.complete();
    await t.pumpAndSettle();
    expect(saved()!.text, io.full);
    expect(find.textContaining('继续检查下一段', findRichText: true), findsWidgets);
    expect(w.draft, '保留这句话');
    await t.pumpWidget(const SizedBox());
  });
  test(
    'baseline projection can validate held text after a Unicode append',
    () async {
      final r = await Process.run('python3', [
        '-B',
        '-c',
        r'''
import json
from bridge.features.sessions import sync
from bridge.features.sessions.timeline import Timeline
t=Timeline()
text='甲🌙é'*2048
def recent(seq,content,opts):
    t.update(dict(sequence=seq,id='11111111-1111-4111-8111-111111111111',
        turns=[dict(id='t',status='inProgress' if seq==1 else 'completed',messages=[
        dict(id='q',role='user',kind='userMessage',text='提问'),
        dict(id='a',role='assistant',kind='agentMessage',phase='final_answer',text=content)])]),conversation=True)
    return sync.read(t,'recent',**opts)
old=recent(1,text,dict(limit=50))
key=old['rows'][-1]['key']
mode,q=sync.parse_query(dict(mode=['recent'],limit=['50'],known=[row['key']+':'+row['version'] for row in old['rows']],tailFrom=[key+':'+str(len(text))]))
delta=recent(2,text+'追加🌙',q)
new=sync.read(t,'recent',limit=50)
part=sync.read(t,'body',key=key,version=new['rows'][-1]['version'],offset=len(text),wide=True)
print(json.dumps([old,delta,new,part],ensure_ascii=False))
''',
      ], workingDirectory: '../..');
      expect(r.exitCode, 0, reason: r.stderr.toString());
      final data = rows(jsonDecode(r.stdout));
      final row = rows(data.first['rows']).last;
      io.messageKey = row['key'];
      io.version = row['version'];
      io.chunks = ['甲🌙é' * 2048];
      io.alterRecent = (p) => p.addAll({...data.first}..remove('meta'));
      await w.open(w.chats.first);
      await read();
      io.offsets.clear();
      io.version = rows(data[2]['rows']).last['version'];
      io.chunks.add('追加🌙');
      io.alterRecent = (p) => p.addAll({...data[2]}..remove('meta'));
      io.alterDelta = (p) => p.addAll({...data[1]}..remove('meta'));
      io.alterPiece = (p, i) {
        if (i == 1) p.addAll(data[3]);
      };
      await w.refresh(directory: false);
      expect((await read()).text, io.full);
      expect(io.offsets, [8192]);
    },
  );
}
