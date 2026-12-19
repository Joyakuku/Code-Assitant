import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/conversation.dart' show CodeBlock;
import 'package:code_assistant/document_reader.dart';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/preferences.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'document_fixture.dart';
import 'fixture.dart';
import 'process_fixture.dart';

class _IO extends ArchiveFixture {
  Completer<String?>? delay;
  Completer<void>? started;
  bool fail = false;
  final reads = <String>[];
  final ops = <String>[];
  @override
  Future<String?> read(String name) async {
    reads.add(name);
    if (name.startsWith('preferences:')) {
      started?.complete();
      if (fail) throw StateError('unavailable');
      if (delay != null) return delay!.future;
    }
    return super.read(name);
  }

  @override
  Future<Object?> archiveRequest(Json request) {
    ops.add(request['op']);
    return super.archiveRequest(request);
  }
}

const prefs = DisplayPreferences(
  theme: 'dark',
  fontSize: 20,
  wrapCode: true,
  expandInput: false,
  expandOutput: false,
  syncSaved: true,
  alerts: true,
  unread: {'private'},
  hidden: {'other'},
  extra: {'unknown': 'private'},
);

void main() {
  group('offline reading style', () {
    late _IO io;
    late Workbench w;
    late OfflineShelf shelf;
    late OfflineEntry e;
    late String key, host, scope;
    setUp(() async {
      io = _IO();
      w = Workbench(io);
      await w.connect(machine);
      host = w.host;
      scope = w.scope;
      key = preferenceKey(scope);
      await OfflineCapture(w).capture(history: false, progress: (_) {});
      await w.disconnect();
      shelf = (await w.library.shelf(host))!;
      e = (await shelf.directory()).entries.single;
      io.vault[key] = prefs.encoded;
      io.calls.clear();
      io.reads.clear();
      io.ops.clear();
    });
    tearDown(() async {
      expect(io.calls, isEmpty);
      expect(io.writes, isEmpty);
      w.dispose();
      await io.events.close();
    });
    OfflineEntry edit(Json changes) => OfflineEntry(
      e.id,
      jsonEncode({...jsonDecode(e.header) as Json, ...changes}),
      e.size,
    );

    test('only display fields survive and no body is opened', () async {
      final p = await shelf.readingPreferences([e, e]);
      expect(p.theme, 'dark');
      expect(p.fontSize, 20);
      expect(p.wrapCode, true);
      expect(p.expandInput || p.expandOutput, false);
      expect(p.alerts || p.syncSaved || p.delta, false);
      expect(p.unread, isEmpty);
      expect(p.hidden, isEmpty);
      expect(p.extra, isEmpty);
      expect(p.startup, 'empty');
      expect(io.ops, isEmpty);
      expect(io.reads.where((n) => !n.startsWith('offline-owner:')), [key]);
      expect(w.preferences.theme, 'system');
    });
    for (final scenario in [
      'empty',
      'damaged',
      'foreign owner',
      'different computer',
      'invalid scope',
      'wrong binding',
      'empty binding',
      'invalid type',
    ]) {
      test('no preference lookup for $scenario', () async {
        final entries = switch (scenario) {
          'empty' => <OfflineEntry>[],
          'damaged' => [OfflineEntry.damaged(e.id, 0)],
          'foreign owner' => [
            edit({
              'scope': jsonEncode([
                host,
                jsonEncode(['g', 'other']),
              ]),
            }),
          ],
          'different computer' => [
            edit({
              'scope': jsonEncode(['other.demo.ts.net', jsonDecode(scope)[1]]),
            }),
          ],
          'invalid scope' => [
            edit({'scope': 'invalid'}),
          ],
          'wrong binding' => [
            edit({'binding': 'changed'}),
          ],
          'empty binding' => [
            edit({'binding': ''}),
          ],
          _ => [
            edit({'scope': 1}),
          ],
        };
        final p = await shelf.readingPreferences(entries);
        expect(p.theme, 'system');
        expect(io.reads.every((n) => n.startsWith('offline-owner:')), true);
      });
    }
    test('a mismatched host fails even with the same owner digest', () async {
      const other = 'other.demo.ts.net';
      await w.library.bind(other, scope);
      final wrong = (await w.library.shelf(other))!;
      expect((await wrong.readingPreferences([e])).theme, 'system');
      expect(io.reads, isNot(contains(key)));
    });
    test('skip broken metadata and read the latest style once', () async {
      expect(
        (await shelf.readingPreferences([
          OfflineEntry.damaged(e.id, 1),
          edit({'binding': 'foreign'}),
          e,
        ])).theme,
        'dark',
      );
      io.vault[key] = prefs.change(theme: 'light').encoded;
      expect((await shelf.readingPreferences([e])).theme, 'light');
      expect(io.reads.where((v) => v == key), hasLength(2));
    });
    for (final value in [null, '{', '[]', '{"version":2}', 'error']) {
      test('missing or corrupt style leaves history readable $value', () async {
        io.fail = value == 'error';
        await io.save(key, value);
        expect((await shelf.readingPreferences([e])).fontSize, 17);
        expect((await shelf.read(e)).messages, isNotEmpty);
        expect(io.vault[key], value);
      });
    }
    test('revocation before read does not look up preferences', () async {
      await w.library.reject(host);
      await expectLater(
        shelf.readingPreferences([e]),
        throwsA(isA<OfflineAccessDenied>()),
      );
      expect(io.reads, isNot(contains(key)));
    });
    for (final revoke in [true, false]) {
      test('discard delayed settings after access change $revoke', () async {
        io.started = Completer<void>();
        io.delay = Completer<String?>();
        final pending = shelf.readingPreferences([e]);
        await io.started!.future;
        final changed = revoke
            ? w.library.reject(host)
            : io.save('offline-owner:$host', 'f' * 64);
        io.delay!.complete(prefs.encoded);
        await expectLater(pending, throwsStateError);
        await changed;
      });
    }
  });

  Future<void> show(
    WidgetTester t,
    ArchiveFixture io, {
    String mode = 'dark',
    double scale = 1,
  }) async {
    final w = Workbench(io);
    addTearDown(() async {
      w.dispose();
      await io.events.close();
    });
    late String host;
    await t.runAsync(() async {
      await w.connect(machine);
      host = w.host;
      await OfflineCapture(w).capture(
        history: false,
        progress: (_) {},
        attachments: io is DocumentFixture,
        processes: io is ProcessFixture,
      );
      io.vault[preferenceKey(w.scope)] = prefs.change(theme: mode).encoded;
      await w.disconnect();
      io.calls.clear();
    });
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: OfflinePage(w, host, null, w.connection),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    addTearDown(() => expect(io.calls, isEmpty));
  }

  final title = find.text('修复分支切换时的闪烁');
  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Brightness mode(WidgetTester t, Finder f) =>
      Theme.of(t.element(f)).brightness;
  testWidgets('dark archive, search, draft and code use the offline style', (
    t,
  ) async {
    await show(t, ArchiveFixture());
    expect(mode(t, title), Brightness.dark);
    await tap(t, title);
    expect(t.widget<CodeBlock>(find.byType(CodeBlock)).size, 18);
    expect(
      find.descendant(
        of: find.byType(CodeBlock),
        matching: find.byType(SingleChildScrollView),
      ),
      findsNothing,
    );
    await tap(t, find.byTooltip('查找离线内容'));
    expect(mode(t, find.text('查找离线内容')), Brightness.dark);
    await t.pageBack();
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('本机草稿'));
    expect(mode(t, find.text('本机草稿')), Brightness.dark);
    expect(t.widget<TextField>(find.byType(TextField)).style?.fontSize, 20);
  });
  testWidgets('only a saved complete result offers whole-message copy', (
    t,
  ) async {
    final io = ProcessFixture();
    io.messages.last
      ..['phase'] = 'final_answer'
      ..['text'] = '最终结果';
    io.messages.insertAll(2, [
      {
        'key': 'progress',
        'role': 'assistant',
        'phase': 'commentary',
        'text': '进度说明',
      },
      {
        'key': 'summary',
        'role': 'activity',
        'kind': 'reasoning',
        'text': '摘要文字',
      },
      {
        'key': 'partial',
        'role': 'assistant',
        'phase': 'final_answer',
        'truncated': true,
        'text': '前半段',
      },
    ]);
    t.view.physicalSize = const Size(600, 1450);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await show(t, io);
    await tap(t, title);
    await tap(t, find.text('展开执行详情'));
    expect(find.text('进度'), findsOneWidget);
    expect(find.text('摘要文字'), findsOneWidget);
    expect(find.text('最终结果', findRichText: true), findsOneWidget);
    expect(find.byTooltip('复制'), findsOneWidget);
    expect(find.text('复制完整内容'), findsNothing);
  });
  testWidgets('system brightness remains live in the archive', (t) async {
    final platform = t.binding.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    platform.platformBrightnessTestValue = Brightness.light;
    await show(t, ArchiveFixture(), mode: 'system');
    expect(mode(t, title), Brightness.light);
    platform.platformBrightnessTestValue = Brightness.dark;
    await t.pumpAndSettle();
    expect(mode(t, title), Brightness.dark);
    await tap(t, title);
    platform.platformBrightnessTestValue = Brightness.light;
    await t.pumpAndSettle();
    expect(mode(t, find.byTooltip('本机草稿')), Brightness.light);
  });
  testWidgets('light overrides dark system and delete confirmation follows', (
    t,
  ) async {
    final platform = t.binding.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    platform.platformBrightnessTestValue = Brightness.dark;
    await show(t, ArchiveFixture(), mode: 'light');
    await tap(t, find.byTooltip('删除副本 · 修复分支切换时的闪烁'));
    expect(mode(t, find.text('删除本机副本？')), Brightness.light);
    await tap(t, find.text('取消'));
    expect(title, findsOneWidget);
  });
  testWidgets('late preference read times out without blocking local history', (
    t,
  ) async {
    final io = _IO();
    final w = Workbench(io);
    addTearDown(() async {
      w.dispose();
      await io.events.close();
    });
    await t.runAsync(() async {
      await w.connect(machine);
      await OfflineCapture(w).capture(history: false, progress: (_) {});
      await w.disconnect();
    });
    io.delay = Completer<String?>();
    await t.pumpWidget(
      MaterialApp(
        home: OfflinePage(w, Uri.parse(machine).host, null, w.connection),
      ),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    expect(mode(t, title), Brightness.light);
    io.delay!.complete(prefs.encoded);
    await t.pumpAndSettle();
    expect(mode(t, title), Brightness.light);
    await tap(t, title);
    expect(t.widget<CodeBlock>(find.byType(CodeBlock)).size, 15);
  });
  testWidgets('double size keeps saved directory and controls accessible', (
    t,
  ) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await show(t, ArchiveFixture(), scale: 2);
    await tap(t, title);
    expect(find.byTooltip('本机草稿'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets('verified document and source retain the reader style', (
    t,
  ) async {
    await show(t, DocumentFixture());
    await tap(t, title);
    await tap(t, find.text('验证手册.md'));
    final reader = find.byType(DocumentReader);
    expect(t.widget<DocumentReader>(reader).fontSize, 20);
    expect(mode(t, reader), Brightness.dark);
    await tap(t, find.byTooltip('查看源码'));
    expect(t.widget<DocumentReader>(reader).source, true);
    expect(mode(t, reader), Brightness.dark);
  });
  testWidgets(
    'search reveals matching steps despite collapsed input and output',
    (t) async {
      await show(t, ProcessFixture());
      await tap(t, title);
      await tap(t, find.text('展开执行详情'));
      expect(find.text('flutter test'), findsNothing);
      expect(find.text('全部通过 🌙'), findsNothing);
      await tap(t, find.byTooltip('查找离线内容'));
      await t.enterText(find.byType(TextField), '全部通过');
      await t.pumpAndSettle();
      await tap(t, find.textContaining('全部通过', findRichText: true).last);
      expect(find.text('全部通过 🌙'), findsOneWidget);
      expect(find.text('flutter test'), findsOneWidget);
    },
  );
  testWidgets('reopening a saved command restores its expanded parent', (
    t,
  ) async {
    final io = ProcessFixture();
    io.messages.last['text'] = '后续消息\n\n' * 40;
    await show(t, io);
    await tap(t, title);
    await tap(t, find.byTooltip('查找离线内容'));
    await t.enterText(find.byType(TextField), '全部通过');
    await t.pumpAndSettle();
    await tap(t, find.textContaining('全部通过', findRichText: true).last);
    final output = find.text('全部通过 🌙');
    final y = t.getTopLeft(output).dy;
    expect(output.hitTestable(), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await tap(t, title);
    expect(t.getTopLeft(output).dy, closeTo(y, 2));
    expect(find.text('flutter test'), findsOneWidget);
    expect(io.calls, isEmpty);
  });
}
