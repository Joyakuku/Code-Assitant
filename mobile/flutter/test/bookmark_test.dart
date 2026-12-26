import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

class History extends Fixture {
  int count = 0;
  bool cycle = false;
  Json overrides = {};
  Completer<void>? barrier;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final q = Uri.parse(path).queryParameters;
    if (q['mode'] != 'older') return super.request(path, body);
    count++;
    final index = q['before'] == 'older-key' ? 1 : int.parse(q['before']!);
    await barrier?.future;
    return {
      'before': cycle && index == 2 ? 'older-key' : '${index + 1}',
      'rows': [
        {
          'key': 'old-$index',
          'version': 'v1',
          'role': 'user',
          'text': '记录 $index',
        },
      ],
      ...overrides,
    };
  }
}

void main() {
  late Workbench w;
  late History io;
  late ProviderContainer store;
  setUp(() async {
    io = History();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
  });
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });
  Future<void> start(int index, {String version = 'v1'}) async {
    io.vault['reading:${w.draftKey}'] = ReadingPosition(
      'old-$index',
      version,
      12,
    ).encoded;
    await w.open(w.selected!);
    for (int i = 0; i < 20 && w.seeking; i++) {
      await Future<void>.value();
    }
  }

  test(
    'opening a chat automatically restores a nearby historical page without writes',
    () async {
      await start(2);
      expect(io.count, 2);
      expect(w.navigation, 1);
      expect(w.location!.offset, 12);
      expect(w.seeking, isFalse);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'automatic and explicit reads have separate bounds and resume from cursor',
    () async {
      await start(15);
      expect(io.count, 3);
      expect(await w.seekBookmark(), isFalse);
      expect(io.count, 13);
      expect(await w.seekBookmark(), isTrue);
      expect(io.count, 15);
      expect(w.navigation, 1);
    },
  );
  test(
    'changed message, foreign account, wrong cwd and loops never jump',
    () async {
      await start(1, version: 'old-version');
      expect(w.navigation, 0);
      expect(io.count, 1);
      for (final value in [
        {'draftAccountIdentity': 'other'},
        {
          'meta': {'cwd': '/wrong'},
        },
        {
          'rows': [
            {'key': 'old-1'},
            {'key': 'old-1'},
          ],
        },
      ]) {
        io.overrides = value;
        await start(1);
        expect(w.messages.any((r) => r['key'] == 'old-1'), isFalse);
        if (value.containsKey('rows')) {
          expect(w.error, '无法加载更早的消息');
          expect(w.view, isNotNull);
        } else {
          expect(w.error, '会话身份或读取权限已变化，请重新选择');
          expect(w.view, isNull);
          expect(w.messages, isEmpty);
          expect(w.canSubmit, isFalse);
          expect(w.launchReading, isNull);
          expect(io.writes, isEmpty);
          io.overrides = {};
          await w.open(w.chats.first);
        }
      }
      io.overrides = {};
      io.cycle = true;
      io.count = 0;
      await start(3);
      expect(w.navigation, 0);
      expect(io.count, 2);
    },
  );
  test(
    'cancellation while a page is in flight leaves the user in control',
    () async {
      io.barrier = Completer<void>();
      await start(1);
      expect(w.seeking, isTrue);
      w.cancelSeek();
      io.barrier!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(w.navigation, 0);
      expect(io.count, 1);
      expect(w.seeking, isFalse);
    },
  );
  test(
    'switching conversation rejects delayed history and navigation',
    () async {
      io.barrier = Completer<void>();
      await start(1);
      await w.open(w.chats.last);
      io.barrier!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(w.location, isNull);
      expect(w.navigation, 0);
      expect(w.messages.any((r) => r['key'] == 'old-1'), isFalse);
    },
  );
  testWidgets('stop after ten pages and continue only after a tap', (t) async {
    await start(15);
    final initialCount = io.count;
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    for (final f in [find.byTooltip('搜索对话内容'), find.text('跨页查找上次阅读位置')]) {
      await t.tap(f);
      await t.pumpAndSettle();
    }
    expect(io.count, initialCount + 10);
    expect(w.navigation, 0);
    expect(find.text('跨页未找到原位置'), findsOneWidget);
    await t.tap(find.text('继续查找'));
    await t.pumpAndSettle();
    expect(io.count, 15);
    expect(w.navigation, 1);
    expect(find.text('记录 15').hitTestable(), findsOneWidget);
    expect(io.writes, isEmpty);
    await w.disconnect();
  });
  testWidgets(
    'search resumes the bounded scan and returns to the selected line',
    (t) async {
      await start(5);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      for (final f in [find.byTooltip('搜索对话内容'), find.text('跨页查找上次阅读位置')]) {
        await t.tap(f);
        await t.pumpAndSettle();
      }
      expect(io.count, 5);
      expect(w.navigation, 1);
      expect(find.text('记录 5').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      await w.disconnect();
    },
  );
}
