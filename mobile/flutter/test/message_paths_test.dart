import 'dart:convert';
import 'package:code_assistant/reference_inline.dart';
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/message_paths.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/passive_scope.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'reply_fixture.dart';
import 'side_fixture.dart';
import 'side_reply_fixture.dart';
import 'window_media_fixture.dart';

void main() {
  for (final value in [
    '[样例](https://bad.invalid/path)',
    '[样例](mailto:me@invalid)',
    '[样例](javascript:alert(1))',
    '[样例](//host/path)',
    '[样例](%2f%2fhost/a)',
    '[样例](https%3A%2F%2Fhost/a)',
    '[样例](file://host/a)',
    '[样例](a%00b)',
    '[样例](a%0Ab)',
    '[样例](a%zzb)',
    '[样例](a%E2%80%AEb)',
    '[样例](a%FF)',
    '[样例](#header)',
    '[样例](?a)',
    '[样例](a\u200fb)',
    '`[样例](x.md)`',
    '~~~md\n![图](x.png)\n~~~',
    '```\n:codex-file-citation{path="demo"}\n```',
    '    [样例](x.md)',
    r'\[样例](x.md)',
    '<code>[样例](x.md)</code>',
    '<div>\n[样例](x.md)\n</div>',
    '<img src="local.png">',
    '[样例](a.md',
    ':codex-file-citation{path="a" path="b"}',
    ':codex-file-citation{path="a" x="b"}',
    ':codex-file-citation{path="a"purpose="b"}',
    ':codex-file-citation{path=" a "}',
    ':codex-file-citation{path="a"',
    '`:codex-file-citation{path="x"}`',
    ':codex-file-citation{path="a" purpose="x" purpose="y"}',
  ]) {
    test('ignore $value', () => expect(messagePaths(value), isEmpty));
  }
  test('ordered, unique Unicode paths, drive names, citations and lines', () {
    expect(
      messagePaths(
        '[符号](<文件/行 号.md#L4-L8>) ![图](art%20work.png)\n\n'
        r'[Windows](C:\src\main.dart:34)'
        '\n\n'
        r':codex-file-citation{purpose="copy"  path="C:\\root\\a\"b.md" artifact_kind="file"}'
        '\n\n[图](art%20work.png) [笔记][n]\n\n[n]: ./doc.md:7-22',
      ),
      orderedEquals([
        '文件/行 号.md#L4-L8',
        'art work.png',
        r'C:\src\main.dart:34',
        r'C:\root\a"b.md',
        './doc.md:7-22',
      ]),
    );
  });
  test('bound input to avoid parsing an arbitrary log', () {
    expect(messagePaths('${'a' * 262144}[link](p)'), isEmpty);
    expect(messagePaths('[link](${'a' * 4097})'), isEmpty);
  });

  List<String> observe(WidgetTester t) {
    final writes = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          writes.add(call.arguments['text']);
        }
        return null;
      },
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    return writes;
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  for (final action in [
    'user',
    'image',
    'link',
    'changed',
    'removed',
    'account',
    'background',
    'close',
    'large',
  ]) {
    testWidgets('offline paths $action', (t) async {
      final copies = observe(t);
      final io = ReplyFixture()..sample();
      io.messages.first['text'] =
          ':codex-file-citation{path="./example.dart:9"}';
      io.messages.last['text'] =
          '[文档](<测试/原文件.md#L2>)\n\n![图片](assets/test.png)';
      final w = Workbench(io);
      final host = Uri.parse(machine).host;
      late String title;
      await t.runAsync(() async {
        await w.connect(machine);
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.disconnect();
        io.calls.clear();
        title = (await (await w.library.shelf(host))!.list()).single.title;
      });
      addTearDown(() async {
        w.dispose();
        await io.events.close();
      });
      if (action == 'large') {
        t.view.physicalSize = const Size(320, 680);
        t.view.devicePixelRatio = 1;
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      }
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: OfflinePage(w, host, null, w.connection),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, find.text(title));
      expect(find.textContaining('引用路径'), findsNothing);
      final icons = find.byType(InlineDocumentIcon);
      final button = switch (action) {
        'user' => icons.first,
        'image' => find.text('图片'),
        _ => icons.last,
      };
      if (button.evaluate().isEmpty) {
        await t.scrollUntilVisible(
          button,
          250,
          scrollable: find.byType(Scrollable).first,
        );
      }
      await tap(t, button);
      final expected = switch (action) {
        'user' => './example.dart:9',
        'image' => 'assets/test.png',
        _ => '测试/原文件.md#L2',
      };
      expect(find.text(expected), findsOneWidget);
      final copy = find.text('复制路径');
      expect(copy, findsOneWidget);
      final handler = t
          .widget<TextButton>(
            find.ancestor(of: copy, matching: find.bySubtype<TextButton>()),
          )
          .onPressed!;
      switch (action) {
        case 'removed':
          io.disk.clear();
        case 'account':
          io.vault.removeWhere((k, v) => k.startsWith('offline-owner:'));
        case 'changed':
          final record = io.disk.values.single;
          final body = jsonDecode(utf8.decode(record['body']));
          body.last['text'] = '另一个版本';
          record['body'] = utf8.encode(jsonEncode(body));
        case 'background':
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        case 'close':
          await t.binding.handlePopRoute();
      }
      await t.pumpAndSettle();
      if (['background', 'close'].contains(action)) {
        handler();
        await t.pumpAndSettle();
      } else {
        await tap(t, copy);
      }
      if ([
        'changed',
        'removed',
        'account',
        'background',
        'close',
      ].contains(action)) {
        expect(copies, isEmpty);
        expect(find.text(expected), findsNothing);
      } else {
        expect(copies, [expected]);
        expect(find.text('已复制路径'), findsOneWidget);
      }
      expect(io.calls, isEmpty);
      expect(io.writes, isEmpty);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final mode in ['main', 'window', 'side', 'temporary']) {
    testWidgets('unlisted $mode path stays local and expires', (t) async {
      final copies = observe(t);
      final side = SideReplyFixture()..lastPart = '[路径](/demo/Atlas/app.dart)';
      final window = WindowMediaFixture()..sample();
      window.messages.last['text'] = '[路径](/demo/Atlas/app.dart)';
      final io = ['side', 'temporary'].contains(mode) ? side : window;
      final w = Workbench(io);
      late Reading r;
      await w.connect(machine);
      await w.edit('保持草稿');
      if (mode == 'window') {
        final reader = WindowReader(w, w.chats[1]);
        await reader.load();
        r = Reading.window(reader, reader.messages.last);
      } else if (mode == 'main') {
        r = Reading(w, w.messages.last);
      } else {
        final space = SideSpace(w);
        final reader = SideReader(
          space,
          (await space.directory()).find(
            mode == 'side' ? SideFixture.saved : SideFixture.temporary,
          )!,
        );
        await reader.refresh();
        r = Reading.side(reader, reader.messages.last);
      }
      addTearDown(() async {
        w.dispose();
        await side.events.close();
        await side.ledger.events.close();
        await window.events.close();
      });
      io.calls.clear();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: mode == 'main'
                ? Message(w, r.root)
                : MessagePaths.online(
                    r,
                    r.root['text'],
                    ChatBody(
                      row: r.root,
                      text: r.root['text'],
                      follow: false,
                      arrival: false,
                      fontSize: 16,
                    ),
                  ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('查看引用路径'), findsNothing);
      final links = find.byType(InlineDocumentIcon);
      expect(links, findsNWidgets(mode == 'window' ? 2 : 1));
      await tap(t, links.last);
      expect(find.text('/demo/Atlas/app.dart'), findsOneWidget);
      await tap(t, find.text('复制路径'));
      expect(copies, ['/demo/Atlas/app.dart']);
      final handler = t
          .widget<TextButton>(
            find.ancestor(
              of: find.text('已复制路径'),
              matching: find.bySubtype<TextButton>(),
            ),
          )
          .onPressed!;
      expect(w.draft, '保持草稿');
      expect(io.calls, isEmpty);
      expect(io.writes, isEmpty);
      r.root['version'] = 'd' * 24;
      handler();
      await t.pumpAndSettle();
      expect(copies, hasLength(1));
      await w.disconnect();
      await t.pumpWidget(const SizedBox());
    });
  }
}
