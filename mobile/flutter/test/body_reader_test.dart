import 'dart:async';
import 'package:code_assistant/live_text.dart';
import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/body_reader.dart';
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/inline_body.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/reference_inline.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'body_fixture.dart';
import 'fixture.dart';
import 'side_fixture.dart';

void main() {
  late BodyFixture io;
  late Workbench w;
  late Reading source;
  late BodyRead job;
  setUp(() async {
    io = BodyFixture();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('保留草稿');
    source = Reading(w, w.messages.last);
    job = BodyRead(source);
    expect(job.current, isTrue);
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  });
  Future<CheckedBody> load() => job.load(() => true);
  CheckedBody? saved() => w.bodies.lookup(source.snapshot, source.root);
  for (final scenario in [
    'match',
    'changed',
    'gap',
    'denied',
    'stale',
    'duplicate',
  ]) {
    test(
      'historical long body verifies its range with a short recent page: $scenario',
      () async {
        void short(Json wire) {
          wire.remove('bodyWindow');
          wire['rows'] = [io.questionRow];
        }

        short(w.view!.wire);
        io.alterRecent = short;
        var proofs = 0;
        io.alterRange = (page) {
          if (++proofs == 1) return;
          switch (scenario) {
            case 'changed':
              rows(page['rows']).single['version'] = 'b' * 24;
            case 'gap':
              obj(page['range'])['complete'] = false;
            case 'denied':
              obj(page['meta'])['readable'] = false;
            case 'stale':
              page['sourceVersion'] = 'c' * 24;
            case 'duplicate':
              page['rows'] = [io.answer, io.answer];
          }
        };
        job = BodyRead(source);
        if (scenario == 'match') {
          expect((await load()).text, io.full);
        } else {
          await expectLater(load(), throwsStateError);
          expect(saved(), isNull);
        }
        expect(proofs, 2);
        expect(io.offsets, hasLength(io.chunks.length));
      },
    );
  }
  test(
    'round trip baseline wide Unicode pages and exact recent cursors',
    () async {
      final result = await gatewayProjection([
        '-B',
        '-c',
        r'''
import json
from bridge.features.sessions import sync
from bridge.features.sessions.timeline import Timeline
t=Timeline()
text='中🌙é'*33000
t.update(dict(id='11111111-1111-4111-8111-111111111111',sequence=1,
    turns=[dict(id='t',status='completed',messages=[
        dict(id='q',role='user',kind='userMessage',text='提问'),
        dict(id='a',role='assistant',kind='agentMessage',phase='final_answer',text=text)])]),conversation=True)
p=sync.read(t,'recent',limit=50)
row=p['rows'][-1]
chunks=[]
start=0
while start is not None:
    mode,options=sync.parse_query(dict(mode=['body'],wide=['1'],key=[row['key']],version=[row['version']],offset=[str(start)]))
    data=sync.read(t,mode,**options)
    chunks.append(data)
    start=data['next']
print(json.dumps([p,*chunks],ensure_ascii=False))
''',
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final data = rows(jsonDecode(result.stdout));
      final root = rows(data.first['rows']).last;
      expect(data.first['bodyWindow'], 65536);
      expect(root['detailCursor'], root['key']);
      expect(data.length, 4);
      io.version = root['version'];
      io.messageKey = root['key'];
      io.chunks = data.skip(1).map((p) => str(p['text'])).toList();
      io.alterRecent = (p) => p.addAll({...data.first}..remove('meta'));
      io.alterPiece = (p, i) => p.addAll(data[i + 1]);
      await w.refresh(directory: false);
      job = BodyRead(Reading(w, w.messages.last));
      expect((await load()).text, '中🌙é' * 33000);
      expect(io.offsets, [0, 65536, 131072]);
    },
  );
  test(
    'complete text participates in search and copy without changing the original wire',
    () async {
      final wire = jsonEncode(w.view!.wire);
      expect((await load()).text, io.full);
      expect(io.offsets, [
        0,
        io.chunks.first.runes.length,
        io.chunks.take(2).join().runes.length,
      ]);
      expect(saved()!.complete, isTrue);
      expect(
        findMessages(
          w.bodies.searchable(w.view!, w.messages),
          '最后一段',
        ).single.position.key,
        io.key,
      );
      expect(await w.answers[io.key]!.resolve(w, w.generation), io.full);
      expect(io.offsets.length, 3);
      expect(jsonEncode(w.view!.wire), wire);
      expect(w.messages.last['text'], io.preview);
      expect(w.draft, '保留草稿');
      await w.refresh(directory: false);
      expect(
        (await BodyRead(Reading(w, w.messages.last)).load(() => true)).text,
        io.full,
      );
      expect(io.offsets.length, 3);
    },
  );
  for (final err in [
    TimeoutException('timeout'),
    const SocketException('offline'),
    GatewayHttpFailure(503),
    GatewayHttpFailure(500),
    GatewayHttpFailure(409, code: 'desktop_unavailable'),
  ]) {
    test('resume kept Unicode prefix at exact offset after $err', () async {
      io.failure = err;
      io.failures = 2;
      await expectLater(load(), throwsA(isA<BodyInterrupted>()));
      expect(saved()!.complete, isFalse);
      expect(saved()!.text, io.chunks.first);
      expect(saved()!.files, isEmpty);
      expect((await load()).text, io.full);
      expect(io.offsets, [
        0,
        ...List.filled(3, io.chunks.first.runes.length),
        io.chunks.take(2).join().runes.length,
      ]);
    });
  }
  for (final code in [null, 'session_denied']) {
    test('verified body denial $code withdraws the affected reader', () async {
      io.failure = GatewayHttpFailure(403, code: code);
      io.failures = 1;
      await expectLater(load(), throwsA(isA<GatewayHttpFailure>()));
      expect(w.connected, code != null);
      expect(w.view, isNull);
      expect(w.canSubmit, isFalse);
    });
  }
  for (final status in [400, 401, 403, 404, 409, 410, 500, 503]) {
    test('no repeat for HTTP $status', () async {
      io.failure = HttpException('网关请求失败 ($status)');
      io.failures = 2;
      await expectLater(load(), throwsA(isA<HttpException>()));
      expect(io.offsets.length, 2);
      expect(saved(), isNull);
    });
  }
  for (final change in <String, dynamic>{
    'key': 'other',
    'version': 'f' * 24,
    'turnId': 'other',
    'role': 'user',
    'offset': -1,
    'next': -2,
    'text': '',
    'bodyLength': 99,
    'fileIndex': 0,
    'reset': true,
    'readable': false,
    'pending': true,
    'notModified': true,
    'sourceVersion': 'e' * 24,
    'truncated': true,
    'files': [false],
    'gaps': true,
    'owner': 'other',
    'auth': 'other',
    'provider': 'other',
    'cwd': '/elsewhere',
    'draftAccountIdentity': 'b' * 64,
    'access': {'readable': false},
  }.entries) {
    test('reject changed ${change.key} without partial publication', () async {
      io.alterPiece = (p, i) {
        if (i == 1) p[change.key] = change.value;
      };
      await expectLater(load(), throwsStateError);
      expect(io.offsets.length, 2);
      expect(saved(), isNull);
    });
  }
  for (final change in <String, dynamic>{
    'detailCursor': 'x',
    'key': 'bad',
    'phase': 'other',
    'version': 'd' * 24,
    'text': 'substitution',
    'role': 'error',
    'turnId': 'other',
    'interaction': 'response',
    'truncated': false,
  }.entries) {
    test('final source check rejects revised ${change.key}', () async {
      io.alterPiece = (p, i) {
        if (i == 2) {
          io.alterRecent = (d) =>
              rows(d['rows']).last[change.key] = change.value;
        }
      };
      await expectLater(load(), throwsStateError);
      expect(saved(), isNull);
    });
  }
  test('never concatenate unrelated prefix', () async {
    io.chunks[0] = '不匹配的首块';
    await expectLater(load(), throwsStateError);
    expect(io.offsets, [0]);
  });
  test(
    'aggregate reads stop at the limit without publishing a partial result',
    () async {
      io.alterPiece = (p, i) => p['bodyLength'] = 262145;
      await expectLater(load(), throwsA(isA<BodyLimit>()));
      expect(io.offsets, [0]);
      expect(saved(), isNull);
    },
  );
  test(
    'retry never carries file permissions across incomplete pages',
    () async {
      io.alterPiece = (p, i) {
        if (i == 0) {
          p['files'] = [
            <String, dynamic>{'id': 'a' * 64},
          ];
        }
      };
      io.failures = 2;
      await expectLater(load(), throwsA(isA<BodyInterrupted>()));
      expect(job.offset, 0);
      expect(saved(), isNull);
      await load();
      expect(io.offsets.where((n) => n == 0).length, 2);
    },
  );
  test('switching conversations discards a late reply', () async {
    io.gate = Completer();
    final pending = expectLater(load(), throwsA(isA<BodyCancelled>()));
    while (io.offsets.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    await w.open(w.chats.last);
    io.gate!.complete();
    await pending;
    expect(saved(), isNull);
    expect(io.offsets, [0]);
  });
  test('foreground epoch prevents use after background', () async {
    await load();
    await w.disconnect(pause: true);
    expect(saved(), isNull);
    await expectLater(load(), throwsA(isA<BodyCancelled>()));
  });
  test(
    'revision change evicts prior text even when key and preview stay the same',
    () async {
      await load();
      io.source = 'f' * 24;
      await w.refresh(directory: false);
      expect(saved(), isNull);
      expect(job.current, isFalse);
    },
  );
  for (final id in [SideFixture.saved, SideFixture.temporary]) {
    test('independent side reply and file grants $id', () async {
      final child = SideBodyFixture();
      final main = Workbench(child);
      addTearDown(() async {
        main.dispose();
        await child.events.close();
        await child.ledger.events.close();
      });
      await main.connect(machine);
      final space = SideSpace(main);
      final side = SideReader(space, (await space.directory()).find(id)!);
      await side.refresh();
      final read = Reading.side(side, side.messages.last);
      final checked = await BodyRead(read).load(() => true);
      expect(checked.files.keys.single.name, 'cache.md');
      expect(checked.text, child.firstPart + child.lastPart);
      expect(child.offsets, [0, child.firstPart.runes.length]);
      expect(main.bodies.lookup(read.snapshot, read.root), isNull);
      expect(child.writes, isEmpty);
      side.closed = true;
      expect(BodyRead(read).current, isFalse);
    });
  }
  Widget page() => MaterialApp(home: Scaffold(body: Conversation(w)));
  testWidgets('visible content completes without tapping details', (t) async {
    await t.pumpWidget(page());
    await t.pumpAndSettle();
    expect(find.byType(InlineBody), findsOneWidget);
    expect(find.textContaining('最后一段', findRichText: true), findsOneWidget);
    expect(saved()!.complete, isTrue);
    expect(find.text('展开正文'), findsNothing);
    expect(find.textContaining('继续加载正文'), findsNothing);
    expect(find.byTooltip('复制完整答复'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('unrelated refresh releases old job but keeps visible body', (
    t,
  ) async {
    await t.pumpWidget(page());
    await t.pumpAndSettle();
    final line = find.textContaining('最后一段', findRichText: true);
    final prior = t.getRect(line);
    final state = t.state(find.byType(InlineBody));
    io.source = 'f' * 24;
    io.gate = Completer();
    await w.refresh(directory: false);
    await t.pumpWidget(page());
    expect(job.current, isFalse);
    expect(saved(), isNull);
    expect(t.state(find.byType(InlineBody)), same(state));
    expect(line, findsOneWidget);
    expect(t.getRect(line), prior);
    expect(find.text('正在补全正文…'), findsNothing);
    io.gate!.complete();
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'a result exceeding 256 Ki code points pages at the viewport, including the final file',
    (t) async {
      io.chunks = [
        for (int i = 0; i < 5; i++)
          '${i == 0 ? io.preview : ''}第$i块${'读' * 60000}',
        '上页的下半段。\n\n跨页的最后一句。 [报告](/demo/Atlas/report.md)',
      ];
      io.alterPiece = (data, i) {
        if (i == io.chunks.length - 1) {
          data['files'] = [
            <String, dynamic>{
              'id': 'e' * 64,
              'image': false,
              'reference': '/demo/Atlas/report.md',
              'name': 'report.md',
              'projectPath': 'report.md',
            },
          ];
        }
      };
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              controller: controller,
              children: [Message(w, w.messages.last)],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(io.offsets, [0]);
      expect(find.text('展开正文'), findsNothing);
      expect(find.text('正文较长，请分段查看'), findsNothing);
      expect(find.byTooltip('复制完整答复'), findsNothing);
      for (int i = 1; i < io.chunks.length; i++) {
        controller.jumpTo(controller.position.maxScrollExtent);
        await t.pumpAndSettle();
        expect(io.offsets.length, i + 1);
        expect(io.offsets.last, io.chunks.take(i).join().runes.length);
      }
      expect(find.textContaining('跨页的最后一句', findRichText: true), findsWidgets);
      expect(find.byType(InlineDocumentIcon), findsOneWidget);
      expect(find.textContaining('报告', findRichText: true), findsWidgets);
      expect(find.text('report.md'), findsNothing);
      expect(saved(), isNull);
      controller.jumpTo(0);
      await t.pumpAndSettle();
      expect(io.offsets.last, 0);
      expect(find.textContaining('第0块', findRichText: true), findsWidgets);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('one delayed retry then manual retry and no timer storm', (
    t,
  ) async {
    io.failures = 4;
    await t.pumpWidget(page());
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 100));
    expect(io.offsets.length, 3);
    expect(find.text('正文未读完'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 700));
    await t.pumpAndSettle();
    expect(io.offsets.length, 5);
    await t.pump(const Duration(seconds: 2));
    expect(io.offsets.length, 5);
    await t.tap(find.text('重新读取'));
    await t.pumpAndSettle();
    expect(saved()!.text, io.full);
    expect(io.offsets.where((n) => n == 0).length, 1);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'leaving before retry removes timer and preserves manual access',
    (t) async {
      io.failures = 2;
      await t.pumpWidget(page());
      await t.pumpAndSettle();
      expect(io.offsets.length, 3);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 2));
      expect(io.offsets.length, 3);
    },
  );
  testWidgets('prefetched offscreen row waits for actual visibility', (
    t,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            controller: controller,
            cacheExtent: 2000,
            children: [
              const SizedBox(height: 1200),
              Message(w, w.messages.last),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(io.offsets, isEmpty);
    controller.jumpTo(controller.position.maxScrollExtent);
    await t.pumpAndSettle();
    expect(io.offsets.length, 3);
    await t.pumpWidget(const SizedBox());
  });

  test(
    'returning to a disposed row resumes only its verified prefix',
    () async {
      io.failures = 2;
      await expectLater(load(), throwsA(isA<BodyInterrupted>()));
      final next = BodyRead(Reading(w, w.messages.last));
      final answer = await next.load(() => true);
      expect(answer.text, io.full);
      expect(io.offsets.where((o) => o == 0).length, 1);
    },
  );
  testWidgets(
    'reading above the bottom keeps its position when the suffix arrives',
    (t) async {
      io.gate = Completer();
      io.preview = '已读段落。\n\n' * 25;
      io.chunks = [io.preview, '新增说明。\n\n' * 20];
      await w.refresh(directory: false);
      await t.pumpWidget(page());
      await t.pumpAndSettle();
      final list = find.byType(CustomScrollView);
      final scroll = t.widget<CustomScrollView>(list).controller!;
      await t.drag(list, const Offset(0, 230));
      await t.pumpAndSettle();
      final start = scroll.offset;
      expect(scroll.position.extentAfter, greaterThan(100));
      io.gate!.complete();
      await t.pumpAndSettle();
      expect(scroll.offset, closeTo(start, 1));
      expect(find.byTooltip('回到底部'), findsOneWidget);
      expect(w.bodies.lookup(w.view!, w.messages.last)!.text, io.full);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('covered conversation never retries behind another route', (
    t,
  ) async {
    io.failures = 2;
    await t.pumpWidget(page());
    await t.pumpAndSettle();
    expect(io.offsets.length, 3);
    final nav = Navigator.of(t.element(find.byType(InlineBody)));
    nav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1));
    expect(io.offsets.length, 3);
    nav.pop();
    await t.pumpAndSettle();
    expect(saved()!.text, io.full);
    expect(io.offsets.where((n) => n == 0).length, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('inactive first frame defers reads until resume', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pumpWidget(page());
    await t.pump(const Duration(milliseconds: 200));
    expect(io.offsets, isEmpty);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(saved()!.text, io.full);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('a user selection blocks replacement until it is released', (
    t,
  ) async {
    io.gate = Completer();
    await t.pumpWidget(page());
    await t.pumpAndSettle();
    final child = t.element(
      find
          .descendant(
            of: find.byType(InlineBody),
            matching: find.byType(SelectableText),
          )
          .first,
    );
    ReadingSelection(true).dispatch(child);
    io.gate!.complete();
    await t.pumpAndSettle();
    expect(io.offsets, [0]);
    expect(saved(), isNull);
    io.source = 'e' * 24;
    await w.refresh(directory: false);
    await t.pumpWidget(page());
    await t.pumpAndSettle();
    expect(io.offsets, [0]);
    expect(child.mounted, isTrue);
    ReadingSelection(false).dispatch(child);
    await t.pumpAndSettle();
    expect(w.bodies.lookup(w.view!, w.messages.last)!.text, io.full);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('visible at double text size with recoverable failure', (
    t,
  ) async {
    io.failures = 1;
    io.failure = const HttpException('网关请求失败 (403)');
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Scaffold(body: Conversation(w)),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('无法核对正文'), findsOneWidget);
    expect(io.offsets.length, 2);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
