import 'dart:async';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_batch_page.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'process_fixture.dart';
import 'transfer_fixture.dart';

void main() {
  late Workbench w;
  late OfflineShelf shelf;
  late TransferFixture io;
  const manifest = '/api/history-transfer/manifest';

  Future<void> connect(TransferFixture fixture) async {
    io = fixture;
    w = Workbench(io);
    await w.connect(machine);
    await w.open(w.chats[1]);
    await w.edit('保留当前编辑');
    shelf = (await w.library.shelf(w.host, scope: w.scope))!;
    io.calls.clear();
  }

  tearDown(() async {
    w.dispose();
    await io.events.close();
  });

  Future<OfflineBatch> save({
    bool processes = false,
    bool attachments = false,
  }) async {
    final job = OfflineBatch(w);
    await job.run(
      {w.chats.first.key},
      () {},
      processes: processes,
      attachments: attachments,
    );
    return job;
  }

  for (final details in [false, true]) {
    test(
      'batch reads process pages only on request, details=$details',
      () async {
        final source = ProcessFixture();
        await connect(source);
        final job = await save(processes: details);
        expect(job.saved, {w.chats.first.key});
        expect(source.reads, details ? 2 : 0);
        expect(job.stepCount, details ? 2 : 0);
        final saved = await shelf.read((await shelf.list()).single);
        expect(
          saved.readerRows.where((r) => r['key'] == 'cmd'),
          hasLength(details ? 1 : 0),
        );
        expect(io.calls.where((p) => p.contains('history-transfer')), isEmpty);
        expect(io.writes, isEmpty);
        expect(io.disk.values.single['insertOnly'], isTrue);
      },
    );
  }

  test('default batch keeps names, never requests attachment bytes', () async {
    await connect(TransferFixture());
    final job = OfflineBatch(w);
    await job.run({w.chats.first.key, w.chats[1].key}, () {});
    expect(job.saved, hasLength(2));
    for (final entry in await shelf.list()) {
      final saved = await shelf.read(entry);
      final row = saved.messages.singleWhere((r) => r['key'] == 'user');
      expect(rows(row['attachments']).single, {'name': '项目概览.png'});
    }
    expect(io.calls.where((p) => p.contains('history-transfer')), isEmpty);
    expect(io.writes, isEmpty);
  });

  test(
    'attachments alone respect the original target and skip an existing copy',
    () async {
      await connect(TransferFixture());
      final selected = w.selected,
          key = w.draftKey,
          subscriptions = io.subscriptions;
      final job = await save(attachments: true);
      expect(job.savedFiles, 1);
      expect(job.stepCount, 0);
      expect(io.calls.where((p) => p.contains('mode=process')), isEmpty);
      expect(io.writes, [manifest]);
      expect(io.bodies.single, {
        'ids': ['c' * 64],
      });
      final entry = (await shelf.list()).single;
      final saved = await shelf.read(entry);
      final message = saved.messages.singleWhere((r) => r['key'] == 'user');
      final file = rows(message['attachments']).single;
      expect(await shelf.attachment(entry, file), io.content);
      io.calls.clear();
      final next = await save(processes: true, attachments: true);
      expect(next.skipped, {w.chats.first.key});
      expect(next.savedFiles, 0);
      expect(
        io.calls.where(
          (p) => p.contains('history-transfer') || p.contains('mode=process'),
        ),
        isEmpty,
      );
      expect((await shelf.list()).single.header, entry.header);
      expect(await shelf.attachment(entry, file), io.content);
      expect(w.selected, selected);
      expect(w.draftKey, key);
      expect(w.draft, '保留当前编辑');
      expect(io.subscriptions, subscriptions);
    },
  );

  test('unknown manifest receipt is never replayed by a new batch', () async {
    await connect(TransferFixture()..fault = 'lost');
    expect((await save(attachments: true)).failed, {w.chats.first.key});
    io.fault = '';
    expect((await save(attachments: true)).failed, {w.chats.first.key});
    expect(io.writes, [manifest]);
    expect(io.offsets, isEmpty);
    expect(io.disk, isEmpty);
  });

  test(
    'changed attachment origin or account cannot publish details or files',
    () async {
      await connect(ProcessFixture()..fault = 'host');
      final rejected = await save(processes: true, attachments: true);
      expect(rejected.failed, {w.chats.first.key});
      expect(io.offsets, isEmpty);
      io.fault = '';
      io.beforeBytes = () async {
        io.account = 'b' * 64;
      };
      final changed = await save(processes: true, attachments: true);
      expect(changed.failed, {w.chats.first.key});
      expect(changed.savedFiles, 0);
      expect(changed.stepCount, 0);
      expect(io.offsets, [0]);
      expect(io.writes, [manifest]);
      expect(io.disk, isEmpty);
    },
  );

  test(
    'cancelling during details stops before files and the next target',
    () async {
      final source = ProcessFixture();
      await connect(source);
      final gate = source.gate = Completer<void>();
      final job = OfflineBatch(w);
      final run = job.run(
        {w.chats.first.key, w.chats[1].key},
        () {},
        processes: true,
        attachments: true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(source.reads, 1);
      job.cancelled = true;
      gate.complete();
      await run;
      expect(source.reads, 1);
      expect(
        io.calls.where(
          (p) => p.contains(second) || p.contains('history-transfer'),
        ),
        isEmpty,
      );
      expect(io.writes, isEmpty);
      expect(io.disk, isEmpty);
    },
  );

  testWidgets(
    'both options start off and stay reachable with narrow keyboard and large text',
    (t) async {
      await connect(ProcessFixture());
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 680);
      t.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final job = OfflineBatch(w);
      await t.pumpWidget(MaterialApp(home: OfflineBatchPage(job)));
      await t.pumpAndSettle();
      const details = '同时保存执行详情', files = '同时保存附件';
      for (final name in [details, files]) {
        expect(
          t
              .widget<CheckboxListTile>(
                find.widgetWithText(CheckboxListTile, name),
              )
              .value,
          isFalse,
        );
      }
      await t.enterText(find.byType(TextField), w.chats.first.title);
      t.view.viewInsets = const FakeViewPadding(bottom: 300);
      await t.pumpAndSettle();
      for (final label in ['全选本页', details, files]) {
        final target = find.text(label);
        await t.scrollUntilVisible(
          target,
          80,
          scrollable: find.byType(Scrollable).first,
        );
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
      }
      expect(io.calls, isEmpty);
      final button = find.text('保存所选对话（1）');
      expect(t.getRect(button).bottom, lessThanOrEqualTo(380));
      await t.tap(button);
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      expect(job.saved, {w.chats.first.key});
      expect(find.text('已保存 2 条执行详情。'), findsOneWidget);
      expect(find.textContaining('已保存 1 个附件'), findsOneWidget);
      expect(find.text(files), findsNothing);
      expect(find.text(details), findsNothing);
      expect(io.writes, [manifest]);
      expect(w.draft, '保留当前编辑');
      final title = w.chats.first.title;
      await w.disconnect();
      await t.pumpAndSettle();
      expect(find.text(title), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
}
