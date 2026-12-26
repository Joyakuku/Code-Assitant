import 'dart:async';
import 'package:code_assistant/history_image.dart';
import 'package:code_assistant/passive_scope.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/reference_inline.dart';
import 'package:code_assistant/reply_files.dart';
import 'package:code_assistant/session_window.dart';
import 'window_media_fixture.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'reply_fixture.dart';

void main() {
  late Workbench w;
  late WindowMediaFixture io;
  late ProviderContainer store;
  late WindowReader reader;
  setUp(() async {
    io = WindowMediaFixture()..sample();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
    reader = WindowReader(w, w.chats[1]);
    io.calls.clear();
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    store.dispose();
    await io.events.close();
  });
  Reading current() => Reading.window(reader, reader.messages.last);
  test(
    'same key in main never supplies window file, text, image or host link',
    () async {
      final old = w.messages.last;
      await reader.load();
      final source = current();
      expect(source.root['text'], isNot(old['text']));
      expect(reader.replyFiles.files(old), isEmpty);
      expect(w.replyFiles.files(source.root), isEmpty);
      expect(
        source.replyFiles.lookup(source.root, '/demo/Atlas/app.dart'),
        isNull,
      );
      expect(
        source.replyFiles.lookup(source.root, 'https://other.invalid/doc'),
        isNull,
      );
      final ref = ReplySource(
        source,
        source.replyFiles.files(source.root).single,
      );
      expect(await ref.preview(await ref.info()), io.content);
      expect(await HistoryImage(source, 0).load(), io.content);
      expect(
        io.calls
            .where((p) => p.contains('/files/') || p.contains('desktop-images'))
            .every((p) => p.contains(second)),
        isTrue,
      );
      expect(w.messages.last, same(old));
      await reader.load();
      expect(ref.current, isFalse);
      expect(reader.replyFiles.files(source.root), isEmpty);
    },
  );
  test('window with no selected view and file on second body page', () async {
    w.view = null;
    io.pagedFile = true;
    await reader.load();
    final source = current(), row = reader.messages.last;
    final one = await source.body(row, 0, null);
    expect(bodyFiles(source, [one]), isEmpty);
    final two = await source.body(row, one['next'], one['bodyLength']);
    final file = bodyFiles(source, [one, two]).entries.single;
    final ref = ReplySource(source, file.key, body: file.value);
    expect(await ref.preview(await ref.info()), io.content);
    io.changed = true;
    await expectLater(ref.info(), throwsStateError);
    expect(w.view, isNull);
  });
  test(
    'version mismatch rejects older page and stale file descriptors',
    () async {
      await reader.load();
      final source = current(), old = reader.messages;
      final ref = ReplySource(
        source,
        reader.replyFiles.files(source.root).single,
      );
      io.older = {
        'sourceVersion': 'a' * 24,
        'rows': [
          {'key': 'prev'},
        ],
      };
      await expectLater(reader.load(earlier: true), throwsStateError);
      expect(reader.messages, same(old));
      for (final invalid in [
        {'sourceVersion': 'a' * 24},
        {'readable': false},
        {'temporary': true},
        {'provider': 'other'},
        {'draftAccountIdentity': 'b' * 64},
      ]) {
        io.rangeExtra = invalid;
        await expectLater(ref.info(), throwsStateError);
      }
      io.version = 'f' * 24;
      await expectLater(reader.load(earlier: true), throwsStateError);
      expect(io.calls.where((p) => p.contains('/files/')), isEmpty);
    },
  );
  test(
    'pagination keeps earlier file mappings separate and drops them on refresh',
    () async {
      final row = {...io.messages.last, 'key': 'past'};
      io.older = {
        'rows': [row],
        'files': [io.descriptor],
        'sourceVersion': io.version,
      };
      await reader.load();
      await reader.load(earlier: true);
      expect(reader.replyFiles.files(row).single.id, ReplyFixture.fileId);
      expect(reader.replyFiles.files(reader.messages.last), hasLength(1));
      await reader.load();
      expect(reader.replyFiles.files(row), isEmpty);
    },
  );
  test('DeepSeek image uses its own chat, checks digest and watch', () async {
    await w.choose(w.api.entries[2]);
    reader = WindowReader(w, w.chats[1]);
    await reader.load();
    final image = HistoryImage(current(), 0);
    expect(image.path, contains('/images/'));
    expect(image.path, contains(second));
    expect(await image.load(), io.content);
    io.badDigest = true;
    await expectLater(image.load(), throwsStateError);
    io.badDigest = false;
    io.watchVersion = 'c' * 24;
    await expectLater(image.load(), throwsStateError);
    expect(reader.replyFiles.files(reader.messages.last), isEmpty);
  });
  for (final close in [true, false]) {
    test('discard pending image on ${close ? 'close' : 'refresh'}', () async {
      await reader.load();
      final image = HistoryImage(current(), 0);
      final gate = io.watchBarrier = Completer<void>();
      final future = image.load();
      await Future<void>.delayed(Duration.zero);
      expect(io.ranges, hasLength(1));
      if (close) {
        reader.cancelled = true;
      } else {
        await reader.load();
      }
      gate.complete();
      await expectLater(future, throwsStateError);
      await expectLater(image.export(io.content), throwsStateError);
    });
  }
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> open(WidgetTester t) async {
    t.view.physicalSize = const Size(375, 810);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: SessionWindow(reader, () {})));
    await t.pumpAndSettle();
  }

  testWidgets(
    'window-only search anchors long lists without touching main chat',
    (t) async {
      io.long = true;
      final before = w.before, mark = w.location;
      w.view = null;
      await open(t);
      await tap(t, find.byTooltip('搜索窗口内容'));
      await t.enterText(find.byType(TextField), '案例 13');
      await t.pumpAndSettle();
      await tap(t, find.text('我'));
      expect(find.text('案例 13').hitTestable(), findsOneWidget);
      final top = t.getTopLeft(find.text('案例 13'));
      await tap(t, find.byTooltip('搜索窗口内容'));
      await tap(t, find.text('加载更早的消息并搜索'));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(t.getTopLeft(find.text('案例 13')), top);
      await tap(t, find.byTooltip('回到最新消息'));
      expect(find.byType(InlineDocumentIcon).hitTestable(), findsNWidgets(2));
      expect(find.text('notes.md'), findsNothing);
      expect(w.location, mark);
      expect(w.before, before);
      expect(w.view, isNull);
    },
  );
  testWidgets('search pop while paging rebuilds controls at large font', (
    t,
  ) async {
    t.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await open(t);
    await tap(t, find.byTooltip('搜索窗口内容'));
    final gate = io.hold = Completer<void>();
    await t.tap(find.text('加载更早的消息并搜索'));
    await t.pump();
    await t.binding.handlePopRoute();
    await t.pump(const Duration(seconds: 1));
    gate.complete();
    await t.pumpAndSettle();
    expect(reader.busy, isFalse);
    expect(reader.messages.first['key'], 'older');
    expect(
      t
          .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.search))
          .onPressed,
      isNotNull,
    );
    expect(t.takeException(), isNull);
  });
}
