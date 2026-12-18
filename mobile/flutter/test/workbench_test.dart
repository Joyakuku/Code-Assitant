import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

void main() {
  test('only HTTPS Serve root on 443', () {
    expect(serveHost('$machine:443/'), 'studio.demo.ts.net');
    for (final value in [
      'http://studio.demo.ts.net',
      'https://127.0.0.1',
      '$machine:444',
      '$machine/api/auth',
      '$machine?next=x',
      '$machine#x',
      'https://u@studio.demo.ts.net',
      'https://demo.com',
      'https://-studio.demo.ts.net',
      'https://studio.demo-.ts.net',
    ]) {
      expect(() => serveHost(value), throwsFormatException);
    }
  });
  group('protocol', () {
    late Fixture io;
    late Workbench w;
    setUp(() async {
      io = Fixture();
      w = Workbench(io);
      await w.connect(machine);
      expect(w.view, isNotNull);
    });
    tearDown(() async {
      w.dispose();
      await io.events.close();
    });
    test('passive history, pagination and isolation', () async {
      await w.older();
      expect(w.messages.first['key'], 'older');
      await w.edit('草稿');
      await w.open(w.chats.last);
      expect(w.draft, isEmpty);
      await w.open(w.chats.first);
      expect(w.draft, '草稿');
      expect(io.writes, isEmpty);
      await w.choose(w.api.entries[1]);
      expect(w.draft, isEmpty);
      expect(io.calls.last, contains('host=codex%3A'));
      await w.choose(w.api.entries.last);
      expect(io.calls.last, contains('/deepseek/sync?sessionId='));
    });
    test(
      'DeepSeek top-level controls, model identity, stop and answers',
      () async {
        await w.choose(w.api.entries.last);
        final model = await w.api.models(w.view!);
        expect(model['models'], isNotEmpty);
        await w.act(w.view!, 'settings', {
          'model': 'deepseek/model',
          'effort': 'high',
        });
        expect(io.bodies.last['modelCatalogIdentity'], 'catalog-identity');
        io.active = true;
        await w.refresh();
        await w.act(w.view!, 'stop');
        expect(io.writes.last, endsWith('/deepseek/stop'));
        io.question = true;
        await w.refresh();
        expect(w.view!.cards.single['id'], 'question');
        await w.act(w.view!, 'respond', {
          'requestId': 'question',
          'response': {
            'answers': {
              'q1': {
                'answers': ['默认'],
              },
            },
          },
        });
        expect(io.bodies.last['answers']['q1']['answers'], ['默认']);
        expect(io.bodies.last['sessionId'], first);
        io.question = false;
        io.approval = true;
        await w.refresh();
        expect(w.view!.cards.single['params']['reason'], 'test');
        await w.act(w.view!, 'respond', {
          'requestId': 'req',
          'response': {'decision': 'decline'},
        });
        expect(io.bodies.last['decision'], 'decline');
      },
    );
    test('directory became read only before dispatch', () async {
      await w.edit('test');
      io.readOnly = true;
      await w.act(w.view!, 'send');
      expect(io.writes, isEmpty);
      expect(w.view, isNull);
    });
    test('receipt after stream update is accepted once', () async {
      await w.edit('test');
      io.receipt = Completer<void>();
      final sent = w.act(w.view!, 'send');
      await Future<void>.delayed(Duration.zero);
      expect(io.writes, hasLength(1));
      io.active = true;
      await w.refresh();
      io.receipt!.complete();
      await sent;
      expect(w.pending, isEmpty);
      expect(w.draft, isEmpty);
    });
    test(
      'offline refresh and reconnect restore draft without writing',
      () async {
        await w.edit('保存');
        io.offline = true;
        await w.refresh();
        expect(w.error, isNotEmpty);
        io.offline = false;
        await w.reconnect();
        expect(w.draft, '保存');
        expect(io.subscriptions, 2);
        expect(io.writes, isEmpty);
      },
    );
    test('ignore late reading', () async {
      final barrier = io.hold = Completer<void>();
      final firstRead = w.refresh(directory: false);
      await w.open(w.chats[1]);
      barrier.complete();
      await firstRead;
      expect(w.view!.chat.id, second);
    });
    test('one POST even when double tapping and receipt is lost', () async {
      await w.edit('test');
      io.lose = true;
      await Future.wait([w.act(w.view!, 'send'), w.act(w.view!, 'send')]);
      expect(io.writes, hasLength(1));
      expect(w.pending, isNotEmpty);
      await w.disconnect();
      await w.connect(machine);
      await w.act(w.view!, 'send');
      expect(io.writes, hasLength(1));
      expect(w.draft, 'test');
    });
    test('account and approval changes invalidate writes', () async {
      io.approval = true;
      await w.refresh();
      final s = w.view!;
      io.version = 'f' * 24;
      await w.act(s, 'respond', {
        'requestId': 'req',
        'version': s.cards.first['version'],
        'response': {'decision': 'accept'},
      });
      expect(io.writes, isEmpty);
      io.approval = false;
      await w.refresh();
      await w.edit('test');
      io.account = 'b' * 64;
      await w.act(w.view!, 'send');
      expect(io.writes, isEmpty);
      expect(w.view, isNull);
    });
    test('desktop, cli and DeepSeek receipt routes', () async {
      for (final entry in w.api.entries) {
        await w.choose(entry);
        await w.edit('test');
        await w.act(w.view!, 'send');
        expect(w.draft, isEmpty);
        expect(io.writes.last, contains('delivery?'));
        expect(w.pending, isEmpty);
      }
      expect(io.writes, hasLength(3));
    });
    test('create, model, interrupt and approve', () async {
      await w.create(w.entry!, 'local|independent', 'test');
      expect(w.selected!.id, second);
      final catalog = await w.api.models(w.view!);
      await w.act(w.view!, 'settings', {
        'catalog': catalog['catalog'],
        'model': 'GPT-5',
        'effort': 'low',
      });
      io.active = true;
      await w.refresh();
      await w.act(w.view!, 'stop');
      io.approval = true;
      await w.refresh();
      await w.act(w.view!, 'respond', {
        'requestId': 'req',
        'version': io.version,
        'response': {'decision': 'accept'},
      });
      expect(io.writes, hasLength(4));
      expect(w.pending, isEmpty);
    });
  });
  testWidgets('phone, stream while reading, drawer and wide layout', (
    tester,
  ) async {
    final io = Fixture();
    for (var i = 0; i < 60; i++) {
      io.messages.insert(0, {'key': 'u$i', 'role': 'user', 'text': '第 $i 条消息'});
    }
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [transportProvider.overrideWithValue(io)],
        child: const AssistantApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), machine);
    await tester.tap(find.text('连接电脑'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('发送'), findsOneWidget);
    await tester.drag(
      find.byType(CustomScrollView).first,
      const Offset(0, 440),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('回到底部'), findsOneWidget);
    io.messages.add({'role': 'assistant', 'key': 'more', 'text': '实时回复'});
    io.events.add(null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.byTooltip('回到底部'), findsOneWidget);
    await tester.tap(find.byTooltip('回到底部'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('对话列表'));
    await tester.pumpAndSettle();
    expect(find.text('搜索项目或对话'), findsOneWidget);
    tester.view.physicalSize = const Size(1100, 720);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
