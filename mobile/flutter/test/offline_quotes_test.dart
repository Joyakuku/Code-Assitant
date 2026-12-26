import 'dart:convert';
import 'dart:typed_data';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/offline_selection.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'fixture.dart';

class _Local extends ArchiveFixture implements DeviceVerification {
  @override
  Future<bool> verifyDevice() async => true;
}

void main() {
  late _Local io;
  late Workbench w;
  late String host, key;
  late OfflineShelf shelf;
  late OfflineEntry entry;
  late Json answer;
  const text = '甲🌙乙\n第二行';
  bool live() => !w.connected;
  Future<OfflineEdit> open() => shelf.beginEdit(entry, disconnected: live);
  Future<void> start() async {
    io = _Local();
    io.messages.last['text'] = text;
    w = Workbench(io);
    await w.connect(machine);
    key = w.draftKey;
    host = w.host;
    await w.edit('原文');
    await OfflineCapture(w).capture(history: false, progress: (_) {});
    await w.disconnect();
    io.calls.clear();
    shelf = (await w.library.shelf(host))!;
    entry = (await shelf.list()).single;
    answer = (await shelf.read(entry)).messages.last;
  }

  Future<void> finish() async {
    expect(io.calls, isEmpty);
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  }

  Future<void> add(OfflineEdit editor, [TextSelection? selection]) => shelf
      .quoteAnswer(editor, answer, selection: selection, disconnected: live);
  group('local quotes', () {
    setUp(start);
    tearDown(finish);
    test('whole, reversed selection, remove and move once', () async {
      expect(entry.canQuote, true);
      await add(await open());
      await add(
        await open(),
        const TextSelection(baseOffset: 3, extentOffset: 1),
      );
      final editor = await open();
      final quotes = editor.original.quotes;
      expect(quotes.items.map((q) => q.text), [text, '🌙']);
      expect(quotes.items.first.source, answer['key']);
      await shelf.removeQuote(editor, quotes.items.first, disconnected: live);
      final next = await open();
      expect(next.original.text, '原文');
      final mail = await shelf.changeMail(
        next.original,
        '原文',
        edit: next,
        disconnected: live,
      );
      expect(mail.box.items.single.text, '> 🌙\n\n原文');
      expect(mail.quotes.items, isEmpty);
      expect(mail.text, isEmpty);
    });
    test(
      'preserves interrupted body and cursor across adding and removing',
      () async {
        final editor = await open();
        const value = TextEditingValue(
          text: '未保存的内容',
          selection: TextSelection(baseOffset: 4, extentOffset: 1),
        );
        expect(await editor.stage(value, disconnected: live), true);
        await add(editor);
        final second = await open();
        expect(second.restored, value);
        await shelf.removeQuote(
          second,
          second.original.quotes.items.single,
          disconnected: live,
        );
        expect((await open()).restored, value);
        expect(io.vault['draft:$key'], '原文');
      },
    );
    test('removing a quote cannot revive a stale checkpoint', () async {
      final editor = await open();
      await editor.stage(
        const TextEditingValue(text: '旧暂存'),
        disconnected: live,
      );
      final old = io.vault['offline-edit:$key']!;
      await add(editor);
      io.vault['offline-edit:$key'] = old;
      final second = await open();
      expect(second.restored, isNull);
      await shelf.removeQuote(
        second,
        second.original.quotes.items.single,
        disconnected: live,
      );
      expect((await open()).restored, isNull);
      expect(io.vault['offline-edit:$key'], isNull);
    });
    for (final range in [
      const TextSelection(baseOffset: 2, extentOffset: 3),
      const TextSelection(baseOffset: 0, extentOffset: 2),
      const TextSelection(baseOffset: -1, extentOffset: 1),
      const TextSelection.collapsed(offset: 1),
      const TextSelection(baseOffset: 0, extentOffset: 90),
      const TextSelection(baseOffset: 4, extentOffset: 5),
    ]) {
      test('invalid or blank selection $range', () async {
        await expectLater(add(await open(), range), throwsStateError);
        expect(io.vault['quotes:$key'], isNull);
      });
    }
    test('limit counts repeated quotes and keeps order', () async {
      for (var i = 0; i < 8; i++) {
        await add(await open());
      }
      await expectLater(add(await open()), throwsStateError);
      expect((await open()).original.quotes.items, hasLength(8));
    });
    for (final name in ['text', 'key', 'version']) {
      test('never trust supplied $name', () async {
        answer[name] = 'modified';
        await expectLater(add(await open()), throwsStateError);
        expect(io.vault['quotes:$key'], isNull);
      });
    }
    for (final name in [
      'draft',
      'pending',
      'outbox',
      'offline-edit',
      'quotes',
      'files',
      'composition',
    ]) {
      test('concurrent $name update prevents quote', () async {
        final first = await open();
        io.vault['$name:$key'] = 'changed';
        await expectLater(add(first), throwsStateError);
        expect(io.vault['$name:$key'], 'changed');
      });
    }
    test('replaced private copy cannot supply stale content', () async {
      final editor = await open();
      io.disk.values.single['header'] = 'changed';
      await expectLater(add(editor), throwsStateError);
    });
    test('truncated original cannot masquerade as full text', () async {
      final disk = io.disk.values.single;
      final rows = jsonDecode(utf8.decode(disk['body'] as Uint8List));
      rows.last['truncated'] = true;
      disk['body'] = utf8.encode(jsonEncode(rows));
      await expectLater(add(await open()), throwsStateError);
    });
    test(
      'previous build without capability is read-only for quoting',
      () async {
        final data = jsonDecode(entry.header) as Json;
        data.remove('canQuote');
        expect(
          OfflineEntry(entry.id, jsonEncode(data), entry.size).canQuote,
          false,
        );
      },
    );
    test('reject retained account despite a successful device check', () async {
      await w.remove(host, retain: true);
      shelf = await (await w.library.unlockRetained(() => true))!.open(host);
      await expectLater(add(await open()), throwsStateError);
    });
    test('revocation beats a selection', () async {
      final editor = await open();
      await w.library.reject(host);
      await expectLater(add(editor), throwsStateError);
    });
    test('never quote user messages', () async {
      answer = (await shelf.read(entry)).messages.first;
      await expectLater(add(await open()), throwsStateError);
    });
  });
  testWidgets(
    'losing a selection never quotes the whole text or resumes after background',
    (t) async {
      await t.runAsync(start);
      addTearDown(finish);
      await t.pumpWidget(
        MaterialApp(home: OfflineSelection(text, 16, w, w.connection)),
      );
      final change = t
          .widget<SelectableText>(find.byType(SelectableText))
          .onSelectionChanged!;
      change(
        const TextSelection(baseOffset: 1, extentOffset: 3),
        SelectionChangedCause.longPress,
      );
      await t.pump();
      for (final selection in [
        const TextSelection.collapsed(offset: 3),
        const TextSelection(baseOffset: 2, extentOffset: 3),
      ]) {
        change(selection, SelectionChangedCause.tap);
        await t.pump();
        expect(find.text('引用完整答复'), findsNothing);
        expect(
          t.widget<FilledButton>(find.bySubtype<FilledButton>()).onPressed,
          isNull,
        );
      }
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.byType(SelectableText), findsNothing);
      expect(find.text('已离开原页面，请返回重新选择。'), findsOneWidget);
    },
  );
  for (final scale in [1.0, 2.0]) {
    testWidgets('choose and inspect saved quote $scale', (t) async {
      await t.runAsync(start);
      addTearDown(finish);
      t.view.physicalSize = const Size(390, 830);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: OfflinePage(w, host, null, w.connection),
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await tap(find.text(entry.title));
      await tap(find.byTooltip('更多离线答复操作'));
      await tap(find.text('选择文字'));
      expect(find.text('引用完整答复'), findsOneWidget);
      final content = find.descendant(
        of: find.byType(OfflineSelection),
        matching: find.byType(SelectableText),
      );
      t.widget<SelectableText>(content).onSelectionChanged!(
        const TextSelection(baseOffset: 1, extentOffset: 3),
        SelectionChangedCause.longPress,
      );
      await t.pumpAndSettle();
      await tap(find.text('引用所选文字'));
      await tap(find.byTooltip('本机草稿'));
      await tap(find.byTooltip('查看引用 1'));
      expect(find.text('🌙'), findsOneWidget);
      await tap(find.byTooltip('收起引用'));
      await tap(find.byTooltip('移除引用 1'));
      await tap(find.text('移除引用'));
      expect(io.vault['quotes:$key'], isNull);
      expect(t.takeException(), isNull);
    });
  }
}
