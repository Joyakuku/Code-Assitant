import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/terminal.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'terminal_fixture.dart';

void main() {
  late Workbench w;
  late TerminalFixture io;
  late TerminalLink link;
  late List<String> frames;
  void render(bool reset, String output) {
    if (reset) frames.clear();
    frames.add(output);
  }

  Future<void> start() async {
    await link.attach(create: true);
    expect(link.phase, TerminalPhase.live);
  }

  setUp(() async {
    io = TerminalFixture();
    w = Workbench(io);
    await w.connect(machine);
    frames = [];
    link = TerminalLink(w, render);
  });
  tearDown(() async {
    link.dispose();
    w.dispose();
    await io.events.close();
  });
  test('passive page and duplicate owner cannot create a PTY', () async {
    await link.attach();
    expect(link.phase, TerminalPhase.ready);
    expect(io.calls.where((p) => p.contains('terminal')), isEmpty);
    expect(() => TerminalLink(w, render), throwsStateError);
    await Future.wait([link.attach(create: true), link.attach(create: true)]);
    expect(io.op('open'), hasLength(1));
    expect(io.op('open').single['directory'], 'project');
    expect(io.op('input'), isEmpty);
    expect(frames.single, io.buffer);
  });
  test('CLI uses the original host and thread', () async {
    link.dispose();
    await w.choose(w.api.entries.singleWhere((e) => e.id == cli), null);
    link = TerminalLink(w, render);
    await start();
    expect(Uri.parse(link.route).queryParameters['host'], cli);
  });
  test('info with a changed root never opens', () async {
    io.cwd = '/different';
    await link.attach(create: true);
    expect(link.phase, TerminalPhase.paused);
    expect(io.actions, isEmpty);
    expect(io.vault[link.key], isNull);
  });
  test('lost open is resolved only by reading the saved id', () async {
    io.loseAction = 'open';
    await link.attach(create: true);
    expect(link.phase, TerminalPhase.paused);
    final id = io.id;
    link.dispose();
    link = TerminalLink(w, render);
    await link.attach();
    expect(link.id, id);
    expect(link.live, isTrue);
    expect(io.op('open'), hasLength(1));
    expect(io.polls.single.queryParameters['after'], '0');
  });
  test('missing PTY cannot be silently replaced', () async {
    await start();
    link.dispose();
    io.missing = true;
    link = TerminalLink(w, render);
    await link.attach();
    expect(link.phase, TerminalPhase.missing);
    await link.attach(create: true);
    expect(io.op('open'), hasLength(1));
    await link.end();
    expect(io.op('close'), isEmpty);
    expect(io.vault[link.key], isNull);
  });
  test('control verifies permission after the screen is visible', () async {
    await start();
    io.grant = false;
    expect(await link.send('no'), isFalse);
    expect(io.op('input'), isEmpty);
    expect(link.live, isFalse);
  });
  for (final field in [
    'owner',
    'provider',
    'auth',
    'cwd',
    'attachedParent',
    'temporary',
  ]) {
    test('rejects changed $field before opening', () async {
      io.metaPatch = {field: field == 'temporary' ? true : 'changed'};
      await link.attach(create: true);
      expect(io.actions, isEmpty);
      expect(link.phase, TerminalPhase.paused);
    });
  }
  test('surrogate pairs cannot be split by the input limit', () async {
    await start();
    final data = '${'x' * 2999}🎉${'好' * 3001}\r';
    expect(await link.send(data), isTrue);
    final chunks = io.op('input');
    expect(chunks, hasLength(3));
    expect(chunks.map((e) => utf8.decode(utf8.encode(e['data']))).join(), data);
    expect(chunks.map((e) => e['inputId']).toSet(), hasLength(3));
    expect(io.vault[link.key], isNot(contains('好')));
    expect(await link.send('x' * 65537), isFalse);
  });
  test(
    'input uncertainty survives disposal, then review only unlocks',
    () async {
      await start();
      io.loseAction = 'input';
      expect(await link.send('abc' * 2000), isFalse);
      expect(link.uncertain, isTrue);
      expect(io.op('input'), hasLength(1));
      link.dispose();
      link = TerminalLink(w, render);
      await link.attach();
      expect(link.live, isTrue);
      expect(link.canInput, isFalse);
      expect(await link.send('x'), isFalse);
      expect(await link.resize(20, 40), isFalse);
      await expectLater(link.complete('a', 1), throwsStateError);
      expect(await link.acknowledge(), isTrue);
      expect(link.canInput, isTrue);
      expect(io.op('input'), hasLength(1));
    },
  );
  test('late input receipt cannot settle another screen', () async {
    await start();
    io.inputGate = Completer();
    final write = link.send('pending');
    await Future<void>.delayed(Duration.zero);
    expect(io.op('input'), hasLength(1));
    expect(await link.send('again'), isFalse);
    link.dispose();
    link = TerminalLink(w, render);
    await link.attach();
    io.inputGate!.complete();
    expect(await write, isFalse);
    expect(link.uncertain, isTrue);
    expect(jsonDecode(io.vault[link.key]!)['uncertain'], isTrue);
  });
  test('close polls first and never closes a changed directory', () async {
    await start();
    io.cwd = '/switched';
    await link.end();
    expect(link.phase, TerminalPhase.paused);
    expect(io.op('close'), isEmpty);
    expect(io.vault[link.key], isNotNull);
  });
  test('closed and ended PTYs are released only after verification', () async {
    await start();
    await link.end();
    expect(io.op('close'), hasLength(1));
    expect(link.phase, TerminalPhase.ready);
    expect(io.vault[link.key], isNull);
    await link.attach(create: true);
    expect(link.phase, TerminalPhase.ended);
    await link.end();
    expect(io.op('close'), hasLength(1));
  });
  test('stale or invalid output must not reach the renderer', () async {
    io.reply = {'output': '🎈', 'cursor': 2};
    await link.attach(create: true);
    expect(link.live, isFalse);
    expect(frames, isEmpty);
    io.reply = {'output': '🎈', 'cursor': 45, 'reset': true};
    await link.attach();
    expect(frames.single, '🎈');
    expect(link.cursor, 45);
  });
  test(
    'disconnect invalidates a delayed read and resumes original id',
    () async {
      await start();
      final id = link.id;
      io.pollGate = Completer();
      io.buffer += 'late';
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(io.polls, isNotEmpty);
      await w.disconnect(pause: true);
      expect(link.phase, TerminalPhase.paused);
      io.pollGate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 320));
      expect(frames.single, isNot(contains('late')));
      w.suspended = false;
      await w.connect(machine, resuming: true);
      await Future<void>.delayed(Duration.zero);
      expect(link.live, isTrue);
      expect(link.id, id);
      expect(io.op('open'), hasLength(1));
      expect(frames.single, contains('late'));
    },
  );
  test(
    'completion offsets are UTF-16 boundaries and control bytes are rejected',
    () async {
      await start();
      expect((await link.complete('cd l', 4)).items.single.insert, 'lib/');
      await expectLater(link.complete('🎈', 1), throwsStateError);
      await expectLater(link.complete('a\nb', 1), throwsStateError);
      final Json data = {
        'replaceStart': 0,
        'replaceEnd': 2,
        'truncated': false,
        'candidates': [
          {'label': 'x', 'insertText': 'x\n'},
        ],
      };
      expect(completions(data, '🎈', 2).items, isEmpty);
      expect(
        () => completions({...data, 'replaceStart': 1}, '🎈', 2),
        throwsStateError,
      );
      expect(io.op('input'), isEmpty);
    },
  );
  test('draft mode respects bracketed paste and rejects injected escapes', () {
    expect(terminalDraft('one\ntwo', true), '\x1b[200~one\rtwo\x1b[201~\r');
    expect(terminalDraft('pwd', false), 'pwd\r');
    expect(() => terminalDraft('x\x1b[201~', true), throwsStateError);
  });
  test('resize and close are bound to the saved terminal', () async {
    await start();
    expect(await link.resize(1, 30), isFalse);
    expect(await link.resize(36, 20), isTrue);
    expect(io.op('resize').single['id'], io.id);
    io.account = 'c' * 64;
    await link.end();
    expect(io.op('close'), isEmpty);
  });

  for (final status in [401, 403]) {
    test(
      'completion refused $status withdraws output and clears editor',
      () async {
        await start();
        expect(link.canDisplay, isTrue);
        io.refused = status;
        await expectLater(
          link.complete('cd l', 4),
          throwsA(isA<GatewayHttpFailure>()),
        );
        expect(link.canDisplay, isFalse);
        expect(link.canInput, isFalse);
        expect(w.terminalEditors, isEmpty);
        expect(io.op('input'), isEmpty);
        io.refused = null;
        await link.attach();
        expect(link.canDisplay, isTrue);
        expect(io.op('open'), hasLength(1));
      },
    );
  }
}
