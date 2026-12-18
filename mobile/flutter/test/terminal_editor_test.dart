import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/terminal.dart';
import 'package:code_assistant/terminal_editor.dart';
import 'package:code_assistant/terminal_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart' show TerminalView;
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'terminal_fixture.dart';

TextEditingValue at(String text, int offset, [int? end]) => TextEditingValue(
  text: text,
  selection: TextSelection(baseOffset: offset, extentOffset: end ?? offset),
);

void main() {
  for (final g in ['🌤️', '🇨🇳', '👩🏽‍💻', '中', 'e\u0301', '\r\n']) {
    test('move and delete a whole cluster ${g.runes}', () {
      final text = 'a${g}z';
      final after = at(text, text.length - 1), before = at(text, 1);
      expect(editTerminalDraft(after, '←'), before);
      expect(editTerminalDraft(before, '→'), after);
      expect(editTerminalDraft(after, '退格'), at('az', 1));
      if (g.length > 1) {
        expect(editTerminalDraft(at(text, 2), '退格'), at(text, 2));
      }
    });
  }
  for (final key in ['←', '→', '↑', '↓', '退格']) {
    test('$key with no cursor stays local', () {
      const input = TextEditingValue(text: 'abc');
      expect(editTerminalDraft(input, key), input);
      expect(editTerminalDraft(at('abc', 5), key), at('abc', 5));
    });
  }
  test('selection direction does not change the deleted text', () {
    for (final value in [at('ab🐾c', 1, 4), at('ab🐾c', 4, 1)]) {
      expect(editTerminalDraft(value, '退格'), at('ac', 1));
      expect(editTerminalDraft(value, '←'), at(value.text, 1));
      expect(editTerminalDraft(value, '→'), at(value.text, 4));
      expect(editTerminalDraft(value, '清空草稿'), TextEditingValue.empty);
    }
  });
  test(
    'vertical keys keep logical columns across short lines and empty lines',
    () {
      const text = '👩‍💻xx\r\n中a\n\n';
      expect(editTerminalDraft(at(text, 5), '↓'), at(text, 10));
      expect(editTerminalDraft(at(text, 10), '↑'), at(text, 5));
      expect(editTerminalDraft(at(text, 7), '↓'), at(text, 11));
      expect(editTerminalDraft(at(text, 11), '↓'), at(text, 12));
      expect(editTerminalDraft(at(text, 13), '↑'), at(text, 12));
      expect(editTerminalDraft(at(text, 13), '↓'), at(text, 13));
      expect(editTerminalDraft(at(text, 0), '↑'), at(text, 0));
    },
  );
  test('only safe, complete candidate sets can apply the common prefix', () {
    final data = <String, dynamic>{
      'replaceStart': 3,
      'replaceEnd': 4,
      'truncated': false,
      'commonPrefixInsertText': 'lib',
      'candidates': [
        {'label': 'lib1', 'insertText': 'lib1'},
        {'label': 'lib2', 'insertText': 'lib2'},
      ],
    };
    expect(completions(data, 'cd l', 4).items.single.insert, 'lib');
    final partial = completions({...data, 'truncated': true}, 'cd l', 4);
    expect(partial.truncated, isTrue);
    expect(partial.items, hasLength(2));
    for (final bad in [
      null,
      1,
      {'label': 'bad', 'insertText': 'bad\n'},
      {'label': '\u202ex', 'insertText': 'bad'},
    ]) {
      final result = completions(
        {
          ...data,
          'candidates': [(data['candidates'] as List).first, bad],
        },
        'cd l',
        4,
      );
      expect(result.truncated, isTrue);
      expect(result.items.single.insert, 'lib1');
    }
  });
  group('verified editor', () {
    late TerminalFixture io;
    late Workbench w;
    late TerminalLink link;
    TerminalLink make() => TerminalLink(w, (_, _) {});
    setUp(() async {
      io = TerminalFixture();
      w = Workbench(io);
      await w.connect(machine);
      link = make();
      await link.attach(create: true);
      link.editor!
        ..remember(
          at(
            'private',
            3,
          ).copyWith(composing: const TextRange(start: 1, end: 3)),
        )
        ..direct = true
        ..font = 17;
    });
    tearDown(() async {
      link.dispose();
      w.dispose();
      await io.events.close();
    });
    test(
      'no persisted input or composing region, wait for first checked frame',
      () async {
        expect(io.vault.values.join(), isNot(contains('private')));
        link.dispose();
        link = make();
        io.pollGate = Completer();
        final attaching = link.attach();
        await Future<void>.delayed(Duration.zero);
        expect(link.editor, isNull);
        io.pollGate!.complete();
        await attaching;
        expect(link.editor!.value, at('private', 3));
        expect(link.editor!.font, 17);
        expect(link.editor!.direct, isTrue);
        expect(io.op('input'), isEmpty);
      },
    );
    test('new ID under the same chat never inherits the editor', () async {
      final key = link.key;
      link.dispose();
      io.id = second;
      io.vault[key] = jsonEncode({'id': second, 'uncertain': false});
      link = make();
      await link.attach();
      expect(link.editor!.value.text, isEmpty);
      expect(link.editor!.direct, isFalse);
      expect(link.editor!.font, 13);
    });
    test(
      'pause and resume allow same identity and explicit disconnect clears',
      () async {
        await w.disconnect(pause: true);
        expect(link.editor, isNull);
        w.suspended = false;
        await w.connect(machine, resuming: true);
        await Future<void>.delayed(Duration.zero);
        expect(link.editor!.value, at('private', 3));
        await w.disconnect();
        expect(w.terminalEditors, isEmpty);
      },
    );
    test('changed identity on resume clears editors', () async {
      await w.disconnect(pause: true);
      io.account = 'b' * 64;
      w.suspended = false;
      await w.connect(machine, resuming: true);
      expect(w.terminalEditors, isEmpty);
    });
    for (final reason in [
      'close',
      'missing',
      'ended',
      'permission',
      'account',
      'owner',
    ]) {
      test('$reason discards previous draft', () async {
        switch (reason) {
          case 'close':
            await link.end();
          case 'missing':
          case 'ended':
            link.dispose();
            io.missing = reason == 'missing';
            io.running = false;
            link = make();
            await link.attach();
          default:
            if (reason == 'permission') io.grant = false;
            if (reason == 'account') io.account = 'f' * 64;
            if (reason == 'owner') io.metaPatch = {'owner': 'other'};
            expect(await link.send('blocked'), isFalse);
        }
        expect(link.editor, isNull);
        expect(w.terminalEditors, isEmpty);
        expect(io.op('input'), isEmpty);
      });
    }
    test(
      'lost input clears direct mode and never resends on acknowledgement',
      () async {
        io.loseAction = 'input';
        expect(await link.send('x'), isFalse);
        await link.attach();
        expect(link.uncertain, isTrue);
        expect(link.editor!.direct, isFalse);
        expect(await link.acknowledge(), isTrue);
        expect(link.editor!.value.text, 'private');
        expect(io.op('input'), hasLength(1));
      },
    );
    test('single line limit counts Unicode code points', () async {
      io.completionPatch = {'replaceStart': 0};
      await link.complete('🚀' * 4096, 8192);
      await expectLater(link.complete('🚀' * 4097, 8194), throwsStateError);
      expect(io.op('complete'), hasLength(1));
    });
  });
  for (final change in ['text', 'selection', 'mode', 'pause', 'same']) {
    testWidgets('late completion after $change on a small phone at 200%', (
      t,
    ) async {
      final io = TerminalFixture()..completionGate = Completer();
      final w = Workbench(io);
      await w.connect(machine);
      t.view.physicalSize = const Size(340, 610);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(340, 610),
              textScaler: TextScaler.linear(2),
              viewInsets: EdgeInsets.only(bottom: 240),
            ),
            child: TerminalPage(w, w.draftKey),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('打开项目终端'));
      await t.tap(find.text('打开项目终端'));
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 500));
      final field = find.byType(TextField);
      await t.enterText(field, 'cd l');
      await t.pumpAndSettle();
      final controller = t.widget<TextField>(field).controller!;
      await t.tap(find.text('补全路径'));
      await t.pump();
      expect(io.op('complete'), hasLength(1));
      expect(find.text('正在补全'), findsOneWidget);
      switch (change) {
        case 'text':
          controller.value = at('cd z', 4);
        case 'selection':
          controller.selection = const TextSelection.collapsed(offset: 3);
        case 'mode':
          await t.tap(find.byTooltip('切换到直接输入'));
        case 'pause':
          await w.disconnect(pause: true);
        case 'same':
          await t.tap(find.text('正在补全'));
      }
      await t.pump();
      io.completionGate!.complete();
      await t.pumpAndSettle();
      expect(io.op('complete'), hasLength(1));
      expect(io.op('input'), isEmpty);
      expect(
        w.terminalEditors.values.single.value.text,
        change == 'same'
            ? 'cd lib/'
            : change == 'text'
            ? 'cd z'
            : 'cd l',
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
      w.dispose();
      await io.events.close();
    });
  }

  for (final change in [
    'pause',
    'switched',
    'revoked',
    'missing',
    '401',
    '403',
    'ended',
  ]) {
    testWidgets(
      'withhold terminal output and ignore stale copy after $change',
      (t) async {
        final io = TerminalFixture();
        final w = Workbench(io);
        await w.connect(machine);
        final clipboard = <String>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            clipboard.add(call.arguments['text']);
          }
          return null;
        });
        try {
          await t.pumpWidget(MaterialApp(home: TerminalPage(w, w.draftKey)));
          await t.pumpAndSettle();
          expect(find.byTooltip('终端操作'), findsNothing);
          await t.tap(find.text('打开项目终端'));
          await t.pumpAndSettle();
          await t.pump(const Duration(milliseconds: 450));
          await t.pumpAndSettle();
          expect(find.byType(TerminalView), findsOneWidget);
          await t.enterText(find.byType(TextField), '草稿');
          if (change == 'ended') {
            io.running = false;
            await t.pump(const Duration(milliseconds: 500));
            await t.pump(const Duration(milliseconds: 500));
            await t.pumpAndSettle();
            expect(find.text('终端已退出'), findsOneWidget);
            expect(find.byType(TerminalView), findsOneWidget);
          }
          await t.tap(find.byTooltip('终端操作'));
          await t.pumpAndSettle();
          expect(find.text('复制输出'), findsOneWidget);
          switch (change) {
            case 'pause':
              await w.disconnect(pause: true);
            case 'switched':
              await w.open(w.chats[1]);
            case 'revoked':
            case 'ended':
              io.grant = false;
              await w.refresh();
            case 'missing':
              io.missing = true;
            default:
              io.refused = int.parse(change);
          }
          for (var i = 0; i < 4; i++) {
            await t.pump(const Duration(milliseconds: 400));
          }
          await t.pumpAndSettle();
          await t.tap(find.text('复制输出'));
          await t.pumpAndSettle();
          expect(clipboard, isEmpty);
          expect(find.byType(TerminalView), findsNothing);
          expect(find.byTooltip('终端操作'), findsNothing);
          expect(find.text('草稿'), findsNothing);
          expect(io.op('input'), isEmpty);
          expect(io.op('open'), hasLength(1));
          expect(io.op('close'), isEmpty);
          if (change == '401' || change == '403' || change == 'revoked') {
            expect(w.terminalEditors, isEmpty);
          }
          expect(t.takeException(), isNull);
        } finally {
          messenger.setMockMethodCallHandler(SystemChannels.platform, null);
          await t.pumpWidget(const SizedBox());
          await t.pump(const Duration(seconds: 1));
          w.dispose();
          await io.events.close();
        }
      },
    );
  }

  testWidgets('clear and copy stay local while current', (t) async {
    final io = TerminalFixture();
    final w = Workbench(io);
    await w.connect(machine);
    final clipboard = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add(call.arguments['text']);
      }
      return null;
    });
    try {
      await t.pumpWidget(MaterialApp(home: TerminalPage(w, w.draftKey)));
      await t.pumpAndSettle();
      await t.tap(find.text('打开项目终端'));
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 450));
      await t.pumpAndSettle();
      for (final action in ['复制输出', '清屏', '复制输出']) {
        await t.tap(find.byTooltip('终端操作'));
        await t.pumpAndSettle();
        await t.tap(find.text(action));
        await t.pumpAndSettle();
      }
      expect(clipboard.single, contains('Atlas'));
      expect(
        t
            .widget<TerminalView>(find.byType(TerminalView))
            .terminal
            .buffer
            .getText()
            .trim(),
        isEmpty,
      );
      expect(io.op('input'), isEmpty);
      expect(io.op('close'), isEmpty);
    } finally {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
      w.dispose();
      await io.events.close();
    }
  });
}
