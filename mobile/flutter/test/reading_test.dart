import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

class Library extends Fixture {
  Completer<void>? searchWait, bodyWait;
  bool changed = false, repeat = false;
  final directory = List<Json>.generate(
    225,
    (i) => {
      'id': i == 0
          ? first
          : i == 224
          ? second
          : '33333333-3333-4333-8333-${i.toString().padLeft(12, "0")}',
      'title': i == 224 ? '库存查找' : '历史 $i',
      'cwd': '/demo/Atlas',
    },
  );
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    if (uri.path == '/api/sessions' && body == null) {
      calls.add(path);
      final query = q['q'] ?? '';
      if (query == '历史 9') await searchWait?.future;
      return {
        'complete': true,
        'sessions': directory
            .where((r) => str(r['title']).contains(query))
            .take(int.parse(q['offset']!) + 101)
            .where((r) => q['member'] == null || r['id'] == q['member'])
            .toList(),
      };
    }
    if (q['mode'] == 'body') {
      await bodyWait?.future;
      final offset = int.parse(q['offset']!);
      return {
        'key': q['key'],
        'version': changed ? 'f' * 24 : version,
        'offset': offset,
        'bodyLength': 4,
        'text': offset == 0 ? '🙂好' : '完成',
        'next': offset == 0 ? 2 : null,
      };
    }
    if (q['mode'] == 'process') {
      final earlier = q.containsKey('before') && !repeat;
      return {
        'rows': [
          {'key': earlier ? 'step1' : 'step2', 'text': '命令输出'},
        ],
        'previous': earlier ? null : 'step2',
        'hasEarlier': !earlier,
        'next': earlier ? 'step1' : null,
        'hasMore': earlier,
      };
    }
    return super.request(path, body);
  }
}

void main() {
  late Workbench w;
  bool ownedByWidget = false;
  late Library io;
  setUp(() async {
    io = Library();
    ownedByWidget = false;
    io.messages.add({
      'role': 'user',
      'text': '🙂',
      'key': 'detail',
      'version': io.version,
      'truncated': true,
    });
    w = Workbench(io);
    await w.connect(machine);
  });
  tearDown(() async {
    if (!ownedByWidget) w.dispose();
    await io.events.close();
  });
  test(
    'cumulative directory, search and restore beyond first window',
    () async {
      expect(w.chats, hasLength(100));
      await Future.wait([w.loadMoreChats(), w.loadMoreChats()]);
      expect(w.chats, hasLength(200));
      expect(io.calls.where((p) => p.endsWith('offset=100')), hasLength(1));
      await w.loadMoreChats();
      expect(w.chats, hasLength(225));
      expect(w.moreChats, isFalse);
      await w.open(w.chats.last);
      await w.reconnect();
      expect(w.selected?.id, second);
      await w.refresh();
      expect(w.selected?.id, second);
      expect(io.calls, contains(contains('offset=9900&member=$second')));
      expect(io.writes, isEmpty);
      await w.edit('test');
      await w.act(w.view!, 'send');
      expect(io.writes, hasLength(1));
      io.directory.removeLast();
      await w.refresh();
      expect(w.view, isNull);
    },
  );
  test('Unicode body pagination verifies key, version and length', () async {
    final r = Reading(w, w.messages.last);
    final part = await r.body(r.root, 0, null);
    expect(part['next'], 2);
    expect(
      (await r.body(r.root, part['next'], part['bodyLength']))['text'],
      '完成',
    );
    await expectLater(r.body(r.root, 2, 7), throwsStateError);
    io.changed = true;
    await expectLater(r.body(r.root, 2, 4), throwsStateError);
  });
  test('late body cannot cross a session change', () async {
    final r = Reading(w, w.messages.last);
    io.bodyWait = Completer<void>();
    final loading = r.body(r.root, 0, null);
    await w.open(w.chats[1]);
    io.bodyWait!.complete();
    await expectLater(loading, throwsStateError);
    expect(io.writes, isEmpty);
  });
  test(
    'running process begins at tail and rejects a repeated cursor',
    () async {
      final r = Reading(w, w.messages[1]);
      final last = await r.process();
      final head = await r.process(previous: last['previous']);
      expect(head['next'], 'step1');
      expect((await r.process(next: head['next']))['previous'], 'step2');
      io.repeat = true;
      await expectLater(r.process(previous: 'step2'), throwsStateError);
    },
  );
  testWidgets(
    'remote search ignores an older reply and opens the correct conversation',
    (tester) async {
      io.searchWait = Completer<void>();
      ownedByWidget = true;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [workbenchProvider.overrideWith((ref) => w)],
          child: const AssistantApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('对话列表'));
      await tester.pumpAndSettle();
      final search = find.widgetWithText(TextField, '搜索项目或对话');
      await tester.enterText(search, '历史 9');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.enterText(search, '库存');
      await tester.pump(const Duration(milliseconds: 350));
      io.searchWait!.complete();
      await tester.pumpAndSettle();
      expect(find.text('历史 9'), findsNothing);
      await tester.tap(find.text('库存查找'));
      await tester.pumpAndSettle();
      expect(w.selected?.id, second);
      expect(io.writes, isEmpty);
      await tester.tap(find.text('展开正文'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('继续加载正文'));
      await tester.pumpAndSettle();
      expect(find.text('完成'), findsOneWidget);
      expect(find.textContaining('继续加载正文'), findsNothing);
      await w.disconnect();
    },
  );
}
