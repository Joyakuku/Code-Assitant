import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/preferences.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'startup_fixture.dart';

class _Drop extends StartupFixture {
  bool dropRoute = false;
  @override
  Future<void> connect(String host, void Function(String) report) async {
    if (dropRoute) throw PrivateFailure.fromPhase('offline');
    return super.connect(host, report);
  }
}

void main() {
  testWidgets('toolbar and filled controls retain contrast in both themes', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      final data = theme(brightness);
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(brightness),
          theme: data,
          home: Scaffold(
            body: Row(
              children: [
                IconButton(onPressed: () {}, icon: const Icon(Icons.copy)),
                IconButton.filled(
                  onPressed: () {},
                  icon: const Icon(Icons.stop),
                ),
              ],
            ),
          ),
        ),
      );
      for (final (glyph, background) in [
        (Icons.copy, data.colorScheme.surface),
        (Icons.stop, data.colorScheme.primary),
      ]) {
        final foreground = IconTheme.of(
          tester.element(find.byIcon(glyph)),
        ).color!;
        final a = foreground.computeLuminance() + .05;
        final b = background.computeLuminance() + .05;
        expect(a > b ? a / b : b / a, greaterThanOrEqualTo(3.0));
      }
    }
  });

  final host = Uri.parse(machine).host;
  final key = 'launch-reading:v1:$host';
  late _Drop io;
  late Workbench w;
  late String scope;
  setUp(() async {
    io = _Drop();
    final seed = Workbench(io);
    await seed.connect(machine);
    await seed.edit('草稿必须隔离');
    scope = seed.scope;
    expect(seed.saveScreen(), isNotNull);
    await seed.screenSaved;
    seed.dispose();
    io.attempts.clear();
    io.calls.clear();
    w = Workbench(io);
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  test(
    'launch projection is bounded and contains only public display rows',
    () async {
      await w.connect(machine);
      io.messages.insertAll(
        0,
        List.generate(
          30,
          (i) => {'role': 'assistant', 'key': 'a$i', 'text': 'x' * 2000},
        ),
      );
      io.messages.add({
        'role': 'activity',
        'text': 'do not persist',
        'key': 'shell',
      });
      await w.refresh();
      final local = w.saveScreen()!;
      expect(local.rows.length, 10);
      expect(local.encoded, isNot(contains('草稿必须隔离')));
      expect(local.encoded, isNot(contains('do not persist')));
      expect(
        local.rows.map((r) => str(r['text']).length).reduce((a, b) => a + b),
        lessThanOrEqualTo(24000),
      );
      await w.screenSaved;
      await w.clearLaunchReading();
      expect(io.vault[key], isNull);
      expect(w.saveScreen(), isNull);
      expect(w.draft, '草稿必须隔离');
    },
  );
  for (final fault in [
    'empty',
    'hidden',
    'opt-out',
    'broken',
    'removed',
    'wrong chat',
    'legacy off',
    'wrong owner',
  ]) {
    test('no local disclosure with $fault', () async {
      switch (fault) {
        case 'empty':
          io.vault[preferenceKey(scope)] = const DisplayPreferences(
            startup: 'empty',
          ).encoded;
        case 'hidden':
          io.vault[preferenceKey(scope)] = const DisplayPreferences(
            hidden: {'codex'},
          ).encoded;
        case 'opt-out':
          io.vault['local:launch-reading:v1'] = 'off';
        case 'broken':
          io.vault[key] = '{';
        case 'removed':
          io.vault.remove('offline-owner:$host');
        case 'wrong chat':
          io.vault['last:$scope'] = 'bad';
        case 'legacy off':
          io.vault[RecoverySettings.key] = const RecoverySettings(
            preview: false,
          ).encoded;
        case 'wrong owner':
          io.vault['offline-owner:$host'] = 'e' * 64;
      }
      var seen = false;
      w.addListener(() {
        seen |= w.launchReading != null;
      });
      await w.startSavedComputer(() => true);
      expect(seen, isFalse);
      expect(io.writes, isEmpty);
    });
  }
  test(
    'network failure retains read-only snapshot and retry checks changed identity',
    () async {
      io.dropRoute = true;
      await w.startSavedComputer(() => true);
      expect(w.launchReading, isNotNull);
      expect(w.view, isNull);
      expect(w.connected, isFalse);
      io.dropRoute = false;
      io.nextIdentity = 'mismatch';
      await w.retryReading();
      await w.screenSaved;
      expect(w.launchReading, isNull);
      expect(io.vault[key], isNull);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'pause retains only local projection, resume verifies binding',
    () async {
      await w.connect(machine);
      await w.disconnect(pause: true);
      expect(w.view, isNull);
      expect(w.launchReading, isNotNull);
      io.account = 'e' * 64;
      w.suspended = false;
      await w.connect(machine, resuming: true);
      expect(w.view, isNull);
      expect(w.launchReading, isNull);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'unchanged responses do not republish, permissions still update',
    () async {
      await w.connect(machine);
      final initial = w.view, items = w.messages;
      int count = 0;
      w.addListener(() => count++);
      for (int i = 0; i < 60; i++) {
        await w.refresh();
      }
      expect(count, 0);
      expect(w.view, same(initial));
      expect(w.messages, same(items));
      io.approval = true;
      await w.refresh();
      expect(count, 1);
      expect(w.view!.cards, isNotEmpty);
    },
  );
  test(
    'opt out erases automatic screens and leaves editor and preferences untouched',
    () async {
      await w.connect(machine);
      final original = jsonDecode(io.vault[key]!);
      expect(original['scope'], w.scope);
      await w.setLaunchReading(false);
      expect(io.vault[key], isNull);
      expect(w.saveScreen(), isNull);
      expect(io.vault['draft:${w.draftKey}'], '草稿必须隔离');
    },
  );
  testWidgets(
    'slow launch displays local text without an editor and reconnects in place',
    (t) async {
      io.gate = Completer();
      final scope = ProviderContainer(
        overrides: [workbenchProvider.overrideWith((_) => w)],
      );
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: const AssistantApp(),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(find.text('本机预览 · 只读'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('连接电脑'), findsNothing);
      expect(find.text('取消连接'), findsNothing);
      await t.pump(const Duration(milliseconds: 820));
      expect(find.text('取消连接'), findsOneWidget);
      io.gate!.complete();
      await t.pumpAndSettle();
      expect(find.text('草稿必须隔离'), findsOneWidget);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      await w.disconnect();
    },
  );
  testWidgets('56dp edge and fixed filter footer on small phone', (t) async {
    t.view.physicalSize = const Size(360, 740);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await w.connect(machine);
    final scope = ProviderContainer(
      overrides: [workbenchProvider.overrideWith((_) => w)],
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: scope, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    await t.dragFrom(const Offset(47, 320), const Offset(298, 0));
    await t.pumpAndSettle();
    expect(t.getSize(find.byType(Drawer).first).width, closeTo(316.8, 1));
    await t.tap(find.byTooltip('筛选对话'));
    await t.pumpAndSettle();
    final sheet = find.byType(DraggableScrollableSheet);
    expect(t.getSize(sheet).height, closeTo(370, 3));
    expect(t.getSize(sheet).width, 360);
    expect(t.getBottomLeft(find.text('应用筛选')).dy, greaterThan(680));
    await t.tap(find.text('仅置顶'));
    await t.pumpAndSettle();
    await t.tap(find.text('应用筛选'));
    await t.pumpAndSettle();
    expect(find.byTooltip('筛选对话，已应用'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    await w.disconnect();
  });
}
