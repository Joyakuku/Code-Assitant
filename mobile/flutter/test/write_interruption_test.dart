import 'dart:async';
import 'package:code_assistant/git_action.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/session_action.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';
import 'project_fixture.dart';

mixin _DelayMarker on Fixture {
  String? heldKey;
  final gate = Completer<void>();
  @override
  Future<void> save(String name, String? value) async {
    await super.save(name, value);
    if (value != null &&
        (name.startsWith('session-action:') ||
            name.startsWith('git:') ||
            name.startsWith('pending:'))) {
      heldKey = name;
      await gate.future;
    }
  }
}

class _Sessions extends ProjectFixture with _DelayMarker {}

class _Queue extends ControlFixture with _DelayMarker {}

void main() {
  Future<void> interrupt(WidgetTester t, Workbench w, Fixture io) async {
    final generation = w.generation, connection = w.connection;
    io.events.addError(TimeoutException('closed'));
    await t.pump();
    expect(w.onlineActionsPaused, isTrue);
    expect(w.writePermit, isNull);
    await t.pump(const Duration(milliseconds: 320));
    expect(w.onlineActionsPaused, isFalse);
    expect(w.writePermit, isNotNull);
    expect(w.generation, generation);
    expect(w.connection, connection);
  }

  for (final action in ['session', 'git', 'queue']) {
    testWidgets('a delayed marker cannot borrow a new grant for $action', (
      t,
    ) async {
      final _DelayMarker io = action == 'queue'
          ? (_Queue()
              ..active = true
              ..populate())
          : _Sessions();
      final w = Workbench(io);
      try {
        await w.connect(machine);
        w.watch(topics: {'list', 'session'});
        await w.edit('没有发送');
        final Future<dynamic> dispatched;
        if (action == 'session') {
          final intent = SessionIntent(w, w.chats[1], SessionAction.rename);
          await intent.prepare();
          dispatched = intent.execute(input: '标题');
        } else if (action == 'git') {
          final reader = ProjectReader(w);
          final status = await reader.read(
            const ProjectQuery(ProjectTool.status),
          );
          final intent = GitIntent(reader, GitAction.stageAll, status);
          await intent.prepare();
          dispatched = intent.execute('');
        } else {
          final q = await w.loadQueue(w.view!, w.generation);
          dispatched = w.changeQueue(
            w.view!,
            w.generation,
            q,
            q.queued.last,
            'up',
          );
        }
        final stopped = expectLater(dispatched, throwsStateError);
        await t.pump();
        expect(io.heldKey, isNotNull);
        expect(io.vault[io.heldKey], isNotNull);
        expect(io.writes, isEmpty);
        await interrupt(t, w, io);
        expect(w.projectWriteCurrent, isFalse);
        io.gate.complete();
        await stopped;
        expect(io.vault[io.heldKey], isNull);
        expect(io.writes, isEmpty);
        expect(w.draft, '没有发送');
        await w.disconnect();
      } finally {
        w.dispose();
        await io.events.close();
      }
    });
  }

  for (final failure in [
    GatewayHttpFailure(401),
    GatewayHttpFailure(403),
    GatewayHttpFailure(503, revoked: true),
    GatewayHttpFailure(403, code: 'session_denied'),
  ]) {
    for (final selected in [true, false]) {
      testWidgets(
        'a post-dispatch ${failure.status} ${failure.code} denial withdraws its reader, selected=$selected',
        (t) async {
          final io = Fixture();
          final w = Workbench(io);
          try {
            await w.connect(machine);
            final shown = w.view!;
            final intent = SessionIntent(
              w,
              selected ? shown.chat : w.chats[1],
              SessionAction.pin,
            );
            await intent.prepare();
            final hold = io.receipt = Completer<void>();
            final stopped = expectLater(
              intent.execute(),
              throwsA(same(failure)),
            );
            await t.pump();
            final marker = io.vault[intent.key];
            expect(marker, isNotNull);
            expect(intent.posted, isTrue);
            hold.completeError(failure);
            await stopped;
            await t.pump(const Duration(seconds: 2));
            expect(w.connected, failure.sessionDenied);
            if (failure.sessionDenied && !selected) {
              expect(w.view, same(shown));
            } else {
              expect(w.view, isNull);
              expect(w.displayReading, isNull);
              expect(w.canSubmit, isFalse);
            }
            expect(io.vault[intent.key], marker);
            expect(io.writes, hasLength(1));
            await w.disconnect();
          } finally {
            w.dispose();
            await io.events.close();
          }
        },
      );
    }
  }

  testWidgets('a stale management denial cannot withdraw a new authorization', (
    t,
  ) async {
    final io = Fixture();
    final w = Workbench(io);
    try {
      await w.connect(machine);
      w.watch(topics: {'list', 'session'});
      final intent = SessionIntent(w, w.chats[1], SessionAction.pin);
      await intent.prepare();
      final hold = io.receipt = Completer<void>();
      final failure = GatewayHttpFailure(401);
      final stopped = expectLater(intent.execute(), throwsA(same(failure)));
      await t.pump();
      final marker = io.vault[intent.key];
      expect(marker, isNotNull);
      await interrupt(t, w, io);
      final shown = w.view;
      hold.completeError(failure);
      await stopped;
      await t.pump(const Duration(seconds: 2));
      expect(w.connected, isTrue);
      expect(w.view, same(shown));
      expect(io.vault[intent.key], marker);
      expect(io.writes, hasLength(1));
      await w.disconnect();
    } finally {
      w.dispose();
      await io.events.close();
    }
  });

  testWidgets('a stale confirmation cannot submit after recovery', (t) async {
    final io = Fixture();
    final w = Workbench(io);
    try {
      await w.connect(machine);
      w.watch(topics: {'list', 'session'});
      final intent = SessionIntent(w, w.chats[1], SessionAction.pin);
      await intent.prepare();
      await interrupt(t, w, io);
      await expectLater(intent.execute(), throwsStateError);
      expect(io.writes, isEmpty);
      final renewed = SessionIntent(w, w.chats[1], SessionAction.pin);
      await renewed.prepare();
      await renewed.execute();
      expect(io.writes, hasLength(1));
      await w.disconnect();
    } finally {
      w.dispose();
      await io.events.close();
    }
  });

  testWidgets('a delayed reply after dispatch keeps the original receipt', (
    t,
  ) async {
    final io = Fixture();
    final w = Workbench(io);
    try {
      await w.connect(machine);
      w.watch(topics: {'list', 'session'});
      final intent = SessionIntent(w, w.chats[1], SessionAction.pin);
      await intent.prepare();
      final hold = io.receipt = Completer<void>();
      final stopped = expectLater(intent.execute(), throwsStateError);
      await t.pump();
      expect(intent.posted, isTrue);
      final original = io.vault[intent.key];
      expect(original, isNotNull);
      await interrupt(t, w, io);
      hold.complete();
      await stopped;
      await t.pump(const Duration(seconds: 2));
      expect(io.vault[intent.key], original);
      expect(io.writes, hasLength(1));
      await w.disconnect();
    } finally {
      w.dispose();
      await io.events.close();
    }
  });
}
