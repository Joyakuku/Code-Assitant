import 'dart:io';

import 'package:code_assistant/chat_links.dart';
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/message_paths.dart' show messagePaths;
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;

import 'fixture.dart';
import 'side_fixture.dart';

void main() {
  testWidgets(
    'signature occupies the existing lower left inset of a user bubble',
    (tester) async {
      final signature = find.text('by-碳基小模型');
      final body = find.byType(ChatSourceText);
      Future<void> show(String text, [Json fields = const {}]) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: SizedBox(
                  width: 250,
                  child: LocalMessage({
                    'role': 'user',
                    'text': text,
                    ...fields,
                  }, 18),
                ),
              ),
            ),
          ),
        );
      }

      for (final text in ['好', '请看 https://example.org/test\n第二行正文']) {
        await show(text);
        expect(signature, findsOneWidget);
        expect(tester.widget<ChatSourceText>(body).text, text);
        final source = tester.getRect(body);
        final mark = tester.getRect(signature);
        expect(mark.left, closeTo(source.left, .01));
        expect(mark.top, greaterThanOrEqualTo(source.bottom));
        final bubble = tester.getRect(find.byType(UserMessageBubble));
        expect(bubble.height, closeTo(source.height + 24, .01));
        expect(mark.bottom, lessThan(bubble.bottom));
        await show(text, {'interaction': 'response'});
        expect(signature, findsNothing);
        expect(
          tester.getSize(find.byType(UserMessageBubble)).height,
          bubble.height,
        );
      }
      for (final text in [
        '尾行\n',
        '多行\r\n第二行\r\n',
        '链接 https://example.org/\n',
      ]) {
        await show(text.replaceFirst(RegExp(r'\r?\n$'), ''));
        final contentHeight = tester.getSize(body).height;
        await show(text);
        final selectable = tester.widget<SelectableText>(
          find.byType(SelectableText),
        );
        expect(selectable.data ?? selectable.textSpan!.toPlainText(), text);
        final source = tester.getRect(body);
        final mark = tester.getRect(signature);
        expect(mark.left, closeTo(source.left, .01));
        expect(mark.top, greaterThanOrEqualTo(source.top + contentHeight));
        expect(mark.bottom, lessThanOrEqualTo(source.bottom));
        final bubble = tester.getRect(find.byType(UserMessageBubble));
        expect(bubble.height, closeTo(source.height + 24, .01));
        expect(mark.right, lessThan(bubble.right));
      }
      await show('转发', {'kind': 'functionCallOutput'});
      expect(signature, findsNothing);
      await show(' ');
      expect(signature, findsNothing);
    },
  );

  test(
    'uses only explicit web URLs or www and leaves escaped paths intact',
    () {
      expect(
        browserAddress('WWW.example.org/q?a=1&b=%E4%B8%AD#help'),
        'https://www.example.org/q?a=1&b=%E4%B8%AD#help',
      );
      expect(
        browserAddress('HTTP://example.org:8080/中文'),
        'http://example.org:8080/%E4%B8%AD%E6%96%87',
      );
      expect(
        browserAddress('https://[2001:db8::1]/test'),
        'https://[2001:db8::1]/test',
      );
      for (final input in [
        '',
        'javascript:alert(1)',
        'data:text/plain,x',
        'file:///tmp/note',
        'content://site/file',
        'intent://example.org',
        'mailto:a@example.org',
        'ftp://example.org',
        'www.txt',
        'file.md#L3',
        'C:/docs/home.txt',
        '//example.org',
        'https:/example.org',
        'https://',
        'https:///example.org',
        'https://example.org@example.net',
        'https://@example.org',
        'https://x:9@example.net',
        'https://example.org%2fother.org',
        r'https://a\@b',
        'http://host:0',
        'https://example.org:65536',
        'https://example.org:',
        'https://xx/%0d',
        'https://xx/\n',
        'https://ex ample',
        'https://example.org/\u202ehi',
        'https://example.org/${'a' * 8192}',
      ]) {
        expect(browserAddress(input), isNull, reason: input);
      }
    },
  );

  test('Chinese boundaries, parentheses, markdown labels and code', () {
    final doc = md.Document(extensionSet: chatMarkdown, encodeHtml: false);
    final html = md.HtmlRenderer().render(
      doc.parse(
        '看https://docs.example.org/wiki/A_(B_(C))。再试（www.example.org/q?x=1&y=2），'
        '以及 (http://host:8080/guide). [文档](https://example.org/guide_(A)) '
        '`https://no.example.org` file:///www.secret.org/path\n\n'
        '~~~text\nhttps://no.example.org\n~~~',
      ),
    );
    expect(html, contains('href="https://docs.example.org/wiki/A_(B_(C))"'));
    expect(html, contains('href="https://www.example.org/q?x=1'));
    expect(html, contains('href="http://host:8080/guide"'));
    expect(html, contains('href="https://example.org/guide_(A)"'));
    expect('href="'.allMatches(html), hasLength(4));
    expect(messagePaths('[网页](www.example.org) [文件](./www.example.org)'), [
      './www.example.org',
    ]);
  });

  test('browser handoff cannot enter node login or change its authority', () {
    final native = File(
      'android/app/src/main/kotlin/io/github/try2love/code_assistant/MainActivity.kt',
    ).readAsStringSync();
    final browser = native
        .split('"openWebsite" -> {')
        .last
        .split('"openRelease" ->')
        .first;
    expect(browser, contains('check(foreground && !detached)'));
    expect(browser, contains('require(BrowserUrl.allowed(raw))'));
    expect(browser, contains('Intent.CATEGORY_BROWSABLE'));
    expect(browser, contains('selector = browser'));
    expect(browser, isNot(contains('node.')));
    final login = native.split('"login" -> {').last.split('"stop" ->').first;
    expect(login, contains('node.login(host)'));
    expect(login, contains('Uri.parse(PrivateNetwork.status(1))'));
    expect(
      login,
      contains(
        'url.scheme == "https" && url.encodedAuthority == "login.tailscale.com"',
      ),
    );
    expect(login, isNot(contains('call.argument')));
  });

  List<String> observe(WidgetTester t, {bool fail = false}) {
    final calls = <String>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PrivateTransport.channel, (call) async {
      expect(call.method, 'openWebsite');
      final args = call.arguments as Map;
      expect(args.keys, ['url']);
      calls.add(args['url'] as String);
      if (fail) throw PlatformException(code: 'unavailable');
      return true;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PrivateTransport.channel, null),
    );
    return calls;
  }

  Future<void> show(
    WidgetTester t,
    String text, {
    bool user = false,
    bool localOnly = false,
    ValueChanged<String>? file,
    SelectionChangedCallback? onSelection,
  }) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              if (user) {
                return ChatSourceText(
                  text,
                  style: const TextStyle(fontSize: 16, height: 1.55),
                  onSelectionChanged: onSelection,
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: markdown(
                  context,
                  text,
                  openFile: file,
                  localOnly: localOnly,
                ).toList(),
              );
            },
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Offset at(WidgetTester t, String needle) {
    final field = find.byWidgetPredicate(
      (item) => item is EditableText && item.controller.text.contains(needle),
    );
    final state = t.state<EditableTextState>(field);
    final index = state.widget.controller.text.indexOf(needle);
    final render = state.renderEditable;
    final rect = render.getLocalRectForCaret(TextPosition(offset: index));
    return render.localToGlobal(rect.center + const Offset(3, 0));
  }

  for (final user in [false, true]) {
    testWidgets('chat body user=$user routes only tapped web text', (t) async {
      final calls = observe(t);
      final files = <String>[];
      const text =
          '看（https://a.example.org/test_(A)），再看www.docs.example.org。'
          '\n\n[官网](https://example.org/?a=1&b=2) [文件](docs/a.md#L7) '
          '`https://code.example.org`';
      await show(t, text, user: user, file: files.add);
      expect(calls, isEmpty);
      for (final needle in [
        'a.example',
        'www.docs',
        '官网',
        '文件',
        'code.example',
      ]) {
        await t.tapAt(at(t, needle));
        await t.pumpAndSettle();
      }
      expect(calls, [
        'https://a.example.org/test_(A)',
        'https://www.docs.example.org',
        'https://example.org/?a=1&b=2',
      ]);
      expect(files, user ? isEmpty : ['docs/a.md#L7']);
      if (user) {
        expect(
          t.widget<EditableText>(find.byType(EditableText)).controller.text,
          text,
        );
      }
    });

    testWidgets('long press selects instead of opening, user=$user', (t) async {
      final calls = observe(t);
      await show(t, '原文 https://example.org/guide 。', user: user);
      await t.longPressAt(at(t, 'example'));
      await t.pumpAndSettle();
      expect(
        t
            .widget<EditableText>(find.byType(EditableText))
            .controller
            .selection
            .isCollapsed,
        isFalse,
      );
      expect(calls, isEmpty);
    });
  }

  testWidgets('main and side readers keep the same links after warm handoff', (
    t,
  ) async {
    final calls = observe(t);
    late SideFixture io;
    late Workbench w;
    final items = <Json>[
      {'role': 'user', 'key': 'q-web', 'text': '查看www.ask.example.org。'},
      {
        'role': 'assistant',
        'key': 'a-web',
        'text': '[参考](https://answer.example.org)',
      },
    ];
    final side = await t.runAsync(() async {
      io = SideFixture();
      w = Workbench(io);
      io.sent.addAll(items);
      io.messages.addAll(items);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
        await io.ledger.events.close();
      });
      await w.connect(machine);
      final space = SideSpace(w);
      final reader = SideReader(
        space,
        (await space.directory()).find(SideFixture.saved)!,
      );
      await reader.refresh();
      return reader;
    });
    for (final page in <Widget>[
      Scaffold(
        body: Column(children: [for (final item in items) Message(w, item)]),
      ),
      SideConversation(side!),
      for (final child in [false, true])
        Scaffold(
          body: Column(
            children: [
              for (final item in items) LocalMessage(item, 16, side: child),
            ],
          ),
        ),
    ]) {
      await t.pumpWidget(MaterialApp(home: page));
      await t.pumpAndSettle();
      for (final needle in ['ask.example', '参考']) {
        await t.tapAt(at(t, needle));
        await t.pumpAndSettle();
      }
      expect(calls, [
        'https://www.ask.example.org',
        'https://answer.example.org',
      ]);
      calls.clear();
    }
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('unsafe and disabled links do not leave the app', (t) async {
    final calls = observe(t);
    final files = <String>[];
    await show(t, '[禁止](javascript:alert(1))', file: files.add);
    await t.tapAt(at(t, '禁止'));
    await t.pumpAndSettle();
    expect(find.text('无法打开此网址'), findsOneWidget);
    await show(t, '[离线](https://example.org)', localOnly: true);
    await t.tapAt(at(t, '离线'));
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.text('离线附件不打开链接'), findsOneWidget);
    expect(files, isEmpty);
    expect(calls, isEmpty);
  });

  testWidgets('unavailable browser has an actionable fallback', (t) async {
    final calls = observe(t, fail: true);
    final clipboard = <String>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add(call.arguments['text']);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await show(t, '[文档](https://example.org)');
    await t.tapAt(at(t, '文档'));
    await t.pumpAndSettle();
    expect(calls, ['https://example.org']);
    expect(find.textContaining('无法打开浏览器'), findsOneWidget);
    expect(clipboard, isEmpty);
    await t.tap(find.text('复制网址'));
    await t.pumpAndSettle();
    expect(clipboard, ['https://example.org']);
  });
}
