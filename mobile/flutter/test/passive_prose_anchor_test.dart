import 'package:code_assistant/conversation.dart' show ChatBody;
import 'package:code_assistant/main.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'background_sync_test.dart' show BackgroundFixture, Host;
import 'fixture.dart' show machine;

const _turn = 'streaming';
Json _group(int index, {int count = 4}) {
  final key = 'process-${index.toRadixString(16).padLeft(24, '0')}';
  return {
    'key': key,
    'turnId': _turn,
    'turnStatus': 'inProgress',
    'version': 'a' * 24,
    'role': 'activity',
    'kind': 'processPage',
    'processCursor': key,
    'processCount': count,
    if (index < 8) 'processStats': {'commands': count},
    'title': '执行过程',
    'text': '',
  };
}

List<Json> _history() => [
  {
    'key': 'question',
    'turnId': _turn,
    'turnStatus': 'inProgress',
    'version': 'c' * 24,
    'role': 'user',
    'kind': 'userMessage',
    'originalQuestion': true,
    'text': '检查启动流程',
  },
  for (int i = 1; i <= 7; i++) ...[
    _group(i),
    {
      'key': 'prose-$i',
      'turnId': _turn,
      'turnStatus': 'inProgress',
      'version': 'b' * 24,
      'role': 'assistant',
      'kind': 'agentMessage',
      'phase': 'commentary',
      'text': '已核查第 $i 行，正在阅读其余代码。' * 7,
    },
  ],
];

void main() {
  late BackgroundFixture io;
  late Workbench w;
  late ProviderContainer store;
  Future<void> exercise(WidgetTester t, Future<void> Function() verify) async {
    io = BackgroundFixture()
      ..prose = true
      ..active = true
      ..turn = _turn;
    io.messages
      ..clear()
      ..addAll(_history());
    w = Workbench(io, backgroundHost: Host());
    store = ProviderContainer(
      overrides: [workbenchProvider.overrideWith((_) => w)],
    );
    store.read(workbenchProvider);
    try {
      await w.connect(machine);
      await w.edit('未发送的草稿');
      await t.pump();
      expect(w.view!.separateProse, isTrue);
      await verify();
    } finally {
      await t.pumpWidget(const SizedBox());
      store.dispose();
      await io.signals.close();
      await io.shutdown();
    }
  }

  testWidgets(
    'mixed passive index preserves every mounted reading position through resume',
    (t) => exercise(t, () async {
      const ratio = 3.5;
      t.view.physicalSize = const Size(1372, 3000);
      t.view.devicePixelRatio = ratio;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      final list = find.byType(CustomScrollView).first;
      Finder body(int i) => find.byWidgetPredicate(
        (v) => v is ChatBody && v.row['key'] == 'prose-$i',
      );
      await t.drag(list, const Offset(0, 540));
      await t.pumpAndSettle();
      final position = Scrollable.of(t.element(body(4))).position;
      final top = t.getTopLeft(list).dy;
      position.jumpTo(
        position.pixels + t.getTopLeft(body(4)).dy - top - 75 / ratio,
      );
      await t.pumpAndSettle();
      expect(w.location?.key, _group(4)['key']);
      List<int> pixels() => [
        for (int i = 4; i <= 6; i++)
          ((t.getTopLeft(body(i)).dy - top) * ratio).round(),
      ];
      final before = pixels();
      expect(before.first, 75);

      // The mixed page folds all seven public paragraphs and 28 tools
      // behind one cursor. No process read is permitted while hidden.
      io.messages.removeRange(1, io.messages.length);
      io.messages.add(_group(8, count: 35));
      w.hideWindow();
      await t.pump();
      final paused = pixels();
      await t.pump(const Duration(seconds: 24));
      final held = pixels();
      final mounted = w.launchReading!.mountedRows!;
      expect(w.launchReading!.encoded, isNot(contains('"processCount"')));
      expect(find.byTooltip('展开过程预览'), findsNothing);
      expect(find.byTooltip('收起过程预览'), findsNothing);
      io.messages
        ..clear()
        ..addAll(_history());
      w.showWindow();
      await w.resumeSession();
      await t.pump();
      final first = pixels();
      await t.pumpAndSettle();
      final ready = pixels();
      expect([paused, held], [before, before], reason: 'passive frames');
      expect([first, ready], [before, before], reason: 'verified frames');
      final slots = mounted.where((r) => r['slot'] == true);
      expect(slots, hasLength(7));
      expect(
        slots.every(
          (r) =>
              r['text'] == '' &&
              r['processCursor'] == null &&
              r['title'] == null &&
              r['comments'] == null,
        ),
        isTrue,
      );
      expect(io.readsInBackground, isNotEmpty);
      expect(
        io.readsInBackground.any((p) => p.contains('mode=process')),
        isFalse,
      );
      expect(w.draft, '未发送的草稿');
      expect(w.connected, isTrue);
      expect(io.writes, isEmpty);
    }),
  );

  testWidgets(
    'passive growth cannot suppress new text or mask an authoritative removal',
    (t) => exercise(t, () async {
      final incoming = <String, dynamic>{
        'key': 'answer',
        'turnId': _turn,
        'turnStatus': 'inProgress',
        'role': 'assistant',
        'kind': 'agentMessage',
        'phase': 'final_answer',
        'version': 'e' * 24,
        'text': '后续正文',
      };
      io.messages
        ..removeRange(1, io.messages.length)
        ..add(_group(8, count: 36))
        ..add(incoming);
      w.hideWindow();
      await t.pump();
      final held = w.launchReading!.mountedRows!;
      expect(held.where((r) => r['slot'] == true), hasLength(7));
      expect(held.last['text'], '后续正文');
      io.messages.removeAt(1);
      w.showWindow();
      await w.resumeSession();
      await t.pump();
      expect(w.connected, isTrue);
      expect(w.messages.map((r) => r['key']), ['question', 'answer']);
      expect(w.launchReading, isNull);
      expect(io.writes, isEmpty);
    }),
  );

  for (final reason in [
    'deleted',
    'smaller',
    'unrelated',
    'revised',
    'gap',
    'missing count',
    'other cursor',
  ]) {
    testWidgets(
      'passive slots never survive $reason coverage',
      (t) => exercise(t, () async {
        if (reason == 'gap') {
          w.session.timeline = TimelineWindow(w.messages, {_group(1)['key']});
        }
        io.messages.removeRange(1, io.messages.length);
        if (reason == 'revised') {
          io.messages[0] = {...io.messages.first, 'version': 'd' * 24};
        }
        if (reason != 'deleted') {
          io.messages.add({
            ..._group(8, count: reason == 'smaller' ? 34 : 35),
            if (reason == 'unrelated') 'turnId': 'another',
            if (reason == 'missing count') 'processCount': null,
            if (reason == 'other cursor') 'processCursor': 'unknown',
          });
        }
        io.messages.add({
          'key': 'incoming',
          'turnId': _turn,
          'turnStatus': 'completed',
          'role': 'assistant',
          'kind': 'agentMessage',
          'phase': 'final_answer',
          'version': 'f' * 24,
          'text': '新内容',
        });
        w.hideWindow();
        await t.pump();
        final rows = w.launchReading!.mountedRows!;
        expect(rows.where((r) => r['slot'] == true), isEmpty);
        expect(rows.last['text'], '新内容');
        expect(io.writes, isEmpty);
      }),
    );
  }
}
