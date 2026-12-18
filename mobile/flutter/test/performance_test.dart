import 'dart:async';
import 'dart:convert';
import 'dart:ui' show FrameTiming;
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/ui_timing.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'project_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('sampling is opt-in, bounded and cleared on disable', () {
    final log = UiTiming();
    expect(log.start(Surface.drawer), isNull);
    log.enable(true);
    addTearDown(() => log.enable(false));
    final visit = log.start(Surface.drawer, waiting: true)!;
    final start = visit.start;
    log.record([
      FrameTiming(
        vsyncStart: start,
        buildStart: start,
        buildFinish: start + 50000,
        rasterStart: start + 50000,
        rasterFinish: start + 51000,
        rasterFinishWallTime: 0,
      ),
    ]);
    expect(visit.feedback, 51000);
    expect(log.summary().single, contains('100.0%'));
    expect(UiTiming.p95(List.generate(20, (i) => (i + 1) * 1000)), '19.0');
    for (int i = 0; i < 100; i++) {
      log.start(Surface.drawer, waiting: true);
    }
    expect(log.visits.length, 96);
    expect(log.visits.last.first, isFalse);
    log.clear();
    expect(log.start(Surface.drawer, waiting: true)!.first, isTrue);
    log.enable(false);
    expect(log.summary(), isEmpty);
  });

  test(
    'only transient edits coalesce, before read and CAS in FIFO order',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      final port = PrivateTransport();
      messenger.setMockMethodCallHandler(PrivateTransport.channel, (
        call,
      ) async {
        calls.add(
          call.method == 'save'
              ? 'save ${call.arguments['name']} ${call.arguments['value']}'
              : call.method,
        );
        if (call.method == 'readEditor') {
          return {'draft:a': 'b', 'pending:a': null};
        }
        return true;
      });
      addTearDown(
        () =>
            messenger.setMockMethodCallHandler(PrivateTransport.channel, null),
      );
      final one = port.queueEdit('draft:a', 'a');
      final two = port.queueEdit('draft:a', 'b');
      final other = port.queueEdit('draft:b', 'c');
      expect(calls, isEmpty);
      expect(await port.readEditor(['draft:a', 'pending:a']), {
        'draft:a': 'b',
        'pending:a': null,
      });
      await Future.wait([one, two, other]);
      final three = port.queueEdit('draft:a', 'd');
      await port.replaceDraft({'draft:a': 'd'}, {'draft:a': null});
      await three;
      expect(calls, [
        'save draft:a b',
        'save draft:b c',
        'readEditor',
        'save draft:a d',
        'replaceDraft',
      ]);
      await expectLater(
        port.readEditor(['draft:a', 'pending:b']),
        throwsStateError,
      );
    },
  );

  test(
    'queued errors reach every waiter and later edits remain independent',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final port = PrivateTransport();
      var failed = true;
      messenger.setMockMethodCallHandler(PrivateTransport.channel, (
        call,
      ) async {
        if (failed) throw PlatformException(code: 'disk');
        return true;
      });
      addTearDown(
        () =>
            messenger.setMockMethodCallHandler(PrivateTransport.channel, null),
      );
      final writes = [
        for (final text in ['x', 'y'])
          expectLater(
            port.queueEdit('draft:a', text),
            throwsA(isA<PlatformException>()),
          ),
      ];
      port.flushEdits();
      await Future.wait(writes);
      failed = false;
      await port.queueEdit('draft:a', 'ok');
    },
  );

  test(
    'large response decoding preserves Unicode and rejects malformed JSON',
    () async {
      final data = '项目😀' * 35000;
      expect(await decodeResponse(utf8.encode(jsonEncode({'value': data}))), {
        'value': data,
      });
      await expectLater(
        decodeResponse(utf8.encode('x' * 150000)),
        throwsFormatException,
      );
    },
  );

  test(
    'overlapping directory reads verify separately and expire on completion',
    () async {
      final io = ProjectFixture();
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
      });
      await w.connect(machine);
      final reader = ProjectReader(w);
      const query = ProjectQuery(ProjectTool.files);
      io.calls.clear();
      io.wait = Completer<void>();
      final reads = Future.wait([reader.read(query), reader.read(query)]);
      await Future<void>.delayed(Duration.zero);
      io.wait!.complete();
      final results = await reads;
      expect(io.calls.where((p) => p == '/api/auth').length, 2);
      expect(io.calls.where((p) => p.contains('/workspace')).length, 1);
      results.first.items.clear();
      expect(results.last.items, isNotEmpty);
      await reader.read(query);
      expect(io.calls.where((p) => p.contains('/workspace')).length, 2);
      expect(io.writes, isEmpty);
    },
  );

  testWidgets(
    'typing leaves the 1000-row timeline intact and streaming respects scrollback',
    (t) async {
      final io = Fixture()..active = true;
      io.messages
        ..clear()
        ..addAll(
          List.generate(
            1000,
            (i) => {
              'role': 'assistant',
              'key': 'k$i',
              'text': '行 $i · 正文 **内容**',
            },
          ),
        );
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
      expect(w.messages.length, 1000);
      final timeline = find.descendant(
        of: find.byType(Conversation),
        matching: find.byType(CustomScrollView),
      );
      final old = t.widget<CustomScrollView>(timeline);
      await w.edit('draft');
      await t.pump();
      expect(t.widget<CustomScrollView>(timeline), same(old));
      await t.drag(timeline, const Offset(0, 320));
      await t.pumpAndSettle();
      expect(find.byTooltip('回到底部'), findsOneWidget);
      final offset = old.controller!.offset;
      for (int i = 1; i <= 5; i++) {
        io.messages.last = {...io.messages.last, 'text': '流式回复' * i};
        await w.refresh(directory: false);
        await t.pump(const Duration(milliseconds: 80));
        expect(old.controller!.offset, closeTo(offset, 1));
      }
      await t.pumpWidget(const SizedBox.shrink());
      store.dispose();
      await io.events.close();
    },
  );
}
