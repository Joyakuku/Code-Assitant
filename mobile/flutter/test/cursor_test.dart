import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/draft_cursor.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_draft.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/conversation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'side_fixture.dart';
import 'archive_fixture.dart';

const _text = '开始🐾结束';
const _range = TextSelection(
  baseOffset: 5,
  extentOffset: 2,
  isDirectional: true,
  affinity: TextAffinity.upstream,
);
const _point = TextSelection.collapsed(offset: 1);

class _Delayed extends Fixture {
  Completer<void>? gate;
  bool fail = false;
  int count = 0;
  @override
  Future<void> save(String name, String? value) async {
    if (name.startsWith('cursor:')) {
      count++;
      await gate?.future;
      if (fail) throw StateError('disk');
    }
    await super.save(name, value);
  }

  @override
  Future<String?> read(String name) async {
    if (fail && name.startsWith('cursor:')) throw StateError('disk');
    return super.read(name);
  }
}

void main() {
  final raw = DraftCursor.encode(_text, _range)!;
  test(
    'preserves direction and upstream affinity without a second copy of text',
    () {
      expect(DraftCursor.parse(_text, raw), _range);
      expect(raw, isNot(contains(_text)));
      expect(DraftCursor.parse('结束🐾开始', raw), isNull);
      expect(DraftCursor.value(_text, _range).composing, TextRange.empty);
      expect(DraftCursor.value(_text, null).selection.baseOffset, _text.length);
    },
  );
  for (final (i, value) in [
    null,
    '',
    '[]',
    '[',
    'x' * 181,
    jsonEncode([2, ...(jsonDecode(raw) as List).skip(1)]),
    for (final offset in [-1, 3, 7, 1.2, '3'])
      jsonEncode([1, jsonDecode(raw)[1], offset, 0, false, true]),
    jsonEncode([1, jsonDecode(raw)[1], 0, 3, false, true]),
  ].indexed) {
    test(
      'invalid cursor $i defaults to end',
      () => expect(DraftCursor.parse(_text, value), isNull),
    );
  }
  test(
    'empty draft, end and invalid UTF-16 selection need no position record',
    () {
      for (final at in [3, -1, 6, 8]) {
        expect(
          DraftCursor.encode(_text, TextSelection.collapsed(offset: at)),
          isNull,
        );
      }
      expect(
        DraftCursor.encode('', const TextSelection.collapsed(offset: 0)),
        isNull,
      );
    },
  );
  test(
    'writes coalesce while blocked and reads observe latest value',
    () async {
      final io = _Delayed()..gate = Completer();
      final c = DraftCursors(io);
      final pending = c.write('first', _text, _point);
      await Future<void>.delayed(Duration.zero);
      for (var i = 0; i < 40; i++) {
        c.write('first', _text, i.isEven ? _point : _range);
      }
      final restoring = c.read('first', _text);
      io.gate!.complete();
      await pending;
      expect(await restoring, _range);
      expect(io.count, 2);
      expect(await c.read('second', _text), isNull);
      await io.events.close();
    },
  );
  test('a delayed cursor cannot return after a clear', () async {
    final io = _Delayed()..gate = Completer();
    final c = DraftCursors(io);
    c.write('first', _text, _point);
    await Future<void>.delayed(Duration.zero);
    c.write('first', '', null);
    io.gate!.complete();
    expect(await c.read('first', _text), isNull);
    expect(io.vault, isEmpty);
    await io.events.close();
  });
  test('cursor storage errors do not lose text or prevent sending', () async {
    final io = _Delayed()..fail = true;
    final w = Workbench(io);
    await w.connect(machine);
    await w.edit(_text, selection: _point);
    await w.disconnect();
    await w.connect(machine);
    expect(w.draft, _text);
    expect(w.cursor, isNull);
    expect(await w.act(w.view!, 'send'), isTrue);
    expect(io.bodies.single['text'], _text);
    w.dispose();
    await io.events.close();
  });
  group('main editor', () {
    late ArchiveFixture io;
    late Workbench w;
    late ProviderContainer store;
    setUp(() async {
      io = ArchiveFixture();
      store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      w = store.read(workbenchProvider);
      await w.connect(machine);
    });
    tearDown(() async {
      store.dispose();
      await io.events.close();
    });
    for (final entry in ['desktop', 'cli', 'deep']) {
      test('$entry survives suspend and isolates changed account', () async {
        if (entry != 'desktop') {
          await w.choose(
            w.api.entries.singleWhere(
              (e) => entry == 'deep' ? e.deep : e.id == cli,
            ),
          );
        }
        await w.edit(_text, selection: _range);
        await w.disconnect(pause: true);
        w.suspended = false;
        await w.connect(machine, resuming: true);
        expect(w.cursor, _range);
        final ticket = w.generation, key = w.draftKey;
        io.account = 'd' * 64;
        await w.refresh();
        w.rememberCursor(ticket, key, _text, _point);
        expect(w.cursor, isNull);
        expect(io.writes, isEmpty);
      });
    }
    test(
      'unknown receipt preserves selection until an accepted query',
      () async {
        await w.edit(_text, selection: _range);
        final key = w.draftKey;
        io.lose = true;
        expect(await w.act(w.view!, 'send'), isFalse);
        await w.disconnect();
        io.lose = false;
        await w.connect(machine);
        expect(w.cursor, _range);
        io.receiptStatus = 'accepted';
        await w.checkMessage();
        expect(w.cursor, isNull);
        expect(io.vault['cursor:$key'], isNull);
        expect(io.bodies, hasLength(1));
      },
    );
    test(
      'moving draft to local outbox resets cursor and keeps body literal',
      () async {
        await w.edit(_text, selection: _point);
        await w.storeMessage(w.generation, w.outbox);
        expect(w.cursor, isNull);
        expect(w.outbox.items.single.text, _text);
        expect(await w.cursors.read(w.draftKey, _text), isNull);
      },
    );
    testWidgets(
      'selection-only edit survives widget replacement, switch and reconnect',
      (t) async {
        await w.edit(_text);
        final original = w.selected!;
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: store,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        TextEditingController editor() => t
            .widget<TextField>(
              find.descendant(
                of: find.byType(Conversation),
                matching: find.byType(TextField),
              ),
            )
            .controller!;
        editor().selection = _range;
        expect(w.cursor, _range);
        w.navigation++;
        await w.refresh();
        await t.pumpAndSettle();
        expect(editor().selection, _range);
        await w.open(w.chats.singleWhere((c) => c.id == second));
        expect(w.view, isNotNull);
        await t.pumpAndSettle();
        await w.edit(_text);
        await t.pumpAndSettle();
        expect(editor().selection.extentOffset, _text.length);
        editor().selection = _point;
        await w.open(original);
        await t.pumpAndSettle();
        expect(editor().selection, _range);
        await w.disconnect();
        await t.pumpAndSettle();
        await w.connect(machine);
        await t.pumpAndSettle();
        expect(editor().selection, _range);
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      },
    );
    testWidgets('a user edit saves the cursor, not the composing range', (
      t,
    ) async {
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      await t.showKeyboard(
        find.descendant(
          of: find.byType(Conversation),
          matching: find.byType(TextField),
        ),
      );
      t.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: _text,
          selection: _point,
          composing: TextRange(start: 0, end: 2),
        ),
      );
      await t.pump();
      expect(w.draft, _text);
      await w.disconnect();
      await t.pumpAndSettle();
      await w.connect(machine);
      await t.pumpAndSettle();
      final c = t
          .widget<TextField>(
            find.descendant(
              of: find.byType(Conversation),
              matching: find.byType(TextField),
            ),
          )
          .controller!;
      expect(c.value.selection, _point);
      expect(c.value.composing, TextRange.empty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    });
    testWidgets(
      'offline draft shares the selected range and changed text safely',
      (t) async {
        await w.edit(_text, selection: _range);
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        final shelf = (await w.library.shelf(w.host, scope: w.scope))!;
        final entry = (await shelf.list()).single;
        await w.disconnect();
        io.calls.clear();
        await t.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        OfflineDraftPage(shelf, entry, w, w.connection),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await t.tap(find.text('open'));
        await t.pumpAndSettle();
        final field = find.byType(TextField).last;
        expect(t.widget<TextField>(field).controller!.selection, _range);
        await t.enterText(field, '修改后');
        t.widget<TextField>(field).controller!.selection = _point;
        await t.pumpAndSettle();
        await t.ensureVisible(find.text('保存草稿'));
        await t.tap(find.text('保存草稿'));
        await t.pumpAndSettle();
        expect(io.calls, isEmpty);
        await w.connect(machine);
        expect(w.draft, '修改后');
        expect(w.cursor, _point);
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      },
    );
  });
  for (final temporary in [false, true]) {
    testWidgets(
      'side editor temporary=$temporary restores and isolates selection',
      (t) async {
        final io = SideFixture();
        final w = Workbench(io);
        await w.connect(machine);
        addTearDown(() async {
          w.dispose();
          await io.ledger.events.close();
          await io.events.close();
        });
        await w.edit(_text, selection: _point);
        final space = SideSpace(w);
        final thread = (await space.directory()).find(
          temporary ? SideFixture.temporary : SideFixture.saved,
        )!;
        final r = SideReader(space, thread);
        await r.refresh();
        await r.edit(_text, selection: _range);
        Future<void> show(SideReader reader) async {
          await t.pumpWidget(
            MaterialApp(home: SideConversation(reader, key: ObjectKey(reader))),
          );
          await t.pumpAndSettle();
        }

        final second = SideReader(space, thread);
        await show(second);
        TextEditingController editor() =>
            t.widget<TextField>(find.byType(TextField).last).controller!;
        expect(editor().selection, _range);
        editor().selection = const TextSelection.collapsed(offset: 4);
        final next = SideReader(space, thread);
        await show(next);
        expect(editor().selection.extentOffset, 4);
        expect(w.cursor, _point);
        expect(io.vault.containsKey('cursor:${next.key}'), !temporary);
        await t.pumpWidget(const SizedBox());
        if (temporary) {
          await space.manage(w.view!, end: thread);
          expect(w.temporaryDrafts, isEmpty);
        } else {
          final follow = SideReader(space, thread);
          await follow.refresh();
          await follow.act(follow.view!, 'send');
          expect(follow.cursor, isNull);
          expect(await w.cursors.read(follow.key, _text), isNull);
        }
        await w.disconnect();
      },
    );
  }
}
