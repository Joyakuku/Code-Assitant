import 'dart:typed_data';
import 'package:code_assistant/approval_records.dart';
import 'package:code_assistant/file_controls.dart';
import 'package:code_assistant/offline_process.dart';
import 'package:code_assistant/outbox.dart';
import 'package:code_assistant/queue_page.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'file_fixture.dart';
import 'fixture.dart';
import 'flow_fixture.dart';

void main() {
  late ControlFixture io;
  late Workbench w;
  setUp(() async {
    io = ControlFixture()..populate();
    w = Workbench(io);
    await w.connect(machine);
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });

  test('local message returns to an empty original draft atomically', () async {
    await w.edit('写在本机，待核对');
    final key = w.draftKey;
    await w.storeMessage(w.generation, w.outbox);
    final previous = w.outbox, item = previous.items.single;
    expect(w.draft, isEmpty);
    expect(w.canMoveToDraft(item), isTrue);
    await io.save('draft:$key', '其他编辑器正在写');
    await expectLater(
      w.moveToDraft(w.generation, previous, item),
      throwsStateError,
    );
    expect(w.outbox, previous);
    expect(io.vault['draft:$key'], '其他编辑器正在写');
    await io.save('draft:$key', null);
    await w.moveToDraft(w.generation, previous, item);
    expect(io.vault['draft:$key'], item.text);
    expect(w.draft, item.text);
    expect(w.outbox.occupied, isFalse);
    expect(io.vault['outbox:$key'], isNull);
    expect(io.writes, isEmpty);
  });

  test('damaged and unconfirmed outbox cannot transfer or resend', () async {
    await w.edit('first');
    await w.storeMessage(w.generation, w.outbox);
    w.outbox = w.outbox.claim(w.outbox.items.first);
    final item = w.outbox.items.first;
    expect(w.canMoveToDraft(item), isFalse);
    await expectLater(
      w.moveToDraft(w.generation, w.outbox, item),
      throwsStateError,
    );
    await io.save('outbox:${w.draftKey}', 'damaged');
    w.outbox = Outbox.restore('damaged');
    expect(w.canMoveToDraft(item), isFalse);
    await expectLater(
      w.moveToDraft(w.generation, w.outbox, item),
      throwsStateError,
    );
    expect(io.writes, isEmpty);
  });

  Future<void> tap(WidgetTester t, String title) async {
    final button = find.text(title).last;
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
  }

  testWidgets('management tabs suspend queue follow, never submit', (t) async {
    await w.edit('仅保留在本机');
    await t.pumpWidget(
      MaterialApp(
        home: QueuePage(
          w,
          w.view!,
          w.generation,
          section: MessageSection.local,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('没有本机待发消息'), findsOneWidget);
    expect(
      io.calls.where((path) => path.contains('message-management')),
      isEmpty,
    );
    await tap(t, '将当前草稿存入待发');
    expect(find.text('仅保留在本机'), findsOneWidget);
    await tap(t, '转入草稿');
    expect(w.draft, '仅保留在本机');
    await tap(t, '网关待发送');
    expect(find.text('编辑'), findsWidgets);
    await tap(t, '待核对');
    expect(find.text('发送结果待确认'), findsNothing);
    await tap(t, '本机待发');
    final count = io.calls.length;
    await t.pump(const Duration(seconds: 31));
    expect(io.calls.length, count);
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('unreadable outbox is retained, no draft or submit action', (
    t,
  ) async {
    final key = 'outbox:${w.draftKey}';
    await io.save(key, 'broken');
    w.outbox = Outbox.restore('broken');
    await t.pumpWidget(
      MaterialApp(
        home: QueuePage(
          w,
          w.view!,
          w.generation,
          section: MessageSection.local,
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('已保留原记录并暂停发送'), findsOneWidget);
    expect(find.text('将当前草稿存入待发'), findsNothing);
    expect(find.text('手动发送'), findsNothing);
    expect(io.vault[key], 'broken');
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('attachment retry sheet only rechecks the existing file', (
    t,
  ) async {
    io.lostUpload = true;
    await expectLater(
      w.uploadAttachment(
        w.view!,
        TestDocument('readme.md', Uint8List.fromList([10, 20, 30])),
      ),
      throwsStateError,
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: w,
            builder: (_, _) => AttachmentBar(w),
          ),
        ),
      ),
    );
    await tap(t, '点按核对 · readme.md');
    expect(find.text('核对待处理附件'), findsOneWidget);
    expect(find.text('移除附件'), findsOneWidget);
    expect(find.textContaining('不会自动重传'), findsOneWidget);
    expect(io.posted, hasLength(1));
    await tap(t, '核对结果');
    expect(w.files.single.checking, isFalse);
    expect(io.posted, hasLength(1));
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('history filters unrelated process output and exposes no grant', (
    t,
  ) async {
    final flow = FlowFixture()..stage(count: 2, done: true);
    final host = Workbench(flow);
    try {
      flow.steps[1]['status'] = 'pendingApproval';
      flow.messages[1]['processAlert'] = 'approval';
      flow.messages[1]['version'] = processFingerprint(flow.steps);
      await host.connect(machine);
      final row = host.messages.firstWhere(approvalRecord);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ApprovalRecords([Reading(host, row)])),
        ),
      );
      await tap(t, '审批记录');
      expect(find.text('查看步骤中的审批记录'), findsOneWidget);
      final count = flow.pages;
      await tap(t, '查看步骤中的审批记录');
      expect(flow.pages, count + 1);
      expect(find.textContaining('cat lib/session_0.dart'), findsOneWidget);
      expect(find.textContaining('cat lib/session_1.dart'), findsNothing);
      expect(find.text('允许'), findsNothing);
      expect(find.text('拒绝'), findsNothing);
      expect(flow.writes, isEmpty);
      await host.open(host.chats[1]);
      await t.pumpAndSettle();
      expect(find.textContaining('cat lib/session_0.dart'), findsNothing);
      expect(find.text('原审批记录已变化，请返回核对'), findsOneWidget);
    } finally {
      await t.pumpWidget(const SizedBox());
      host.dispose();
      await flow.events.close();
    }
  });
}
