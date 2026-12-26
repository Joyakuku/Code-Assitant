import 'dart:async';
import 'package:code_assistant/pending_action.dart';
import 'package:code_assistant/queue_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';

class _Actions extends ControlFixture {
  bool wrongReceipt = false, timeout = false, badId = false;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final reply = await super.request(path, body);
    if (body != null && timeout) throw TimeoutException('no response');
    if (body != null && wrongReceipt) {
      if (path.contains('reply-request')) {
        return {...reply, 'requestId': 'other'};
      }
      if (path.contains('interrupt-turn')) {
        return {...reply, 'turnId': 'other'};
      }
    }
    if (path.contains('delivery') && badId) return {...reply, 'id': 'other'};
    return reply;
  }
}

void main() {
  late _Actions io;
  late Workbench w;
  setUp(() async {
    io = _Actions();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('不覆盖原草稿');
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });

  for (final (name, type, mismatch) in [
    ('respond', PendingAction.approval, false),
    ('respond', PendingAction.approvalMismatch, true),
    ('stop', PendingAction.stop, false),
    ('stop', PendingAction.stop, true),
    ('permissions', PendingAction.permission, false),
    ('composer-action', PendingAction.goal, false),
    ('send', PendingAction.send, false),
  ]) {
    test(
      'uncertain $name mismatch=$mismatch belongs to its original operation',
      () async {
        io.active = name == 'stop';
        io.approval = name == 'respond';
        io.timeout = !mismatch;
        io.wrongReceipt = mismatch;
        await w.refresh();
        final args = <String, dynamic>{
          if (name == 'respond') ...{
            'version': w.view!.cards.first['version'],
            'requestId': 'req',
            'response': {'decision': 'accept'},
          },
          if (name == 'permissions') 'preset': 'auto-review',
          if (name == 'composer-action') ...{
            'action': 'create',
            'objective': '核对目录',
          },
        };
        expect(await w.act(w.view!, name, args), isFalse);
        expect(w.pendingAction, type);
        expect(w.canCheckMessage, name == 'send');
        final marker = w.pending;
        expect(marker, isNotEmpty);
        expect(io.writes, hasLength(1));
        expect(await w.act(w.view!, name, args), isFalse);
        if (name != 'send') {
          final n = io.calls.length;
          await expectLater(w.checkMessage(), throwsStateError);
          expect(io.calls, hasLength(n));
        }
        io.timeout = false;
        await w.reconnect();
        expect(w.pending, marker);
        expect(w.canCheckMessage, name == 'send');
        expect(w.draft, '不覆盖原草稿');
        expect(io.writes, hasLength(1));
      },
    );
  }

  test(
    'old untyped or malformed marker cannot be looked up as delivery',
    () async {
      for (final marker in [
        first,
        'send:foo',
        'send:$first:extra',
        'other:$first',
      ]) {
        w.pending = marker;
        expect(w.pendingAction, PendingAction.other);
        expect(w.canCheckMessage, isFalse);
        await expectLater(w.checkMessage(), throwsStateError);
        expect(w.draft, '不覆盖原草稿');
      }
    },
  );

  test(
    'receipt reply id or on-disk marker changed before a late read',
    () async {
      io.timeout = true;
      await w.act(w.view!, 'send');
      final marker = w.pending;
      io.timeout = false;
      io.receiptStatus = 'accepted';
      io.badId = true;
      await expectLater(w.checkMessage(), throwsStateError);
      expect(w.draft, '不覆盖原草稿');
      io.badId = false;
      await io.save('pending:${w.draftKey}', 'send:$first');
      await expectLater(w.checkMessage(), throwsStateError);
      await expectLater(w.acknowledge(), throwsStateError);
      expect(w.pending, marker);
      expect(io.vault['pending:${w.draftKey}'], 'send:$first');
      expect(w.draft, '不覆盖原草稿');
      expect(io.writes, hasLength(1));
    },
  );

  testWidgets('permission or approval lookup is a manual review only', (
    t,
  ) async {
    io.wrong = true;
    await w.act(w.view!, 'permissions', {'preset': 'auto-review'});
    final marker = w.pending;
    final reads = io.calls.length;
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PendingActionBar(w, w.view!))),
    );
    expect(find.text('权限结果待核对'), findsOneWidget);
    expect(find.text('核对回执'), findsNothing);
    await t.tap(find.text('核对操作'));
    await t.pumpAndSettle();
    expect(find.textContaining('实际应用的权限'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(io.calls.length, reads);
    expect(w.pending, marker);
    expect(io.writes, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });
}
