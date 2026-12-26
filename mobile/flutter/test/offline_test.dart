import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/passive_scope.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'fixture.dart';

void main() {
  late Workbench w;
  late ArchiveFixture io;
  late ProviderContainer store;
  late OfflineShelf shelf;
  Future<void> start() async {
    io = ArchiveFixture();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
    shelf = (await w.library.shelf(w.host, scope: w.scope))!;
  }

  setUp(start);
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });
  Future<int> save([bool history = true]) =>
      OfflineCapture(w).capture(history: history, progress: (_) {});
  test(
    'loaded snapshot keeps attachment names and excludes paths and payloads',
    () async {
      io.messages.last['attachments'] = [
        {
          'name': 'file.txt',
          'path': '/private',
          'uploadId': second,
          'body': 'hidden',
        },
      ];
      await w.refresh();
      io.calls.clear();
      expect(await save(false), 3);
      expect(io.calls.where((p) => p.contains('mode=older')), isEmpty);
      final entry = (await shelf.list()).single;
      expect(entry.earlier, isTrue);
      final saved = await shelf.read(entry);
      expect(saved.messages.last['attachments'], [
        {'name': 'file.txt'},
      ]);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'history pages and Unicode chunks reopen after disconnect with no requests',
    () async {
      io.messages.last.addAll({'version': io.version, 'truncated': true});
      await w.refresh();
      expect(await save(), 4);
      final host = w.host;
      await w.disconnect();
      io.offline = true;
      io.calls.clear();
      final reopened = (await OfflineLibrary(io).shelf(host))!;
      final entry = (await reopened.list()).single;
      expect(entry.partial || entry.earlier, isFalse);
      final saved = await reopened.read(entry);
      expect(saved.messages.first['key'], 'older');
      expect(saved.messages.last['text'], '第🌙二页');
      expect(io.calls, isEmpty);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'online recent page requires verified archive identity and exact original binding',
    () async {
      await save(false);
      final entry = (await shelf.list()).single, current = w.view!;
      final target = entry.onlineTarget(w.scope)!;
      expect(target.binding, current.binding);
      expect(target.key, current.chat.key);
      expect(entry.onlineTarget('another scope'), isNull);
      final original = w.view;
      final safe = WindowReader(
        w,
        current.chat,
        expectedBinding: target.binding,
      );
      await safe.load();
      expect(safe.snapshot?.binding, current.binding);
      final stale = WindowReader(w, current.chat, expectedBinding: 'other');
      await expectLater(stale.load(), throwsStateError);
      expect(stale.snapshot, isNull);
      expect(w.view, same(original));
      expect(io.writes, isEmpty);
    },
  );

  testWidgets(
    'embedded offline editor checkpoints before opening standalone and clears only on confirmation',
    (t) async {
      await save(false);
      final host = w.host;
      await w.disconnect();
      io.offline = true;
      io.calls.clear();
      await t.pumpWidget(
        MaterialApp(home: OfflinePage(w, host, null, w.connection)),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await tap(find.text('修复分支切换时的闪烁'));
      await t.scrollUntilVisible(
        find.byType(TextField),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      await t.ensureVisible(find.byType(TextField));
      await t.enterText(find.byType(TextField), '未发送的测试内容');
      await tap(find.byTooltip('本机草稿'));
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        '未发送的测试内容',
      );
      await tap(find.text('保存草稿'));
      expect(find.text('草稿已保存到本机'), findsOneWidget);
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        '未发送的测试内容',
      );
      await tap(find.text('清除正文'));
      await tap(find.text('取消'));
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        '未发送的测试内容',
      );
      await tap(find.text('清除正文'));
      await tap(find.text('清除正文').last);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(io.calls, isEmpty);
      expect(io.writes, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'offline search jumps into a long local transcript and preserves the online bookmark',
    (t) async {
      io.messages.clear();
      for (var i = 0; i < 180; i++) {
        io.messages.add({
          'role': 'user',
          'text': '片段 $i 示例',
          'key': 'k$i',
          if (i == 101)
            'attachments': [
              {'name': '设计稿.png'},
            ],
        });
      }
      await w.refresh();
      await save(false);
      await w.disconnect();
      io.calls.clear();
      io.offline = true;
      t.view.physicalSize = const Size(390, 830);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.tap(f.hitTestable());
        await t.pumpAndSettle();
      }

      await tap(find.byTooltip('电脑操作').first);
      await tap(find.text('离线记录 · studio'));
      await tap(find.text('修复分支切换时的闪烁'));
      await tap(find.byTooltip('查找离线内容'));
      await t.enterText(find.byType(TextField), '设计稿');
      await t.pumpAndSettle();
      expect(find.text('加载更早的消息并搜索'), findsNothing);
      await tap(find.text('我'));
      expect(find.text('片段 101 示例').hitTestable(), findsOneWidget);
      expect(find.text('片段 102 示例').hitTestable(), findsOneWidget);
      await tap(find.byTooltip('查找离线内容'));
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('片段 101 示例').hitTestable(), findsOneWidget);
      await tap(find.byTooltip('回到副本开头'));
      expect(find.text('片段 0 示例').hitTestable(), findsOneWidget);
      expect(w.location, isNull);
      expect(io.calls, isEmpty);
      expect(io.writes, isEmpty);
    },
  );
  test('same computer changes identity and invalidates prior handle', () async {
    await save();
    await w.library.bind(w.host, 'other');
    await expectLater(shelf.list(), throwsStateError);
    expect(await (await w.library.shelf(w.host))!.list(), isEmpty);
    expect(await w.library.shelf('elsewhere'), isNull);
    await w.library.bind(w.host, w.scope);
    expect(await shelf.list(), hasLength(1));
  });
  test('unconfirmed identity never falls back to prior account', () async {
    await save();
    io.failBinding = true;
    await expectLater(w.library.bind(w.host, 'other'), throwsStateError);
    expect(await w.library.shelf(w.host), isNull);
    expect(await OfflineLibrary(io).shelf(w.host), isNull);
    await expectLater(shelf.list(), throwsStateError);
  });
  test(
    'remove requires disconnection and preserves draft and pending',
    () async {
      await save();
      final host = w.host;
      await w.edit('不要丢失');
      final key = w.draftKey;
      io.vault['pending:$key'] = 'unknown';
      await w.remove(host);
      expect(io.disk, isNotEmpty);
      await w.disconnect();
      await w.remove(host);
      expect(io.disk, isEmpty);
      expect(io.vault['draft:$key'], '不要丢失');
      expect(io.vault['pending:$key'], 'unknown');
      expect(await w.library.shelf(host), isNull);
    },
  );
  test(
    'changed record cannot be opened or deleted by stale selection',
    () async {
      await save();
      final stale = await shelf.list();
      await save();
      await expectLater(shelf.remove(stale), throwsStateError);
      await expectLater(shelf.read(stale.single), throwsStateError);
      expect(await shelf.list(), hasLength(1));
    },
  );
  test('unreadable headers can be deleted without opening body', () async {
    await save();
    io.disk.values.single['header'] = null;
    final list = await shelf.list();
    expect(list.single.damaged, isTrue);
    await expectLater(shelf.read(list.single), throwsStateError);
    await shelf.remove(list);
    expect(io.disk, isEmpty);
  });
  test('mismatched body cannot bypass header count', () async {
    await save();
    io.disk.values.single['body'] = utf8.encode('[]');
    await expectLater(
      shelf.read((await shelf.list()).single),
      throwsStateError,
    );
  });
  test('cancel before reply prevents storage', () async {
    final gate = io.hold = Completer<void>();
    final capture = OfflineCapture(w);
    final saving = capture.capture(history: true, progress: (_) {});
    capture.cancelled = true;
    gate.complete();
    await expectLater(saving, throwsStateError);
    expect(io.disk, isEmpty);
  });
  test('switch conversation before reply discards pending read', () async {
    final gate = io.hold = Completer<void>();
    final saving = save();
    while (io.hold != null) {
      await Future<void>.delayed(Duration.zero);
    }
    await w.open(w.chats[1]);
    gate.complete();
    await expectLater(saving, throwsStateError);
    expect(io.disk, isEmpty);
  });
  test(
    'current message mutation during pagination rejects replacement',
    () async {
      await save(false);
      final entry = (await shelf.list()).single;
      final capture = OfflineCapture(w);
      await expectLater(
        capture.capture(
          history: true,
          progress: (_) {
            io.messages.last['text'] = '变更';
          },
        ),
        throwsStateError,
      );
      expect((await shelf.read(entry)).messages.last['text'], contains('异步请求'));
    },
  );
  test('inconsistent version rejects a long body', () async {
    io.messages.last.addAll({'version': io.version, 'truncated': true});
    io.badVersion = true;
    await w.refresh();
    await expectLater(save(), throwsStateError);
    expect(io.disk, isEmpty);
  });
  test(
    'offline draft is restored only in its original account and cannot trigger send',
    () async {
      await w.edit('在线草稿');
      await save();
      final entry = (await shelf.list()).single;
      await w.disconnect();
      io.calls.clear();
      final draft = await shelf.draft(entry);
      expect(draft.text, '在线草稿');
      await shelf.saveDraft(draft, '离线修改', disconnected: () => !w.connected);
      expect(io.calls, isEmpty);
      await w.connect(machine);
      expect(w.draft, '离线修改');
      await w.open(w.chats[1]);
      expect(w.draft, isEmpty);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'changed text, pending receipt, active connection or missing copy prevents draft edits',
    () async {
      await save();
      final key = w.draftKey;
      final entry = (await shelf.list()).single;
      final draft = await shelf.draft(entry);
      Future<void> change() =>
          shelf.saveDraft(draft, '编辑', disconnected: () => !w.connected);
      await expectLater(change(), throwsStateError);
      await w.disconnect();
      io.vault['pending:$key'] = 'unknown';
      expect((await shelf.draft(entry)).locked, isTrue);
      await expectLater(change(), throwsStateError);
      io.vault.remove('pending:$key');
      io.vault['draft:$key'] = '其他修改';
      await expectLater(change(), throwsStateError);
      expect(io.vault['draft:$key'], '其他修改');
      await shelf.remove([entry]);
      await expectLater(change(), throwsStateError);
    },
  );
  test(
    'age cleanup excludes undated, newer and exact cutoff records',
    () async {
      await save();
      final e = (await shelf.list()).single;
      final now = DateTime.fromMillisecondsSinceEpoch(e.updated);
      final entries = [e, OfflineEntry.damaged('invalid', 5)];
      const age = Duration(days: 7);
      expect(olderThan(entries, age, now), isEmpty);
      expect(olderThan(entries, age, now.add(age)), isEmpty);
      expect(olderThan(entries, age, now.add(const Duration(days: 8))), [e]);
    },
  );
  for (final failure in [
    {'hasMore': true},
    {'before': 42},
    {'before': 'older-key'},
    {'draftAccountIdentity': 'other'},
    {
      'meta': {'cwd': '/another'},
    },
    {'loadingHistory': true},
    {'hasEarlier': true},
    {
      'rows': [
        {'key': 'user'},
      ],
    },
  ]) {
    test('invalid history rejected $failure', () async {
      io.older = {
        'rows': [
          {'key': 'item'},
        ],
        ...failure,
      };
      await expectLater(save(), throwsStateError);
      expect(io.disk, isEmpty);
    });
  }
  testWidgets(
    'save via chat, reopen disconnected, filter, read and confirm deletion',
    (t) async {
      store.dispose();
      await io.events.close();
      await start();
      t.view.physicalSize = const Size(360, 780);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await tap(find.byTooltip('会话详情与工作区'));
      await tap(find.text('保存离线记录'));
      await tap(find.text('包含更早消息'));
      expect(find.textContaining('加密保存 4'), findsOneWidget);
      await tap(find.text('完成'));
      await tap(find.byTooltip('对话列表'));
      await tap(find.text('切换电脑'));
      io.calls.clear();
      io.offline = true;
      await tap(find.byTooltip('电脑操作').first);
      await tap(find.text('离线记录 · studio'));
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.enterText(find.byType(TextField), '未知');
      await t.pumpAndSettle();
      expect(find.text('没有匹配的记录'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'Atlas');
      await t.pumpAndSettle();
      await tap(find.text('修复分支切换时的闪烁'));
      expect(find.text('本机副本 · 只读'), findsOneWidget);
      expect(find.byTooltip('发送'), findsNothing);
      await tap(find.byTooltip('本机草稿'));
      await t.enterText(find.byType(TextField), '补充测试');
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      await tap(find.text('取消'));
      await tap(find.text('保存草稿'));
      expect(io.vault.values, contains('补充测试'));
      await tap(find.byTooltip('查找离线内容'));
      await t.enterText(find.byType(TextField), '较早的消息');
      await t.pumpAndSettle();
      expect(find.textContaining('1 条记录'), findsOneWidget);
      await tap(find.text('我'));
      expect(find.text('较早的消息').hitTestable(), findsOneWidget);
      await tap(find.byTooltip('回到副本开头'));
      expect(find.text('本机副本 · 只读'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      await tap(find.byTooltip('清空本机副本'));
      await tap(find.text('取消'));
      expect(io.disk, isNotEmpty);
      await tap(find.byTooltip('清空本机副本'));
      await tap(find.text('删除副本'));
      expect(io.disk, isEmpty);
      expect(io.calls, isEmpty);
      expect(io.writes, isEmpty);
      expect(t.takeException(), isNull);
    },
  );
}
