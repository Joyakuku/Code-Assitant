import 'dart:async';
import 'package:code_assistant/message_queue.dart';
import 'package:code_assistant/queue_page.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';
import 'side_fixture.dart';

class ReceiptFixture extends ControlFixture {
  Completer<void>? pause;
  int reads = 0;
  bool duplicate = false;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final value = await super.request(path, body);
    if (path.contains('message-management') &&
        Uri.parse(path).queryParameters.containsKey('id')) {
      reads++;
      if (duplicate) {
        value['receipts'] = [...value['receipts'], ...value['receipts']];
      }
      await pause?.future;
    }
    return value;
  }
}

void main() {
  late Workbench w;
  late ReceiptFixture io;
  late String marker, key;
  Future<void> start([String mode = 'steer']) async {
    io = ReceiptFixture()
      ..populate()
      ..active = mode != 'send'
      ..lose = true;
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('保留原稿 🎯');
    await w.act(w.view!, mode);
    io.lose = false;
    marker = w.pending;
    key = 'pending:${w.draftKey}';
    expect(marker, startsWith('$mode:'));
    addTearDown(() async {
      w.dispose();
      await io.events.close();
    });
  }

  Future<String> read([String? status]) => w.reviewLocalMessage(
    w.view!,
    w.generation,
    marker,
    () => true,
    ignoreStatus: status,
  );
  for (final status in queueReceiptLabels.keys) {
    test('read twice before local removal $status', () async {
      await start();
      io.receiptStatus = status;
      expect(await read(), status);
      expect(w.pending, marker);
      expect(await io.read(key), marker);
      await read(status);
      expect(w.draft, '保留原稿 🎯');
      expect(await io.read(key), isNull);
      expect(w.pending, isEmpty);
      expect(io.writes, hasLength(1));
      expect(io.reads, 2);
    });
  }
  for (final mode in ['send', 'queue', 'steer']) {
    test('retain marker after receipt transition $mode', () async {
      await start(mode);
      final status = await read();
      io.receiptStatus = 'accepted';
      await expectLater(read(status), throwsStateError);
      expect(await io.read(key), marker);
      expect(w.draft, '保留原稿 🎯');
      expect(io.writes, hasLength(1));
    });
  }
  for (final issue in [
    'id',
    'account',
    'status',
    'duplicate',
    'storage',
    'permission',
  ]) {
    test('reject $issue change', () async {
      await start();
      final status = await read();
      switch (issue) {
        case 'id':
          io.wrong = true;
        case 'account':
          io.wrongAccount = true;
        case 'status':
          io.receiptStatus = 'ambiguous';
        case 'duplicate':
          io.duplicate = true;
        case 'storage':
          await io.save(key, 'other');
        case 'permission':
          w.view!.access['canSend'] = false;
      }
      await expectLater(read(status), throwsStateError);
      expect(await io.read(key), issue == 'storage' ? 'other' : marker);
      expect(w.pending, marker);
      expect(w.draft, '保留原稿 🎯');
      expect(io.writes, hasLength(1));
    });
  }
  test('serializes review and rejects a hidden result', () async {
    await start();
    bool visible = true;
    io.pause = Completer<void>();
    final pending = w.reviewLocalMessage(
      w.view!,
      w.generation,
      marker,
      () => visible,
      ignoreStatus: 'notFound',
    );
    while (io.reads == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    await expectLater(read(), throwsStateError);
    visible = false;
    io.pause!.complete();
    await expectLater(pending, throwsStateError);
    expect(await io.read(key), marker);
    expect(io.reads, 1);
  });
  Future<void> tap(WidgetTester t, String label) async {
    final f = find.text(label).last;
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets('large text, cancel, changed receipt and refresh', (t) async {
    await start();
    t.view.physicalSize = const Size(360, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(
      MaterialApp(
        home: QueuePage(
          w,
          w.view!,
          w.generation,
          section: MessageSection.review,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('忽略本机记录'), findsNothing);
    await tap(t, '查看全文');
    expect(find.byType(SelectableText), findsOneWidget);
    await tap(t, '关闭');
    await tap(t, '核对回执');
    await tap(t, '忽略本机记录');
    await tap(t, '取消');
    expect(io.reads, 1);
    await tap(t, '忽略本机记录');
    io.receiptStatus = 'accepted';
    await tap(t, '忽略记录');
    expect(find.text('忽略本机记录'), findsNothing);
    expect(w.pending, marker);
    await tap(t, '核对回执');
    await t.tap(find.byTooltip('刷新队列'));
    await t.pumpAndSettle();
    expect(find.text('忽略本机记录'), findsNothing);
    expect(io.reads, 3);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await w.disconnect();
  });
  for (final temporary in [false, true]) {
    testWidgets(
      'side receipt stays in original conversation temporary=$temporary',
      (t) async {
        final side = SideFixture();
        final host = Workbench(side);
        try {
          await host.connect(machine);
          await host.edit('主稿');
          final space = SideSpace(host);
          final reader = SideReader(
            space,
            (await space.directory()).find(
              temporary ? SideFixture.temporary : SideFixture.saved,
            )!,
          );
          await reader.refresh();
          await reader.edit('侧聊原稿');
          side.lose = true;
          await expectLater(reader.act(reader.view!, 'send'), throwsStateError);
          side.lose = false;
          side.ledger.receiptStatus = 'sent';
          final token = await space.pending(reader.key);
          expect(token, isNotNull);
          await t.pumpWidget(
            MaterialApp(home: QueuePage.side(reader, reader.view!)),
          );
          await t.pumpAndSettle();
          expect(find.text('主稿'), findsNothing);
          await tap(t, '核对回执');
          expect(find.text('已发送'), findsOneWidget);
          await tap(t, '忽略本机记录');
          side.ledger.wrong = true;
          await tap(t, '忽略记录');
          expect(await space.pending(reader.key), token);
          side.ledger.wrong = false;
          await tap(t, '核对回执');
          await tap(t, '忽略本机记录');
          await tap(t, '忽略记录');
          expect(await space.pending(reader.key), isNull);
          expect(reader.draft, '侧聊原稿');
          expect(host.draft, '主稿');
          expect(side.writes, hasLength(1));
          expect(side.ledger.writes, isEmpty);
        } finally {
          await t.pumpWidget(const SizedBox());
          host.dispose();
          await side.events.close();
          await side.ledger.events.close();
        }
      },
    );
  }
}
