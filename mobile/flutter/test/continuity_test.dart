import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'resume_latency_test.dart' show ResumeFixture;

void main() {
  testWidgets('a late successful receipt cannot erase a later edit', (t) async {
    final io = ResumeFixture();
    final w = Workbench(io);
    await w.connect(machine);
    await w.edit('发送这一句');
    io.receipt = Completer<void>();
    final sent = w.act(w.view!, 'send');
    await t.pump();
    expect(io.writes, hasLength(1));
    await w.edit(
      '后来写的',
      selection: const TextSelection(baseOffset: 2, extentOffset: 0),
    );
    io.receipt!.complete();
    await sent;
    expect(w.draft, '后来写的');
    expect(w.cursor?.extentOffset, 0);
    expect(io.vault['draft:${w.draftKey}'], w.draft);
    await w.disconnect();
    w.dispose();
    await io.events.close();
  });
  testWidgets(
    'moving only the caret while offline survives a stale disk cursor',
    (t) async {
      final io = ResumeFixture();
      final w = Workbench(io);
      await w.connect(machine);
      await w.edit('保留输入');
      await w.disconnect(pause: true);
      io.gate = Completer<void>();
      final resume = w.resumeSession();
      await t.pump();
      final local = w.displayReading!;
      local.selection = const TextSelection(baseOffset: 3, extentOffset: 1);
      io.gate!.complete();
      await resume;
      expect(w.cursor, local.selection);
      await w.disconnect();
      w.dispose();
      await io.events.close();
    },
  );

  testWidgets('shared contract, interrupted long reply and reversed delivery', (
    t,
  ) async {
    final steps =
        jsonDecode(
              File(
                '../../tests/fixtures/session-continuity.json',
              ).readAsStringSync(),
            )['steps']
            as List;
    final io = ResumeFixture()..fast = true;
    final answer = io.messages[14]
      ..['role'] = 'assistant'
      ..['text'] = '长答复。' * 500;
    var w = Workbench(io);
    final waiting = <(Completer<void>, Future<void>)>[];
    var previous = 0;
    for (final step in steps) {
      final [
        int at,
        String action,
        String phase,
        String draft,
        bool send,
        int writes,
      ] = step as List;
      await t.pump(Duration(milliseconds: at - previous));
      previous = at;
      switch (action) {
        case 'open':
          await w.connect(machine);
          await w.edit('半句');
          await w.remember(ReadingPosition.at(answer, 170));
        case 'hide':
          await w.disconnect(pause: true);
        case 'show':
          final gate = io.gate = Completer<void>();
          waiting.add((gate, w.resumeSession()));
        case 'edit':
          w.typeLocally(
            w.displayReading!,
            '接着写',
            const TextSelection(baseOffset: 3, extentOffset: 1),
          );
          w.displayReading!.moveTo(ReadingPosition.at(answer, 130));
        case 'late':
        case 'finish':
        case 'verify':
          if (action == 'finish') {
            io.messages.last['text'] = '回答结束';
            io.messages.last['version'] = 'c' * 24;
          }
          final (gate, result) = waiting.removeAt(0);
          gate.complete();
          await result;
          if (action == 'finish') {
            expect(w.location?.offset, 130);
            expect(w.cursor?.extentOffset, 1);
            expect(w.messages.last['text'], '回答结束');
          }
        case 'lost':
          io.lose = true;
          await w.act(w.view!, 'send');
          io.lose = false;
        case 'revoke':
          io.account = 'd' * 64;
          await w.disconnect(pause: true);
          await w.resumeSession();
        case 'restart':
          io.offline = true;
          await w.screenSaved;
          w.dispose();
          w = Workbench(io);
          await w.startSavedComputer(() => true);
        default:
          fail(action);
      }
      await t.pump();
      final local = w.displayReading;
      expect(
        [
          w.suspended
              ? 'hidden'
              : local != null
              ? 'local'
              : w.view != null
              ? 'verified'
              : 'empty',
          local?.input ?? w.draft,
          w.canSubmit,
          io.writes.length,
        ],
        [phase, draft, send, writes],
        reason: action,
      );
      if (local != null) expect(local.mountedRows![14]['text'], answer['text']);
    }
    w.dispose();
    await io.events.close();
  });

  testWidgets('pressure drops only derived data during interrupted reading', (
    t,
  ) async {
    final io = ResumeFixture()..fast = true;
    final w = Workbench(io);
    await w.connect(machine);
    await w.edit(
      '保留输入',
      selection: const TextSelection(baseOffset: 3, extentOffset: 1),
    );
    await w.disconnect(pause: true);
    final reading = w.launchReading! as WarmReading;
    final mounted = reading.mountedRows;
    expect(reading.retained, isNotEmpty);
    w.trimMemory();
    expect(reading.retained, isEmpty);
    expect(reading.mountedRows, same(mounted));
    await w.resumeSession();
    expect(w.draft, '保留输入');
    expect(w.cursor?.extentOffset, 1);
    expect(io.writes, isEmpty);
    await w.disconnect();
    w.dispose();
    await io.events.close();
  });

  for (final fast in [false, true]) {
    testWidgets('foreground work including 30s of quiet reading fast=$fast', (
      t,
    ) async {
      final io = ResumeFixture()..fast = fast;
      final w = Workbench(io);
      await w.connect(machine);
      final streams = io.subscriptions;
      io.measure = true;
      await w.disconnect(pause: true);
      await t.pump(const Duration(seconds: 5));
      expect(io.routes, isEmpty);
      final attempts = io.attempts.length;
      await w.resumeSession();
      for (var i = 0; i < 30; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      final counts = <String, int>{};
      for (final route in io.routes) {
        final kind = route.endsWith('/sync') ? 'body' : route.split('/').last;
        counts[kind] = (counts[kind] ?? 0) + 1;
      }
      // ignore: avoid_print
      print(
        '30s fast=$fast requests=${io.routes.length} payload=${io.bytes} streams=${io.subscriptions - streams} retries=${io.attempts.length - attempts - 1} $counts',
      );
      expect(w.view, isNotNull);
      expect(io.subscriptions - streams, 1);
      expect(io.writes, isEmpty);
      final total = io.routes.length;
      await w.disconnect(pause: true);
      await t.pump(const Duration(seconds: 30));
      expect(io.routes, hasLength(total));
      w.dispose();
      await io.events.close();
    });
  }
}
