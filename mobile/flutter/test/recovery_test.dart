import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/terminal.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'archive_fixture.dart';
import 'side_fixture.dart';

class PreviewArchive extends ArchiveFixture {
  Completer<void>? live;
  Completer<void> index = Completer<void>();
  String fault = '';
  @override
  Future<Json> request(String path, [Json? body]) async {
    final result = await super.request(path, body);
    if (path.contains('indexOnly=1')) {
      final meta = obj(result['meta']);
      if (fault == 'account') meta['draftAccountIdentity'] = 'c' * 64;
      if (fault == 'readable') meta['readable'] = false;
      if (fault == 'cwd') meta['cwd'] = '/other';
      if (!index.isCompleted) index.complete();
      return {
        ...result,
        'rows': [],
        'indexOnly': true,
        'index': [
          for (final r in rows(result['rows']))
            {
              'key': r['key'],
              'version': fault == 'version' ? '0' * 24 : r['version'],
              'role': r['role'],
            },
        ],
      };
    }
    if (path.contains('mode=recent')) await live?.future;
    return result;
  }
}

void main() {
  test(
    'long indexes count visible answers independently of process summaries',
    () async {
      final io = PreviewArchive();
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
      });
      io.messages.clear();
      for (var i = 0; i < 30; i++) {
        io.messages.add({
          'role': const ['user', 'activity', 'assistant'][i % 3],
          if (i == 27) 'kind': 'functionCallOutput',
          'key': 'message-$i',
          'text': '记录 $i',
          'version': 'c' * 24,
        });
      }
      await w.connect(machine);
      await OfflineCapture(w).capture(history: false, progress: (_) {});
      await w.disconnect();
      await w.setRecovery(w.recovery.change(preview: true));
      io.live = Completer<void>();
      final loading = w.connect(machine);
      await io.index.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);
      expect(w.previewRows, hasLength(10));
      expect(w.previewRows.first['text'], '记录 29');
      expect(w.previewRows[1]['kind'], 'functionCallOutput');
      expect(w.previewRows.last['text'], '记录 15');
      expect(w.previewRows.any((r) => r['role'] == 'activity'), isFalse);
      io.live!.complete();
      await loading;
      expect(w.previewRows, isEmpty);
    },
  );
  for (final fault in [
    '',
    'account',
    'cwd',
    'readable',
    'version',
    'disconnect',
  ]) {
    test(
      'startup preview is text only with current binding and versions ($fault)',
      () async {
        final io = PreviewArchive();
        final w = Workbench(io);
        addTearDown(() async {
          w.dispose();
          await io.events.close();
        });
        for (final m in io.messages) {
          m['version'] = 'c' * 24;
        }
        await w.connect(machine);
        await w.edit('私人草稿');
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        final host = w.host;
        await w.disconnect();
        await w.resetAuthorization(host, w.connection);
        expect(io.disk, isNotEmpty);
        await w.setRecovery(w.recovery.change(preview: true));
        expect(w.recovery.preview, isTrue);
        io.fault = fault;
        io.live = Completer<void>();
        final opening = w.connect(machine);
        await io.index.future.timeout(const Duration(seconds: 2));
        if (fault == 'disconnect') await w.disconnect();
        await Future<void>.delayed(Duration.zero);
        expect(w.view, isNull);
        expect(w.messages, isEmpty);
        expect(w.draft, isEmpty);
        if (fault.isEmpty) {
          expect(w.previewRows, hasLength(2));
          expect(w.previewRows.first.keys, unorderedEquals(['role', 'text']));
          expect(w.previewRows.first['text'], io.messages.last['text']);
        } else {
          expect(w.previewRows, isEmpty);
        }
        io.live!.complete();
        await opening;
        expect(w.previewRows, isEmpty);
        if (fault != 'disconnect') expect(w.draft, '私人草稿');
        expect(io.writes, isEmpty);
      },
    );
  }
  test(
    'local switches survive restart and reject changes while connected',
    () async {
      final io = SideFixture();
      final initial = Workbench(io);
      await initial.init();
      await initial.setRecovery(
        initial.recovery.change(compose: false, delta: false),
      );
      initial.dispose();
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
        await io.ledger.events.close();
      });
      await w.connect(machine);
      await w.setRecovery(const RecoverySettings());
      expect(w.recovery.compose, isFalse);
      expect(w.useDelta, isFalse);
      await w.edit('草稿');
      expect(w.canSubmit, isFalse);
      expect(await w.act(w.view!, 'send'), isFalse);
      expect(() => TerminalLink(w, (_, _) {}), throwsStateError);
      final space = SideSpace(w);
      final r = SideReader(
        space,
        (await space.directory()).find(SideFixture.saved)!,
      );
      await r.refresh();
      expect(r.messages, isNotEmpty);
      await r.edit('子话题');
      await expectLater(r.act(r.view!, 'send'), throwsStateError);
      await expectLater(space.manage(w.view!), throwsStateError);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'corrupt local controls fail closed, user can restore defaults',
    () async {
      final io = ArchiveFixture()..vault[RecoverySettings.key] = '{}';
      final w = Workbench(io);
      await w.init();
      expect(w.recoveryError, isNotEmpty);
      expect(w.recovery.compose, isFalse);
      await w.setRecovery(const RecoverySettings());
      expect(w.recoveryError, isEmpty);
      expect(w.recovery.compose, isTrue);
      w.dispose();
      await io.events.close();
    },
  );
  testWidgets('troubleshooting available disconnected, keeps project browser', (
    t,
  ) async {
    final io = ArchiveFixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = store.read(workbenchProvider);
    await w.init();
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    for (final label in ['故障排查', '在线聊天操作']) {
      final target = label == '故障排查' ? find.byTooltip(label) : find.text(label);
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
    }
    await w.connect(machine);
    await t.pumpAndSettle();
    expect(find.text('在线聊天操作已关闭'), findsOneWidget);
    expect(find.byTooltip('发送'), findsNothing);
    expect(find.byTooltip('项目工作台'), findsNothing);
    expect(find.byTooltip('会话详情与工作区'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    store.dispose();
    await io.events.close();
  });
  testWidgets(
    'side search can page and return to the exact child without writing',
    (t) async {
      final io = SideFixture();
      final w = Workbench(io);
      await w.connect(machine);
      await w.edit('主聊保留');
      final space = SideSpace(w);
      final r = SideReader(
        space,
        (await space.directory()).find(SideFixture.saved)!,
      );
      await t.pumpWidget(MaterialApp(home: SideConversation(r)));
      await t.pumpAndSettle();
      await t.tap(find.text('侧聊操作'));
      await t.pumpAndSettle();
      await t.tap(find.text('搜索侧聊内容'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '更早');
      await t.pumpAndSettle();
      expect(find.text('已加载内容中没有匹配项'), findsOneWidget);
      await t.tap(find.text('加载更早的消息并搜索'));
      await t.pumpAndSettle();
      await t.tap(find.text('更早的问题', findRichText: true));
      await t.pumpAndSettle();
      expect(
        find
            .byWidgetPredicate((v) => v is SelectableText && v.data == '更早的问题')
            .hitTestable(),
        findsOneWidget,
      );
      expect(w.draft, '主聊保留');
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      w.dispose();
      await io.events.close();
      await io.ledger.events.close();
    },
  );
}
