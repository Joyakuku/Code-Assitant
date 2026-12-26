import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:code_assistant/activity_copy.dart';
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/answers.dart';
import 'package:code_assistant/draft_usage.dart';
import 'package:code_assistant/context_compaction.dart';
import 'startup_fixture.dart';
import 'fixture.dart';

class Probe extends StartupFixture {
  Probe(this.frames);
  final List frames;
  int update = 0, bodiesRead = 0, processesRead = 0, deltas = 0;
  bool detached = false;
  final overrides = <String, dynamic>{};
  Completer<void>? barrier, bodyGate;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final q = Uri.parse(path).queryParameters;
    final mode = q['mode'];
    final frame = frames[update];
    if (mode == 'body' || mode == 'process') {
      if (mode == 'body') {
        bodiesRead++;
        await bodyGate?.future;
      } else {
        processesRead++;
      }
      await barrier?.future;
      return frame[mode][q['key']];
    }
    final data = await super.request(path, body);
    if (mode != 'recent') return data;
    final meta = data['meta'];
    if (q.containsKey('known')) deltas++;
    return {
      ...frame[q.containsKey('known') ? 'delta' : 'full'],
      'meta': <String, dynamic>{
        ...meta,
        'status': 'active',
        'liveActivity': {'turnId': 't', 'phase': 'output'},
        'connected': !detached,
        'access': <String, dynamic>{
          ...meta['access'],
          'source': 'desktop',
          'runtime': detached ? null : 'desktop',
        },
        ...overrides,
      },
    };
  }
}

