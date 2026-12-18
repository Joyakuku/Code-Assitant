import 'package:code_assistant/answer_controls.dart';
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/message_header.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/reply_files.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixture.dart';
import 'reply_fixture.dart';

// Widget tests exercise the real metadata checks. Byte verification runs
// in reply_test.dart and on the emulator, outside the fake timer zone.
class _TextSource extends ReplySource {
  _TextSource(super.reading, super.file);
  @override
  Future<Uint8List> preview(ReplyInfo info) async =>
      Uint8List.fromList([97, 10, 98]);
}

void main() {
  final today = DateTime(2026, 12, 18, 14, 30);
  for (final (date, label) in [
    (DateTime(2026, 12, 18, 3, 7), '03:07'),
    (DateTime(2026, 1, 1, 22, 40), '1月1日 22:40'),
    (DateTime(2024, 2, 29, 17, 5), '2024年2月29日 17:05'),
  ]) {
    test('local message clock $label', () {
      expect(messageClock(date.millisecondsSinceEpoch, now: today), label);
      expect(messageClock(date.toUtc().toIso8601String(), now: today), label);
      final withZone = date
          .toUtc()
          .add(const Duration(hours: 8))
          .toIso8601String()
          .replaceFirst('Z', '+08:00');
      expect(messageClock(withZone, now: today), label);
    });
  }
  for (final bad in <Object?>[
    null,
    '',
    true,
    0,
    -1,
    double.infinity,
    double.nan,
    8640000000000001,
    '1700000000000',
    '2026-03-01',
    '2026-12-18T01:00:00',
    '2026-02-29T05:23:00Z',
    '2026-00-01T22:00:00Z',
    '2026-12-01T25:00Z',
    '2026-12-01T23:60Z',
    '2026-12-01T23:12+62:00',
  ]) {
    test(
      'no invented time for "$bad"',
      () => expect(messageClock(bad), isEmpty),
    );
  }

  const delegated = <String, dynamic>{
    'key': 'q',
    'role': 'user',
    'kind': 'functionCallOutput',
    'text': '核对记录',
  };
  test('search labels only the gateway-projected input as delegated', () {
    for (final (patch, author) in <(Json, String)>[
      ({}, '由 ChatGPT 发来'),
      ({'kind': 'userMessage'}, '我'),
      ({'interaction': 'response'}, '我'),
      ({'role': 'activity'}, '执行记录'),
      ({'role': 'assistant'}, '回复'),
    ]) {
      expect(
        findMessages([
          {...delegated, ...patch},
        ], '核对').single.label,
        author,
      );
    }
  });

  testWidgets(
    'ignore sync, receipt and interaction clocks, including large type',
    (t) async {
      t.view.physicalSize = const Size(320, 600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final epoch = today.millisecondsSinceEpoch;
      for (final row in <Json>[
        {...delegated, 'interaction': 'response', 'timestamp': epoch},
        {...delegated, 'role': 'activity', 'timestamp': epoch},
        {
          'role': 'user',
          'syncedAt': epoch,
          'turnStartedAt': epoch,
          'receivedAt': epoch,
        },
      ]) {
        await t.pumpWidget(
          MaterialApp(home: Scaffold(body: MessageHeader(row))),
        );
        expect(find.byType(Text), findsNothing);
      }
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MessageHeader({...delegated, 'timestamp': epoch}),
          ),
        ),
      );
      expect(find.text('由 ChatGPT 发来'), findsOneWidget);
      expect(find.textContaining('14:30'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('main chat displays time and origin without altering text', (
    t,
  ) async {
    final io = ReplyFixture()..sample();
    io.messages.first.addAll({
      ...delegated,
      'timestamp': today.millisecondsSinceEpoch,
    });
    final w = Workbench(io);
    await w.connect(machine);
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: Message(w, w.messages.first))),
    );
    await t.pumpAndSettle();
    expect(find.text('由 ChatGPT 发来'), findsOneWidget);
    expect(find.text('核对记录'), findsOneWidget);
    expect(find.textContaining('14:30'), findsOneWidget);
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
    await w.disconnect();
    await io.events.close();
  });

  for (final change in ['revoke', 'disconnect', 'dispose', 'denied']) {
    testWidgets('file reference copy $change', (t) async {
      final io = ReplyFixture()..sample();
      const path = '${ReplyFixture.path}#L2';
      io.descriptor['references'] = [path];
      io.messages.last['text'] = '[详情]($path)';
      io.wrongInfo = change == 'denied';
      final w = Workbench(io);
      await w.connect(machine);
      final row = w.messages.last;
      final source = _TextSource(
        Reading(w, row),
        w.replyFiles.files(row).single,
      );
      final writes = <String>[];
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            writes.add(call.arguments['text']);
          }
          return null;
        },
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await t.pumpWidget(MaterialApp(home: ReplyFilePage(source)));
      await t.pumpAndSettle();
      final copy = find.byTooltip('复制路径');
      if (change == 'denied') {
        expect(copy, findsNothing);
        expect(writes, isEmpty);
      } else {
        expect(find.text(path), findsOneWidget);
        final handler = t
            .widget<IconButton>(
              find.ancestor(of: copy, matching: find.byType(IconButton)),
            )
            .onPressed!;
        final count = io.calls.length;
        await t.tap(copy);
        await t.pumpAndSettle();
        expect(writes, [path]);
        expect(io.calls.length, count);
        switch (change) {
          case 'revoke':
            io.descriptor['id'] = 'f' * 64;
            await w.refresh();
          case 'disconnect':
            await w.disconnect();
          case 'dispose':
            await t.pumpWidget(const SizedBox());
        }
        await t.pumpAndSettle();
        handler();
        await t.pump();
        expect(copy, findsNothing);
        expect(writes, [path]);
      }
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
      await io.events.close();
    });
  }
}
