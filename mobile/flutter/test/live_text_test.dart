import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/live_text.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'fixture.dart';
import 'side_fixture.dart';

const prefix = '当前正文';
const tail =
    '这是第一段新增的说明，包含一组表情 👨‍👩‍👧‍👦 和带有组合符号的 é。现在检查消息追加时，滚动位置和复制结果是否正确。';
const sample = prefix + tail;
Json message(String text) => {
  'key': 'reply',
  'turnId': 't',
  'role': 'assistant',
  'turnStatus': 'inProgress',
  'text': text,
};

void main() {
  for (final entry in <String, dynamic>{
    'kind': 'plan',
    'role': 'user',
    'truncated': true,
    'turnError': true,
    'interaction': 'response',
    'turnCompletionKnown': false,
    'turnId': 'history',
    'turnStatus': 'failed',
    'key': '',
    'attachments': [
      <String, dynamic>{'name': 'a.png'},
    ],
  }.entries) {
    test(
      'ineligible ${entry.key}',
      () => expect(
        liveCandidate({...message(sample), entry.key: entry.value}),
        isFalse,
      ),
    );
  }
  Widget host(
    String text, {
    bool follow = true,
    bool reduced = false,
    bool accessible = false,
    bool arrival = false,
    Json extra = const {},
  }) => MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(
        disableAnimations: reduced,
        accessibleNavigation: accessible,
      ),
      child: SingleChildScrollView(
        child: StreamingProse(
          row: {...message(text), ...extra},
          text: text,
          follow: follow,
          arrival: arrival,
          render: (s) => Text(s),
        ),
      ),
    ),
  );
  for (final text in [
    'hello',
    '````dart\n```\n\n$sample',
    '```dart\n```nested\n\n$sample',
    '<details>\n\n$sample',
    r'\('
        '\n\n$sample',
    'a' * 8193,
    '**加粗部分保持完整**',
    r'$$x+y$$',
    '- 不可分割的列表条目',
    '[长链接](https://site.test/path)',
    '1. 检查目录与文件',
    'https://site.test',
    '```dart\n\n$sample',
    'x|y|z|x|y|z',
    '~~格式化内容~~',
    '<proposed_plan>$sample',
    '正文\n    缩进代码片段',
    '联系人 user@mail.test',
  ].indexed) {
    testWidgets(
      'structured or tiny content ${text.$1} in a historical snapshot goes straight to the reader',
      (t) async {
        await t.pumpWidget(host(text.$2, arrival: false));
        expect(find.text(text.$2), findsOneWidget);
      },
    );
  }
  testWidgets('a long paragraph is never split by a presentation deadline', (
    t,
  ) async {
    await t.pumpWidget(host(prefix));
    await t.pumpWidget(host(sample));
    expect(find.text(prefix), findsOneWidget);
    await t.pump(const Duration(milliseconds: 60));
    await t.pumpWidget(host(sample + tail));
    expect(find.text(prefix), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    expect(find.text(prefix), findsOneWidget);
    await t.pumpWidget(host('$sample$tail\n\n未完'));
    expect(find.text('$sample$tail\n\n'), findsOneWidget);
    await t.pumpWidget(host('改写后的另一条消息'));
    expect(find.text('改写后的另一条消息'), findsOneWidget);
  });
  testWidgets(
    'paragraph, closed fence and final text publish without playback',
    (t) async {
      await t.pumpWidget(host(sample, arrival: true));
      expect(find.text(sample), findsNothing);
      for (final end in ['\n\n正文', '\n```dart\nreturn 1;\n```\n']) {
        await t.pumpWidget(host(sample));
        await t.pumpWidget(host(sample + end));
        expect(
          find.text(end.endsWith('正文') ? '$sample\n\n' : sample + end),
          findsOneWidget,
        );
      }
      final full = sample + '👨‍👩‍👧‍👦🇨🇳é👍🏽🌙' * 60;
      await t.pumpWidget(host(sample));
      await t.pumpWidget(host(full, extra: {'turnStatus': 'completed'}));
      expect(find.text(full), findsOneWidget);
    },
  );
  testWidgets('stream keeps the first paragraph parser and its state', (
    t,
  ) async {
    Future<void> show(String value) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatBody(
            row: message(value),
            text: value,
            follow: true,
            arrival: false,
            fontSize: 16,
          ),
        ),
      ),
    );
    await show(prefix);
    final first = find.byType(MarkdownBody).first;
    final initial = t.widget(first), state = t.state(first);
    await show('$prefix\n\n$tail\n\n');
    expect(find.byType(MarkdownBody), findsNWidgets(2));
    expect(t.state(first), same(state));
    expect(t.widget(first), same(initial));
    await show('$prefix\n\n$tail\n\n$tail$tail\n\n');
    await t.pump(const Duration(milliseconds: 80));
    expect(t.widget(first), same(initial));
    expect(find.text(tail + tail, findRichText: true), findsWidgets);
  });
  for (final reason in [
    'reduced',
    'accessibility',
    'readback',
    'phase',
    'key',
    'turnId',
    'completed',
    'error',
  ]) {
    testWidgets(
      '$reason cancels remaining presentation and keeps the full source',
      (t) async {
        await t.pumpWidget(host(prefix));
        await t.pumpWidget(host(sample));
        expect(find.text(prefix), findsOneWidget);
        await t.pumpWidget(
          host(
            sample,
            follow: reason != 'readback',
            reduced: reason == 'reduced',
            accessible: reason == 'accessibility',
            extra: {
              if (['phase', 'key', 'turnId'].contains(reason))
                reason: 'another',
              if (reason == 'completed') 'turnStatus': 'completed',
              if (reason == 'error') 'turnError': true,
            },
          ),
        );
        final visible = ['reduced', 'accessibility'].contains(reason)
            ? prefix
            : sample;
        expect(find.text(visible), findsOneWidget);
        await t.pump(const Duration(milliseconds: 400));
        expect(find.text(visible), findsOneWidget);
      },
    );
  }
  for (final kind in ['markdown', 'code', 'question']) {
    testWidgets(
      'selecting $kind holds the main chat while the live reply grows',
      (t) async {
        final io = Fixture()..active = true;
        io.messages
          ..clear()
          ..addAll([
            {
              'key': 'q',
              'role': 'user',
              'text': 'Question text',
              'turnId': 't',
            },
            {
              'key': 'code',
              'role': 'assistant',
              'turnId': 't',
              'text': '```dart\nint result = 5;\n```',
            },
            message(prefix),
          ]);
        final store = ProviderContainer(
          overrides: [transportProvider.overrideWithValue(io)],
        );
        final w = store.read(workbenchProvider);
        await w.connect(machine);
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: store,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        final selected = switch (kind) {
          'markdown' => find.text(prefix, findRichText: true),
          'question' => find.text('Question text'),
          _ => find.descendant(
            of: find.byType(CodeBlock),
            matching: find.byType(SelectableText),
          ),
        };
        await t.longPress(selected.first);
        await t.pumpAndSettle();
        expect(find.byTooltip('回到底部'), findsOneWidget);
        final scroll = t
            .widget<CustomScrollView>(
              find
                  .descendant(
                    of: find.byType(Conversation),
                    matching: find.byType(CustomScrollView),
                  )
                  .first,
            )
            .controller!;
        final at = scroll.offset;
        io.messages.last = message(prefix + tail * 30);
        await w.refresh();
        await t.pump();
        expect(w.messages.last['text'], prefix + tail * 30);
        expect(scroll.offset, closeTo(at, 1));
        final selectedField = t
            .widgetList<EditableText>(find.byType(EditableText))
            .singleWhere((e) => !e.controller.selection.isCollapsed);
        if (kind == 'markdown') expect(selectedField.controller.text, prefix);
        expect(scroll.position.extentAfter, greaterThan(100));
        expect(find.byTooltip('回到底部'), findsOneWidget);
        await t.tap(find.byTooltip('回到底部'));
        await t.pumpAndSettle();
        expect(scroll.position.extentAfter, lessThan(1));
        expect(find.byTooltip('回到底部'), findsNothing);
        await t.pumpWidget(const SizedBox.shrink());
        store.dispose();
        await io.events.close();
      },
    );
  }
  testWidgets(
    'workbench refresh coalesces the tail, defers reply actions and follows the stream',
    (t) async {
      final io = Fixture()..active = true;
      io.messages
        ..clear()
        ..add(message(prefix));
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      final updated = prefix + tail * 12;
      io.messages.last = message(updated);
      await w.refresh();
      await t.pump();
      expect(find.text(updated, findRichText: true), findsNothing);
      expect(w.messages.last['text'], updated);
      expect(find.byTooltip('引用到草稿'), findsNothing);
      expect(find.byTooltip('复制'), findsNothing);
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text(updated, findRichText: true), findsNothing);
      io.messages.last = message('$updated\n\n');
      await w.refresh();
      await t.pumpAndSettle();
      expect(find.text(updated, findRichText: true), findsWidgets);
      final scroll = t
          .widget<CustomScrollView>(
            find
                .descendant(
                  of: find.byType(Conversation),
                  matching: find.byType(CustomScrollView),
                )
                .first,
          )
          .controller!;
      expect(scroll.position.extentAfter, lessThan(1));
      await t.pumpWidget(const SizedBox.shrink());
      store.dispose();
      await io.events.close();
    },
  );
  testWidgets(
    'covered page resumes with full text, no late frames after route or account change',
    (t) async {
      await t.pumpWidget(host(prefix));
      await t.pumpWidget(host(sample));
      final nav = Navigator.of(t.element(find.byType(StreamingProse)));
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('详情')),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(find.text(sample, skipOffstage: false), findsOneWidget);
      await t.pumpAndSettle();
      nav.pop();
      await t.pumpAndSettle();
      expect(find.text(sample), findsOneWidget);
      await t.pumpWidget(host(sample + tail));
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 1));
      expect(t.takeException(), isNull);
    },
  );
  test('arrival requires a matching live turn, generation and owner', () async {
    final io = Fixture()..active = true;
    final w = Workbench(io);
    await w.connect(machine);
    final view = w.view!;
    final tracker = TailTracker();
    final q = {'key': 'q', 'turnId': 't', 'role': 'user'};
    final messages = [q, message(sample)];
    for (final change in ['none', 'owner', 'turn', 'generation', 'idle']) {
      view.meta['status'] = 'active';
      view.meta['owner'] = 'initial';
      obj(view.meta['liveActivity'])['turnId'] = 't';
      tracker.update(view, [q], 1);
      if (change == 'owner') view.meta['owner'] = 'other';
      if (change == 'turn') {
        obj(view.meta['liveActivity'])['turnId'] = 'another';
      }
      if (change == 'idle') view.meta['status'] = 'idle';
      expect(
        tracker.update(view, messages, change == 'generation' ? 2 : 1),
        change == 'none',
      );
      expect(tracker.canAnimate, change == 'none');
    }
    w.dispose();
    await io.events.close();
  });
  for (final id in [SideFixture.saved, SideFixture.temporary]) {
    testWidgets('side follows new paragraphs with intermediate frames $id', (
      t,
    ) async {
      final io = SideFixture()..live = true;
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
        await io.ledger.events.close();
      });
      for (var i = 0; i < 10; i++) {
        io.sent.add({...message('第$i段'), 'key': 'note-$i', 'turnId': io.turn});
      }
      await w.connect(machine);
      final space = SideSpace(w);
      final reader = SideReader(space, (await space.directory()).find(id)!);
      await t.pumpWidget(MaterialApp(home: SideConversation(reader)));
      await t.pumpAndSettle();
      final list = find.byType(CustomScrollView).first;
      final position = t.widget<CustomScrollView>(list).controller!.position;
      expect(position.extentAfter, lessThan(1));
      final last = find.text('第9段', findRichText: true);
      final y = t.getTopLeft(last).dy;
      final composer = find.byType(TextField).last;
      final rect = t.getRect(composer);
      io.sent.add({...message('${tail * 4}\n\n'), 'turnId': io.turn});
      await t.pump(const Duration(seconds: 3));
      await t.pump();
      expect(reader.messages.last['text'], '${tail * 4}\n\n');
      expect(t.getTopLeft(last).dy, closeTo(y, .01));
      expect(position.extentAfter, greaterThan(1));
      await t.pump();
      await t.pump(const Duration(milliseconds: 65));
      expect(t.getTopLeft(last).dy, lessThan(y));
      expect(position.extentAfter, greaterThan(1));
      expect(t.getRect(composer), rect);
      await t.pumpAndSettle();
      expect(position.extentAfter, lessThan(1));
      expect(t.getRect(composer), rect);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    });
  }
  for (final target in ['user', 'markdown', 'code']) {
    testWidgets(
      'side $target selection pauses the side only and protects the root draft',
      (t) async {
        final io = SideFixture()..live = true;
        if (target != 'user') {
          io.sent.add({
            ...message(
              target == 'markdown' ? prefix : '```dart\nint count = 2;\n```',
            ),
            'turnId': io.turn,
            'key': 'old-text',
          });
        }
        final w = Workbench(io);
        await w.connect(machine);
        await w.edit('主聊草稿');
        final space = SideSpace(w);
        final reader = SideReader(
          space,
          (await space.directory()).find(SideFixture.saved)!,
        );
        await t.pumpWidget(MaterialApp(home: SideConversation(reader)));
        await t.pumpAndSettle();
        await t.longPress(switch (target) {
          'user' => find.text('缓存放在内存还是磁盘里更合适？'),
          'markdown' => find.text(prefix, findRichText: true).first,
          _ =>
            find
                .descendant(
                  of: find.byType(CodeBlock),
                  matching: find.byType(SelectableText),
                )
                .first,
        });
        await t.pumpAndSettle();
        expect(find.byTooltip('回到底部'), findsOneWidget);
        io.sent.add({...message(tail * 14), 'turnId': io.turn});
        await t.pump(const Duration(seconds: 3));
        await t.pumpAndSettle();
        expect(reader.messages.last['text'], tail * 14);
        expect(find.byTooltip('回到底部'), findsOneWidget);
        expect(w.draft, '主聊草稿');
        expect(w.selected?.id, first);
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox.shrink());
        w.dispose();
        await io.events.close();
        await io.ledger.events.close();
      },
    );
  }
}