void main() {
  late List long,
      two,
      mixed,
      pagedProgress,
      changedFiles,
      burst,
      commands,
      rollover,
      interleave,
      reasoningOnly;
  setUpAll(() async {
    final result = await gatewayProjection([
      '-B',
      '-c',
      r'''
import json
from bridge.features.sessions import sync
from bridge.features.sessions.timeline import Timeline

def turn(n,answer=None,comments=()):
    messages=[dict(id='q'+n,role='user',kind='userMessage',text='question'+n)]
    for i,c in enumerate(comments):
        messages.append(dict(id=str(i),role='assistant',kind='agentMessage',phase='commentary',text=c))
    if answer:
        messages.append(dict(id='a'+n,role='assistant',kind='agentMessage',phase='final_answer',text=answer))
    return dict(id=n,status='completed' if answer else 'inProgress',messages=messages)
for case in ['long','two','mixed','paged','files','burst','commands','rollover','interleave','reasoningOnly']:
    timeline = Timeline()
    previous = {}
    out=[]
    for i in range({'burst':101,'interleave':7}.get(case,2)):
        turns=[turn('t',comments=['stable-comment','writing'+str(i)])]
        if case=='burst':
            turns=[turn('old','中'*2000+'EXTRA_BODY'),turn('t')]
            turns[-1]['messages'].append(dict(id='cmd',role='activity',kind='commandExecution',
                text='command output '+str(i),status='completed' if i==100 else 'inProgress'))
        elif case=='reasoningOnly':
            turns=[turn('t',comments=[] if i else ['prior commentary'])]
            turns[0]['messages'].append(dict(id='why',role='reasoning',kind='reasoning',text='private summary'))
        elif case=='interleave':
            turns=[turn('t',comments=['stable-comment'])]
            messages=turns[0]['messages']
            messages.insert(0,dict(id='first',role='user',kind='userMessage',text='previous line\n'*30))
            if i:
                messages.append(dict(id='why',role='reasoning',kind='reasoning',text='reasoning '+str(i)))
            if i>=2:
                messages.extend(dict(id='cmd'+str(k),role='activity',kind='commandExecution',
                    text='echo '+str(k),commandActions=[dict(type=action)],
                    status=('completed','failed','interrupted','completed')[k] if i>=5 else 'inProgress',
                    output='' if i==2 else ('progress '+str(i)+'\n')*(1 if i==3 else 1800))
                    for k,action in enumerate(['read','search','listFiles','unknown']))
            if i>=4:
                messages.append(dict(id='next',role='assistant',kind='agentMessage',phase='commentary',text='follow-up'))
            if i>=5:
                messages.append(dict(id='tool',role='activity',kind='webSearch',text='look up'))
            if i==6:
                messages.append(dict(id='answer',role='assistant',kind='agentMessage',phase='final_answer',text='final paragraph'))
        elif case in ('commands','rollover'):
            current=turns[0]
            current['messages'][-1]['text']='reading-marker'
            cmds=[dict(id='cmd'+str(k),role='activity',kind='commandExecution',title='run',text='echo '+str(k),
                       output='line one\nline two',status='inProgress' if not i else 'completed')
                  for k in range(1 if case=='commands' else 13+i)]
            current['messages'][2:2]=cmds
        elif case=='long':
            turns.insert(0,turn('old','中'*2000+'EXTRA_BODY'))
        elif case=='two':
            turns.insert(0,dict(turn('old',comments=['earlier-comment']),status='interrupted'))
        elif case in ('mixed', 'paged'):
            current=turns[0]
            if case=='paged':
                current['messages'][1]['text']='进度'*245+'EXTRA_COMMENT'+str(i)
            current['messages'].insert(2, dict(id='cmd',role='activity',kind='commandExecution',text='PRIVATE_COMMAND'))
            current['messages'].insert(0,dict(id='first',role='user',kind='userMessage',text='previous line\n'*22))
        else:
            current = turns[0]
            current['messages'].append(dict(id='cmd', role='activity', kind='commandExecution', text='flutter test'))
            if i:
                current.update(status='completed',fileChanges=[dict(path='lib/main.dart',added=2,removed=1)])
                current['messages'].append(dict(id='a',role='assistant',kind='agentMessage',phase='final_answer',text='改好了'))
        timeline.update(dict(id='11111111-1111-4111-8111-111111111111',sequence=i+1,connected=True,status='active',turns=turns),conversation=True)
        full=sync.read(timeline,'recent',limit=50)
        delta=sync.read(timeline,'recent',limit=50,known=previous)
        previous={x['key']:x['version'] for x in full['index']}
        data=dict(full=full,delta=delta,process={},body={})
        for row in full['rows']:
            if row.get('processCursor'):
                data['process'][row['key']]=sync.read(timeline,'process',key=row['key'],limit=50)
                for step in data['process'][row['key']]['rows']:
                    if step.get('truncated'):
                        data['body'][step['key']]=sync.read(timeline,'body',key=step['key'],offset=0,version=step['version'],wide=True)
            if row.get('truncated'):
                data['body'][row['key']]=sync.read(timeline,'body',key=row['key'],offset=0,version=row['version'],wide=True)
        out.append(data)
    print(json.dumps(out))
''',
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final frames = const LineSplitter()
        .convert(result.stdout)
        .map(jsonDecode)
        .toList();
    long = frames.first;
    two = frames[1];
    mixed = frames[2];
    pagedProgress = frames[3];
    changedFiles = frames[4];
    burst = frames[5];
    commands = frames[6];
    rollover = frames[7];
    interleave = frames[8];
    reasoningOnly = frames[9];
  });
  for (final cold in [false, true]) {
    test(
      'passive desktop resume and live refresh isolate editors cold=$cold',
      () async {
        final io = Probe(two);
        var w = Workbench(io);
        await w.connect(machine);
        await w.edit('live draft');
        final original = w.view!.binding;
        await w.disconnect(pause: true);
        await w.screenSaved;
        expect(w.launchReading, isNotNull);
        io.detached = true;
        if (cold) {
          w.dispose();
          w = Workbench(io);
          await w.startSavedComputer(() => true);
        } else {
          w.suspended = false;
          await w.connect(machine, resuming: true);
        }
        expect(w.error, isEmpty);
        expect(w.launchReading, isNull);
        expect(w.view!.binding, isNot(original));
        expect(w.view!.writable, isFalse);
        expect(w.draft, isEmpty);
        final ticket = w.generation;
        io.detached = false;
        await w.refresh(directory: false);
        expect(w.generation, greaterThan(ticket));
        expect(w.error, isEmpty);
        expect(w.view!.binding, original);
        expect(w.draft, 'live draft');
        io.detached = true;
        await w.refresh(directory: false);
        expect(w.view!.writable, isFalse);
        expect(w.draft, isEmpty);
        expect(io.writes, isEmpty);
        w.dispose();
        await io.events.close();
      },
    );
  }
  for (final field in [
    'owner',
    'provider',
    'auth',
    'cwd',
    'readable',
    'temporary',
    'sideChat',
    'origin',
  ]) {
    test('desktop detach still rejects changed $field', () async {
      final io = Probe(two);
      final w = Workbench(io);
      await w.connect(machine);
      expect(w.saveScreen(), isNotNull);
      io.detached = true;
      io.overrides[field] = switch (field) {
        'readable' => false,
        'temporary' || 'sideChat' => true,
        _ => 'other',
      };
      await w.refresh(directory: false);
      expect(w.view, isNull);
      expect(w.error, contains('会话身份'));
      await w.screenSaved;
      expect(
        io.vault.keys.where((k) => k.startsWith('launch-reading:')),
        isEmpty,
      );
      expect(io.writes, isEmpty);
      w.dispose();
      await io.events.close();
    });
  }
  test(
    'preview marks partial replies and respects grapheme boundaries',
    () async {
      final io = StartupFixture();
      final w = Workbench(io);
      io.messages
        ..clear()
        ..add({
          'key': 'a',
          'role': 'assistant',
          'text': '部分内容',
          'truncated': true,
        });
      await w.connect(machine);
      expect(w.saveScreen()!.rows.single['text'], '部分内容…');
      io.messages.single['text'] = 'a' * 23998 + '🌙more';
      await w.refresh(directory: false);
      expect(w.saveScreen()!.rows.single['text'], 'a' * 23998 + '…');
      w.dispose();
      await io.events.close();
    },
  );
  Future<(Workbench, Probe)> display(WidgetTester t, List updates) async {
    t.view.physicalSize = const Size(412, 820);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final io = Probe(updates);
    final w = Workbench(io);
    addTearDown(() async {
      w.dispose();
      await io.events.close();
    });
    await w.connect(machine);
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
    return (w, io);
  }

  testWidgets(
    'reasoning replacing commentary retires the obsolete preview without opening steps',
    (t) async {
      final (w, io) = await display(t, reasoningOnly);
      expect(find.text('prior commentary', findRichText: true), findsOneWidget);
      io.update = 1;
      await w.refresh(directory: false);
      await t.pump();
      expect(find.text('prior commentary', findRichText: true), findsNothing);
      expect(find.text('思考摘要'), findsOneWidget);
      expect(find.text('private summary'), findsNothing);
      await t.pumpAndSettle();
      expect(io.processesRead, 1);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    },
  );

  for (final mode in ['follow', 'history', 'touch']) {
    testWidgets('reasoning, parallel commands and prose every frame $mode', (
      t,
    ) async {
      final (w, io) = await display(t, interleave);
      final list = find.byType(CustomScrollView).first;
      final scroll = t.widget<CustomScrollView>(list).controller!.position;
      final marker = find.text('questiont');
      final editor = find.byType(TextField).last;
      final input = t.getRect(editor);
      if (mode == 'history') {
        await t.drag(list, const Offset(0, 95));
        await t.pumpAndSettle();
        expect(scroll.extentAfter, greaterThan(20));
      }
      var last = t.getTopLeft(marker).dy;
      TestGesture? finger;
      int movements = 0;
      for (int i = 1; i < interleave.length; i++) {
        io.update = i;
        await w.refresh(directory: false);
        for (int frame = 0; frame < 35; frame++) {
          await t.pump(const Duration(milliseconds: 16));
          final stage = '$mode update $i frame $frame';
          expect(t.getRect(editor), input, reason: stage);
          expect(marker.hitTestable(), findsOneWidget, reason: stage);
          expect(
            find.text('stable-comment', findRichText: true),
            findsOneWidget,
            reason: stage,
          );
          final now = t.getTopLeft(marker).dy;
          if (mode == 'history' || finger != null) {
            expect(now, closeTo(last, .1), reason: stage);
          } else {
            expect(now, lessThanOrEqualTo(last + .1), reason: stage);
            expect(now, greaterThan(last - 24), reason: stage);
            if (last - now > .1) movements++;
            if (mode == 'touch' && movements == 2) {
              finger = await t.startGesture(t.getCenter(list));
            }
          }
          last = now;
        }
      }
      if (mode == 'follow') {
        expect(movements, greaterThan(4));
        expect(scroll.extentAfter, lessThan(1));
      } else if (mode == 'touch') {
        expect(finger, isNotNull);
        await finger!.up();
        await t.pumpAndSettle();
        expect(scroll.extentAfter, greaterThan(10));
      }
      expect(find.text('重新读取过程'), findsNothing);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    });
  }

  for (final rolloverCase in [false, true]) {
    testWidgets(
      'reading stays put as expanded commands refresh rollover=$rolloverCase',
      (t) async {
        final (w, io) = await display(t, rolloverCase ? rollover : commands);
        await t.tap(find.byTooltip('展开过程预览'));
        await t.pumpAndSettle();
        final marker = find.text('reading-marker', findRichText: true);
        if (marker.hitTestable().evaluate().isEmpty) {
          await t.dragFrom(const Offset(9, 460), const Offset(0, -1200));
          await t.pumpAndSettle();
        }
        expect(marker.hitTestable(), findsOneWidget);
        final y = t.getTopLeft(marker).dy;
        final list = find.byType(ListView);
        if (rolloverCase) {
          await t.drag(list, const Offset(0, -120));
          await t.pumpAndSettle();
        }
        final viewport = find
            .descendant(of: list, matching: find.byType(Scrollable))
            .first;
        ScrollPosition position() =>
            t.state<ScrollableState>(viewport).position;
        final scroll = position();
        final offset = scroll.pixels;
        if (rolloverCase) expect(offset, greaterThan(0));
        expect(find.byType(ActivityCopy), findsNothing);
        io.barrier = Completer<void>();
        io.update = 1;
        await w.refresh(directory: false);
        for (int i = 0; i < 30; i++) {
          await t.pump(const Duration(milliseconds: 16));
          expect(
            t.getTopLeft(marker).dy,
            closeTo(y, .5),
            reason: 'pending frame $i',
          );
          expect(position(), same(scroll));
          expect(scroll.pixels, closeTo(offset, .1));
          expect(find.byType(ActivityCopy), findsNothing);
        }
        io.barrier!.complete();
        for (int i = 0; i < 20; i++) {
          await t.pump(const Duration(milliseconds: 16));
          expect(
            t.getTopLeft(marker).dy,
            closeTo(y, .5),
            reason: 'verified frame $i',
          );
          expect(position(), same(scroll));
          expect(scroll.pixels, closeTo(offset, .1));
        }
        expect(find.byType(ActivityCopy), findsNothing);
        expect(io.processesRead, 2);
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      },
    );
  }
  testWidgets('100 command updates preserve the earlier body and parser', (
    t,
  ) async {
    t.view.physicalSize = const Size(1080, 3400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final io = Probe(burst);
    final w = Workbench(io);
    addTearDown(() async {
      w.dispose();
      await io.events.close();
    });
    await w.connect(machine);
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
    final text = find.byWidgetPredicate(
      (x) => x is MarkdownBody && x.data.endsWith('EXTRA_BODY'),
    );
    final before = t.widget(text);
    final state = t.state(text);
    final rect = t.getRect(text);
    final answer = w.answers.values.single;
    for (int i = 1; i <= 100; i++) {
      io.update = i;
      await w.refresh(directory: false);
      await t.pump(const Duration(milliseconds: 20));
      expect(t.state(text), same(state), reason: 'command $i');
      expect(t.widget(text), same(before), reason: 'command $i');
      expect(t.getRect(text), rect);
      final fresh = w.answers.values.single;
      final original = answer.parts.single, next = fresh.parts.single;
      expect(
        fresh,
        same(answer),
        reason:
            'index=$i varying fields '
            '${{...original.keys, ...next.keys}.where((k) => !original.containsKey(k) || !next.containsKey(k) || original[k] != next[k])}',
      );
    }
    await t.pumpAndSettle();
    expect(io.deltas, 100);
    expect(io.bodiesRead, 1);
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
    await w.disconnect();
  });
  for (final name in ['long', 'two']) {
    testWidgets('retain unchanged replies during a delayed $name update', (
      t,
    ) async {
      t.view.physicalSize = const Size(1080, 3400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final io = Probe(name == 'long' ? long : two);
      final w = Workbench(io);
      await w.connect(machine);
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
      List<String> displayed() => t
          .widgetList<ChatBody>(find.byType(ChatBody))
          .map((m) => m.text)
          .toList();
      final earlier = name == 'long'
          ? '中' * 2000 + 'EXTRA_BODY'
          : 'earlier-comment';
      final screen = w.saveScreen()!;
      expect(screen.rows.map((m) => m['text']), [
        'questionold',
        earlier,
        'questiont',
        'stable-comment',
        'writing0',
      ]);
      expect(displayed(), containsAll([earlier, 'stable-comment', 'writing0']));
      await w.screenSaved;
      final restored = await LaunchReading.read(
        io,
        w.host,
        DraftUsage.owner(w.scope),
      );
      expect(restored!.rows, screen.rows);
      await w.disconnect(pause: true);
      await t.pump();
      expect(displayed(), containsAll(['stable-comment', 'writing0']));
      io.barrier = Completer<void>();
      w.suspended = false;
      await w.connect(machine, resuming: true);
      await t.pump();
      expect(displayed(), containsAll(['stable-comment', 'writing0']));
      await t.pump(const Duration(milliseconds: 220));
      expect(displayed(), containsAll(['stable-comment', 'writing0']));
      io.barrier!.complete();
      await t.pumpAndSettle();
      final initial = io.processesRead;
      io.barrier = Completer<void>();
      io.update = 1;
      await w.refresh(directory: false);
      await t.pump();
      await t.pump(const Duration(milliseconds: 250));
      expect(io.deltas, 1);
      expect(displayed(), containsAll([earlier, 'stable-comment', 'writing0']));
      expect(io.processesRead, initial + 1);
      io.barrier!.complete();
      await t.pumpAndSettle();
      expect(displayed(), containsAll([earlier, 'stable-comment', 'writing1']));
      expect(displayed(), isNot(contains('writing0')));
      expect(w.saveScreen()!.rows.last['text'], 'writing1');
      if (name == 'long') expect(io.bodiesRead, 1);
      await t.pumpWidget(const SizedBox());
      expect(io.writes, isEmpty);
      w.dispose();
      await io.events.close();
    });
  }
  for (final expanded in [false, true]) {
    testWidgets(
      'mixed progress stays in place during each resume frame expanded=$expanded',
      (t) async {
        t.view.physicalSize = const Size(412, 700);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final io = Probe(mixed);
        final w = Workbench(io);
        await w.connect(machine);
        addTearDown(() async {
          w.dispose();
          await io.events.close();
        });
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
        final header = find.text('已运行 1 条命令');
        final first = find.text('stable-comment', findRichText: true);
        final last = find.text('writing0', findRichText: true);
        expect(find.text('正在输出'), findsOneWidget);
        if (expanded) {
          await t.tap(header);
          await t.pumpAndSettle();
          expect(find.text('PRIVATE_COMMAND'), findsOneWidget);
          await t.drag(find.byType(CustomScrollView), const Offset(0, -70));
          await t.pumpAndSettle();
        }
        final top = t.getTopLeft(first).dy;
        final bottom = t.getTopLeft(last).dy;
        final label = t.getTopLeft(header).dy;
        final editor = t.getRect(find.byType(TextField).last);
        void check(String stage, {bool waiting = true}) {
          expect(t.getTopLeft(first).dy, closeTo(top, .5), reason: stage);
          expect(t.getTopLeft(last).dy, closeTo(bottom, .5), reason: stage);
          expect(t.getTopLeft(header).dy, closeTo(label, .5), reason: stage);
          expect(t.getRect(find.byType(TextField).last), editor);
          expect(
            find.text('PRIVATE_COMMAND'),
            !waiting && expanded ? findsOneWidget : findsNothing,
          );
          expect(io.writes, isEmpty);
        }

        await w.disconnect(pause: true);
        await t.pump();
        expect(w.launchReading!.encoded, isNot(contains('PRIVATE_COMMAND')));
        check('local');
        io.barrier = Completer<void>();
        w.suspended = false;
        await w.connect(machine, resuming: true);
        for (final ms in [0, 16, 240, 1500]) {
          await t.pump(Duration(milliseconds: ms));
          check('process pending $ms');
        }
        io.barrier!.complete();
        await t.pumpAndSettle();
        check('verified', waiting: false);
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      },
    );
  }

  testWidgets(
    'a second pause retains long progress and drops late bodies after a group change',
    (t) async {
      t.view.physicalSize = const Size(800, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final io = Probe(pagedProgress), w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
      });
      await w.connect(machine);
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
      final complete = find.byWidgetPredicate(
        (v) => v is ChatBody && v.text.endsWith('EXTRA_COMMENT0'),
      );
      expect(io.bodiesRead, 1);
      final before = t.getRect(complete);
      await w.disconnect(pause: true);
      await t.pump();
      expect(t.getRect(complete), before);
      final delayed = io.bodyGate = Completer<void>();
      w.suspended = false;
      await w.connect(machine, resuming: true);
      await t.pumpAndSettle();
      expect(io.bodiesRead, 2);
      expect(t.getRect(complete), before);
      await w.disconnect(pause: true);
      await t.pump();
      expect(t.getRect(complete), before);
      expect(w.launchReading!.encoded, contains('EXTRA_COMMENT0'));
      expect(w.launchReading!.encoded, isNot(contains('PRIVATE_COMMAND')));
      io
        ..update = 1
        ..bodyGate = null
        ..barrier = Completer<void>();
      w.suspended = false;
      await w.connect(machine, resuming: true);
      await t.pump();
      expect(complete, findsNothing);
      delayed.complete();
      await t.pumpAndSettle();
      expect(complete, findsNothing);
      io.barrier!.complete();
      await t.pumpAndSettle();
      expect(complete, findsNothing);
      expect(
        find.textContaining('EXTRA_COMMENT1', findRichText: true),
        findsOneWidget,
      );
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    },
  );

  testWidgets(
    'a newer session revision cannot flash a finished plain reply back to its prefix',
    (t) async {
      t.view.physicalSize = const Size(1080, 3400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final io = Probe(long);
      final w = Workbench(io);
      await w.connect(machine);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
      });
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
      final whole = find.byWidgetPredicate(
        (v) => v is ChatBody && v.text.endsWith('EXTRA_BODY'),
      );
      final rect = t.getRect(whole);
      await w.disconnect(pause: true);
      await t.pump();
      expect(t.getRect(whole), rect);
      io.update = 1;
      io.barrier = Completer<void>();
      w.suspended = false;
      await w.connect(machine, resuming: true);
      await t.pump();
      await t.pump(const Duration(milliseconds: 220));
      expect(whole, findsOneWidget);
      expect(t.getRect(whole), rect);
      expect(find.text('正在补全正文…'), findsNothing);
      final row = w.messages.firstWhere((r) => r['truncated'] == true);
      expect(w.bodies.lookup(w.view!, row), isNull);
      io.barrier!.complete();
      await t.pumpAndSettle();
      expect(t.getRect(whole), rect);
      expect(w.bodies.lookup(w.view!, row)?.complete, isTrue);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    },
  );
  testWidgets('completion folds live progress before a trailing file summary', (
    t,
  ) async {
    final io = Probe(changedFiles);
    final w = Workbench(io);
    await w.connect(machine);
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
    final progress = find.text('stable-comment', findRichText: true);
    expect(progress, findsOneWidget);
    expect(find.byKey(const ValueKey('展开思考与执行')), findsNothing);
    io.update = 1;
    io.overrides.addAll({'status': 'idle', 'liveActivity': null});
    await w.refresh(directory: false);
    await t.pumpAndSettle();
    expect(io.deltas, 1);
    expect(w.messages.last['role'], 'fileChanges');
    expect(find.text('改好了', findRichText: true), findsOneWidget);
    expect(find.text('已编辑 1 个文件'), findsOneWidget);
    expect(progress, findsNothing);
    expect(find.byTooltip('复制完整答复'), findsOneWidget);
    expect(await w.answers.values.single.resolve(w, w.generation), '改好了');
    expect(io.processesRead, 1);
    await t.tap(find.byKey(const ValueKey('展开思考与执行')));
    await t.pumpAndSettle();
    expect(progress, findsOneWidget);
    expect(find.text('flutter test'), findsNothing);
    await t.tap(find.byTooltip('展开过程预览'));
    await t.pumpAndSettle();
    expect(find.text('flutter test'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('收起思考与执行')));
    await t.pumpAndSettle();
    expect(progress, findsNothing);
    expect(find.text('已编辑 1 个文件'), findsOneWidget);
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
    w.dispose();
    await io.events.close();
  });
  testWidgets(
    'context compaction can collapse and expand without changing the complete answer',
    (t) async {
      final w = Workbench(StartupFixture());
      const common = {'turnId': 't', 'turnStatus': 'completed'};
      const event = <String, dynamic>{
        ...common,
        'role': 'activity',
        'kind': 'contextCompaction',
        'key': 'c',
        'text': '',
        'title': '已整理上下文',
      };
      const answer = <String, dynamic>{
        ...common,
        'role': 'assistant',
        'phase': 'final_answer',
        'text': '正文',
        'key': 'a',
      };
      final found = collectAnswers([
        {...common, 'role': 'user', 'key': 'q'},
        answer,
        event,
      ]);
      expect(found['a']!.parts, [answer]);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: Message(w, event))));
      await t.pumpAndSettle();
      expect(find.byType(ContextCompaction), findsOneWidget);
      expect(find.text('上下文已自动压缩'), findsOneWidget);
      expect(find.text('较早的对话已压缩，为后续消息腾出空间。'), findsNothing);
      await t.tap(find.text('上下文已自动压缩'));
      await t.pumpAndSettle();
      expect(find.text('较早的对话已压缩，为后续消息腾出空间。'), findsOneWidget);
      await t.tap(find.text('上下文已自动压缩'));
      await t.pumpAndSettle();
      expect(find.text('较早的对话已压缩，为后续消息腾出空间。'), findsNothing);
      expect(find.byType(IconButton), findsNothing);
      expect(find.byType(ChatBody), findsNothing);
      w.dispose();
    },
  );
}
