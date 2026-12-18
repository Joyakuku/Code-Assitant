import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_draft.dart';
import 'package:code_assistant/retained_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'fixture.dart';

class _IO extends ArchiveFixture implements DeviceVerification {
  Completer<void>? commitGate;
  bool verified = true, fail = false;
  int journalWrites = 0;
  @override
  Future<bool> verifyDevice() async => verified;
  @override
  Future<bool> replaceDraft(
    Map<String, String?> expected,
    Map<String, String?> changes,
  ) async {
    if (changes.length == 1 &&
        changes.keys.single.startsWith('offline-edit:')) {
      journalWrites++;
      await commitGate?.future;
      if (fail) throw StateError('disk');
    }
    return super.replaceDraft(expected, changes);
  }
}

void main() {
  late _IO io;
  late Workbench w;
  late OfflineShelf shelf;
  late OfflineEntry entry;
  late String host, key, journal, title;
  late OfflineEdit edit;
  bool disconnected() => !w.connected;
  Future<OfflineEdit> open() =>
      shelf.beginEdit(entry, disconnected: disconnected);
  Future<bool> stage(String text) =>
      edit.stage(TextEditingValue(text: text), disconnected: disconnected);
  Future<void> setup() async {
    io = _IO();
    w = Workbench(io);
    await w.connect(machine);
    host = w.host;
    key = w.draftKey;
    journal = 'offline-edit:$key';
    title = w.view!.chat.title;
    await w.edit('原稿');
    await OfflineCapture(w).capture(history: false, progress: (_) {});
    await w.disconnect();
    shelf = (await w.library.shelf(host))!;
    entry = (await shelf.list()).single;
    edit = await open();
    io.calls.clear();
  }

  Future<void> finish() async {
    expect(io.calls, isEmpty);
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  }

  group('offline checkpoints', () {
    setUp(setup);
    tearDown(finish);
    test(
      'unconfirmed input never changes active draft or pending messages',
      () async {
        expect(await stage('暂存'), true);
        expect(io.vault['draft:$key'], '原稿');
        expect(io.vault['outbox:$key'], isNull);
        expect((await shelf.draft(entry)).text, '原稿');
        expect((await open()).restored!.text, '暂存');
      },
    );
    test(
      'restore directed selection without retaining the keyboard composition',
      () async {
        const selection = TextSelection(baseOffset: 5, extentOffset: 1);
        await edit.stage(
          const TextEditingValue(
            text: '中文🌙字',
            selection: selection,
            composing: TextRange(start: 0, end: 2),
          ),
          disconnected: disconnected,
        );
        final value = (await open()).restored!;
        expect(value.selection, selection);
        expect(value.composing, TextRange.empty);
      },
    );
    test('invalid offset inside a surrogate pair falls back to end', () async {
      await edit.stage(
        const TextEditingValue(
          text: '🌙',
          selection: TextSelection.collapsed(offset: 1),
        ),
        disconnected: disconnected,
      );
      expect((await open()).restored!.selection.baseOffset, 2);
    });
    test(
      'returning to the original immediately removes temporary text',
      () async {
        expect(await stage('first'), true);
        expect(await stage('原稿'), true);
        expect(io.vault[journal], isNull);
        expect((await open()).restored, isNull);
      },
    );
    test(
      'empty body remains an explicit edit until clearing is confirmed',
      () async {
        await stage('');
        expect((await open()).restored!.text, '');
        expect((await shelf.draft(entry)).text, '原稿');
      },
    );
    test(
      'ten thousand edits coalesce into one final value behind a slow commit',
      () async {
        io.commitGate = Completer<void>();
        final first = stage('0');
        for (var n = 1; n <= 10000; n++) {
          expect(identical(stage('$n'), first), true);
        }
        io.commitGate!.complete();
        expect(await first, true);
        expect(io.journalWrites, 2);
        expect((await open()).restored!.text, '10000');
      },
    );
    test(
      'no-op and actual edit in the same event loop keep the latest value',
      () async {
        final first = stage('原稿');
        final second = stage('later');
        expect(await first, true);
        expect(await second, true);
        expect((await open()).restored!.text, 'later');
      },
    );
    test('explicit save clears temporary text in the same change', () async {
      await stage('updated');
      await shelf.saveDraft(
        edit.original,
        'updated',
        edit: edit,
        disconnected: disconnected,
      );
      expect(io.vault[journal], isNull);
      expect(io.vault['draft:$key'], 'updated');
      expect((await open()).restored, isNull);
    });
    test('move to outbox removes checkpoint and cannot be replayed', () async {
      await stage('one');
      Future<LocalDraft> move() => shelf.changeMail(
        edit.original,
        'one',
        edit: edit,
        disconnected: disconnected,
      );
      expect((await move()).box.items.single.text, 'one');
      expect(io.vault[journal], isNull);
      await expectLater(move(), throwsStateError);
      expect((await shelf.draft(entry)).box.items.single.text, 'one');
    });
    test('store fails closed on a second offline editor', () async {
      final other = await open();
      await stage('first');
      expect(
        await other.stage(
          const TextEditingValue(text: 'second'),
          disconnected: disconnected,
        ),
        false,
      );
      expect((await open()).restored!.text, 'first');
    });
    for (final field in [
      'offline-owner',
      'draft',
      'quotes',
      'files',
      'composition',
      'pending',
      'outbox',
      'offline-edit',
    ]) {
      test('commit compares $field atomically before writing', () async {
        io.commitGate = Completer<void>();
        final pending = stage('later');
        final name = field == 'offline-owner'
            ? 'offline-owner:$host'
            : '$field:$key';
        io.vault[name] = 'changed';
        io.commitGate!.complete();
        expect(await pending, false);
        expect(io.vault[name], 'changed');
        expect(edit.failed, true);
        expect(io.journalWrites, 1);
      });
    }
    for (final op in ['save', 'store']) {
      test('a newer edit cannot be erased by stale $op', () async {
        await stage('mine');
        io.vault[journal] = 'changed';
        await expectLater(
          op == 'save'
              ? shelf.saveDraft(
                  edit.original,
                  'mine',
                  edit: edit,
                  disconnected: disconnected,
                )
              : shelf.changeMail(
                  edit.original,
                  'mine',
                  edit: edit,
                  disconnected: disconnected,
                ),
          throwsStateError,
        );
        expect(io.vault[journal], 'changed');
        expect(io.vault['draft:$key'], '原稿');
        expect(io.vault['outbox:$key'], isNull);
      });
    }
    test('pending receipt prevents restore or overwriting', () async {
      await stage('private');
      io.vault['pending:$key'] = 'unknown';
      final locked = await open();
      expect(locked.original.locked, true);
      expect(locked.restored, isNull);
      expect(
        () => locked.stage(
          const TextEditingValue(text: 'write'),
          disconnected: disconnected,
        ),
        throwsStateError,
      );
    });
    test('same user with changed draft cannot restore an old edit', () async {
      await stage('private');
      io.vault['draft:$key'] = 'newer';
      expect((await open()).restored, isNull);
    });
    test('save is not retried on unconfirmed storage', () async {
      io.fail = true;
      expect(await stage('first'), false);
      expect(await edit.settle(), false);
      expect(() => stage('second'), throwsStateError);
      expect(io.journalWrites, 1);
    });
    for (final bad in [
      '{',
      '[]',
      jsonEncode([1, 'wrong', 'private', null]),
    ]) {
      test('corrupt edit ignored $bad', () async {
        io.vault[journal] = bad;
        final fresh = await open();
        expect(fresh.restored, isNull);
        expect(fresh.original.text, '原稿');
      });
    }
    test('size and disconnection checks precede storage', () async {
      expect(() => stage('x' * 100001), throwsStateError);
      expect(
        () => edit.stage(
          const TextEditingValue(text: 'x'),
          disconnected: () => false,
        ),
        throwsStateError,
      );
      expect(io.journalWrites, 0);
      expect(await stage('x' * 100000), true);
      expect((await open()).restored!.text.length, 100000);
    });
    test('new detached marker cannot reuse a previous retained edit', () async {
      await w.remove(host, retain: true);
      final grant = (await w.library.unlockRetained(() => true))!;
      shelf = await grant.open(host);
      edit = await open();
      await stage('private');
      grant.close();
      await expectLater(open(), throwsStateError);
      await w.connect(machine);
      expect(w.draft, '原稿');
      await w.disconnect();
      await w.remove(host, retain: true);
      shelf = await (await w.library.unlockRetained(() => true))!.open(host);
      expect((await open()).restored, isNull);
      io.calls.clear();
    });
  });
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> navigate(WidgetTester t) async {
    await tap(t, find.text('验证屏幕锁'));
    await tap(t, find.text(host));
    await tap(t, find.text(title));
    await tap(t, find.byTooltip('本机草稿'));
  }

  Future<void> start(WidgetTester t, {bool retained = false}) async {
    await t.runAsync(() async {
      await setup();
      if (retained) await w.remove(host, retain: true);
    });
    addTearDown(finish);
    await t.pumpWidget(
      MaterialApp(
        home: retained
            ? RetainedPage(w, w.connection)
            : OfflineDraftPage(shelf, entry, w, w.connection),
      ),
    );
    await t.pumpAndSettle();
    if (retained) await navigate(t);
  }

  for (final retained in [false, true]) {
    testWidgets('immediate backgrounding during editing, retained $retained', (
      t,
    ) async {
      await start(t, retained: retained);
      await t.enterText(find.byType(TextField), '刚输入的内容');
      await t.pump();
      await pause(t);
      expect(find.text('刚输入的内容'), findsNothing);
      await resume(t);
      if (retained) {
        expect(find.text('刚输入的内容'), findsNothing);
        io.verified = false;
        await tap(t, find.text('验证屏幕锁'));
        expect(find.text(host), findsNothing);
        io.verified = true;
        await navigate(t);
        expect(find.textContaining('已恢复上次离线编辑'), findsOneWidget);
      }
      expect(find.text('刚输入的内容'), findsOneWidget);
      expect(io.vault['draft:$key'], '原稿');
      expect(io.vault[journal], isNotNull);
      expect(t.takeException(), isNull);
    });
  }

  for (final retained in [false, true]) {
    for (final action in ['存入待发', '保存草稿']) {
      testWidgets(
        'background cancels $action before checkpoint returns, retained $retained',
        (t) async {
          await start(t, retained: retained);
          io.commitGate = Completer<void>();
          await t.enterText(find.byType(TextField), '待确认');
          await t.pump();
          await t.ensureVisible(find.text(action));
          await t.pumpAndSettle();
          await t.tap(find.text(action));
          await t.pump();
          await pause(t);
          io.commitGate!.complete();
          await t.pumpAndSettle();
          await resume(t);
          if (retained) await navigate(t);
          expect(find.text('待确认'), findsOneWidget);
          expect(io.vault[journal], isNotNull);
          expect(io.vault['draft:$key'], '原稿');
          expect(io.vault['outbox:$key'], isNull);
          expect(t.takeException(), isNull);
        },
      );
    }
  }
  testWidgets('focus and selection alone create no checkpoint', (t) async {
    await start(t);
    await t.tap(find.byType(TextField));
    await t.pumpAndSettle();
    t.widget<TextField>(find.byType(TextField)).controller!.selection =
        const TextSelection.collapsed(offset: 1);
    await t.pump(const Duration(milliseconds: 300));
    expect(io.journalWrites, 0);
    expect(io.vault[journal], isNull);
  });
  testWidgets('foreground rechecks before uncovering an ordinary draft', (
    t,
  ) async {
    await start(t);
    await t.enterText(find.byType(TextField), 'pending');
    await pause(t);
    io.vault['draft:$key'] = 'externally changed';
    await resume(t);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('离线记录已变化'), findsOneWidget);
  });
  testWidgets('storage error leaves source available for copying', (t) async {
    await start(t);
    io.fail = true;
    await t.enterText(find.byType(TextField), 'copy this');
    await t.pump(const Duration(milliseconds: 250));
    await t.pumpAndSettle();
    expect(find.text('copy this'), findsOneWidget);
    expect(find.textContaining('暂存未确认'), findsOneWidget);
    expect(find.text('保存草稿'), findsNothing);
  });
  testWidgets('discard confirmation clears the recovered edit only', (t) async {
    await start(t, retained: true);
    await t.enterText(find.byType(TextField), 'discard this');
    await t.pump(const Duration(milliseconds: 250));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await tap(t, find.text('放弃修改'));
    expect(io.vault[journal], isNull);
    expect(io.vault['draft:$key'], '原稿');
  });
}

Future<void> pause(WidgetTester t) async {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    t.binding.handleAppLifecycleStateChanged(state);
  }
  await t.pumpAndSettle();
}

Future<void> resume(WidgetTester t) async {
  for (final state in [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    t.binding.handleAppLifecycleStateChanged(state);
  }
  await t.pumpAndSettle();
}
