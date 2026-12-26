import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/follow_physics.dart';
import 'package:code_assistant/preferences.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'folding_fixture.dart';
import 'package:code_assistant/turn_folding.dart';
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
  testWidgets(
    'theme changes repaint a cached chat heading without a new snapshot',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 780);
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final current = store.read(workbenchProvider);
      await current.connect(machine);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      final heading = find.descendant(
        of: find.byType(AppBar),
        matching: find.text(current.selected!.title),
      );
      final rect = t.getRect(heading);
      final labels = find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(Text),
      );
      for (final brightness in [Brightness.dark, Brightness.light]) {
        t.platformDispatcher.platformBrightnessTestValue = brightness;
        await t.pumpAndSettle();
        expect(t.getRect(heading), rect);
        final paper =
            theme(brightness).colorScheme.surface.computeLuminance() + .05;
        expect(labels, findsNWidgets(2));
        for (final line in t.widgetList<Text>(labels)) {
          final ink = line.style!.color!.computeLuminance() + .05;
          expect(
            ink > paper ? ink / paper : paper / ink,
            greaterThanOrEqualTo(4.5),
          );
        }
      }
      await t.pumpWidget(const SizedBox.shrink());
      await current.disconnect();
    },
  );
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
    'slow launch preserves locally verified typing and editor geometry',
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
      final field = find.byType(TextField).last;
      expect(field, findsOneWidget);
      expect(t.widget<TextField>(field).readOnly, isFalse);
      final controller = t.widget<TextField>(field).controller!;
      expect(controller.text, '草稿必须隔离');
      final frame = t.getRect(field);
      await t.enterText(field, '恢复中继续写');
      await t.pump(const Duration(milliseconds: 820));
      expect(t.getRect(field), frame);
      expect(io.writes, isEmpty);
      io.gate!.complete();
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field).controller, same(controller));
      expect(controller.text, '恢复中继续写');
      expect(w.draft, controller.text);
      expect(t.getRect(field), frame);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      await w.disconnect();
    },
  );

  testWidgets(
    'a second pause while dialing retains newer local edits and discards late callbacks',
    (t) async {
      w.dispose();
      w = Workbench(io);
      final first = io.gate = Completer<void>();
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
      await t.pump();
      final field = find.byType(TextField).last;
      final controller = t.widget<TextField>(field).controller!;
      await t.enterText(field, '第一轮未联网');
      await t.pump();
      await w.disconnect(pause: true);
      await t.pump();
      final second = io.gate = Completer<void>();
      w.suspended = false;
      final dial = w.connect(machine, resuming: true);
      await t.pump();
      await t.enterText(field, '第二轮继续撰写');
      first.complete();
      await t.pump();
      expect(w.view, isNull);
      expect(controller.text, '第二轮继续撰写');
      second.complete();
      await dial;
      await t.pumpAndSettle();
      expect(w.draft, controller.text);
      expect(t.widget<TextField>(field).controller, same(controller));
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      await w.disconnect();
    },
  );
  for (final size in [
    const Size(375, 812),
    const Size(900, 690),
    const Size(628, 390),
  ]) {
    testWidgets(
      'resume layout holds editor through keyboard, scaled text and viewport $size',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = size;
        t.view.viewInsets = FakeViewPadding(
          bottom: size.height > 500 ? 200 : 92,
        );
        t.platformDispatcher.textScaleFactorTestValue = 1.5;
        t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
        w.dispose();
        w = Workbench(io);
        await w.connect(machine);
        final scope = ProviderContainer(
          overrides: [workbenchProvider.overrideWith((_) => w)],
        );
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        final field = find.byType(TextField).last;
        final editor = t.widget<TextField>(field).controller!;
        final rect = t.getRect(field);
        expect(
          rect.bottom,
          lessThanOrEqualTo(size.height - t.view.viewInsets.bottom),
        );
        await w.disconnect(pause: true);
        await t.pump();
        expect(t.getRect(field), rect);
        w.suspended = false;
        await w.connect(machine, resuming: true);
        await t.pump();
        expect(t.widget<TextField>(field).controller, same(editor));
        expect(t.getRect(field), rect);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
        await w.disconnect();
      },
    );
  }
  testWidgets('sliver insertions and pivot moves keep both row states', (
    t,
  ) async {
    const center = ValueKey('center');
    final keys = <String, GlobalKey>{};
    Future<void> show(List<String> ids, String pivot) async {
      final items = [
        for (final id in ids) <String, dynamic>{'key': id},
      ];
      final slivers = ReadingSlivers(
        items,
        ids.indexOf(pivot),
        (i) => SelectableText(
          ids[i],
          key: keys.putIfAbsent(ids[i], () => GlobalKey()),
        ),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              center: center,
              anchor: .5,
              slivers: [
                slivers.list(earlier: true),
                slivers.list(key: center),
              ],
            ),
          ),
        ),
      );
    }

    await show(['a', 'b', 'c', 'd'], 'c');
    final states = {for (final key in keys.keys) key: keys[key]!.currentState};
    expect(states.length, 4);
    for (final pivot in ['c', 'b', 'd']) {
      await show(['a', 'x', 'b', 'c', 'y', 'd'], pivot);
      for (final entry in states.entries) {
        expect(entry.value, isNotNull);
        expect(keys[entry.key]!.currentState, same(entry.value));
      }
    }
  });
  for (final mode in ['follow', 'touch', 'reduce', 'history']) {
    for (final resume in [false, true]) {
      final event = resume
          ? 'resume across appended messages'
          : 'live paragraph updates and retarget';
      testWidgets('$event, frame by frame: $mode', (t) async {
        t.view.physicalSize = const Size(412, 792);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        if (mode == 'reduce') {
          t.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
        }
        w.dispose();
        w = Workbench(io);
        io.messages.clear();
        void append(int n) {
          for (int i = 0; i < n; i++) {
            final id = io.messages.length;
            io.messages.add({
              'role': 'user',
              'key': 'message$id',
              'version': '1',
              'text': '恢复测试第$id条消息',
            });
          }
        }

        append(16);
        await w.connect(machine);
        final container = ProviderContainer(
          overrides: [workbenchProvider.overrideWith((_) => w)],
        );
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        final list = find.byType(CustomScrollView).first;
        final position = t.widget<CustomScrollView>(list).controller!.position;
        expect(position.extentAfter, lessThan(1));
        if (mode == 'history') {
          await t.drag(list, const Offset(0, 320));
          await t.pumpAndSettle();
          expect(w.location, isNotNull);
        }
        final point = w.location;
        final first = point == null
            ? null
            : find.text('恢复测试第${point.key.substring(7)}条消息');
        final y = first == null ? null : t.getTopLeft(first).dy;
        final field = find.byType(TextField).last;
        final size = t.getRect(field);
        final start = position.pixels;
        final visible = find.text('恢复测试第15条消息');
        final startY = mode == 'history' ? null : t.getTopLeft(visible).dy;
        if (resume) {
          await w.disconnect(pause: true);
          await t.pump();
          expect(t.getRect(field), size);
          expect(position.pixels, closeTo(start, .01));
          append(4);
          w.suspended = false;
          await w.connect(machine, resuming: true);
        } else {
          append(2);
          await w.refresh(directory: false);
        }
        await t.pump();
        expect(
          t.widget<CustomScrollView>(list).controller!.position,
          same(position),
        );
        expect(t.getRect(field), size);
        if (mode == 'history') {
          expect(t.getTopLeft(first!).dy, closeTo(y!, .01));
          await t.pumpAndSettle();
          expect(t.getTopLeft(first).dy, closeTo(y, .01));
        } else if (mode == 'reduce') {
          expect(position.extentAfter, lessThan(1));
        } else {
          expect(position.pixels, closeTo(start, .01));
          await t.pump();
          await t.pump(const Duration(milliseconds: 64));
          expect(position.pixels, greaterThan(start));
          expect(position.extentAfter, greaterThan(1));
          if (!resume) {
            final beforeUpdate = position.pixels;
            final middleY = t.getTopLeft(visible).dy;
            expect(middleY, lessThan(startY!));
            expect(t.getRect(field), size);
            append(2);
            await w.refresh(directory: false);
            await t.pump();
            expect(position.pixels, closeTo(beforeUpdate, .01));
            final samples = <double>[];
            for (var i = 0; i < 4; i++) {
              await t.pump(const Duration(milliseconds: 16));
              samples.add(position.pixels);
              expect(t.getRect(field), size);
            }
            expect(samples.first, greaterThan(beforeUpdate));
            expect(samples, orderedEquals(samples.toList()..sort()));
            expect(samples.toSet(), hasLength(samples.length));
            expect(t.getTopLeft(visible).dy, lessThan(middleY));
          }
          if (mode == 'touch') {
            final finger = await t.startGesture(t.getCenter(list));
            final stopped = position.pixels;
            await t.pump(const Duration(milliseconds: 400));
            expect(position.pixels, closeTo(stopped, .01));
            await finger.up();
            await t.pumpAndSettle();
            expect(position.extentAfter, greaterThan(1));
          } else {
            // A single late tick must not jump to the target. Budget 320 ms
            // of actual frames to settle and inspect every painted location.
            var previous = position.pixels;
            for (var frame = 0; frame < 20; frame++) {
              await t.pump(const Duration(milliseconds: 16));
              expect(position.pixels, greaterThanOrEqualTo(previous - .01));
              expect(t.getRect(field), size);
              previous = position.pixels;
            }
            expect(position.extentAfter, lessThan(1));
          }
        }
        expect(t.getRect(field), size);
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox.shrink());
        await w.disconnect();
      });
    }
  }
  for (final expanded in [false, true]) {
    testWidgets(
      'real disclosure and input stay fixed across warm and cold frames open=$expanded',
      (t) async {
        t.view.physicalSize = const Size(412, 892);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        w.dispose();
        w = Workbench(io);
        io.messages
          ..clear()
          ..addAll(FoldingFixture().messages);
        await w.connect(machine);
        final container = ProviderContainer(
          overrides: [workbenchProvider.overrideWith((_) => w)],
        );
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        final header = find.byType(TurnDisclosure);
        expect(header, findsOneWidget);
        if (expanded) {
          await t.tap(
            find.byKey(const ValueKey('展开思考与执行')),
          );
          await t.pump();
        }
        final field = find.byType(TextField).last;
        final editor = t.widget<TextField>(field).controller;
        final arrow = find.descendant(
          of: header,
          matching: find.byIcon(
            expanded ? Icons.expand_more : Icons.chevron_right,
          ),
        );
        final title = find.text('用时 1 分 18 秒');
        final frame = [t.getRect(arrow), t.getRect(title), t.getRect(field)];
        void check() {
          expect([t.getRect(arrow), t.getRect(title), t.getRect(field)], frame);
          expect(t.widget<Text>(title).data, contains('用时 1 分 18 秒'));
        }

        await w.disconnect(pause: true);
        await t.pump();
        check();
        expect(t.widget<TextField>(field).controller, same(editor));
        await t.enterText(field, '回来接着写');
        io.gate = Completer();
        w.suspended = false;
        final reconnect = w.connect(machine, resuming: true);
        await t.pump();
        check();
        io.gate!.complete();
        await reconnect;
        await t.pump();
        check();
        expect(w.draft, '回来接着写');
        expect(t.widget<TextField>(field).controller, same(editor));
        await w.disconnect(pause: true);
        await t.pump();
        await t.pumpWidget(const SizedBox.shrink());
        w.dispose();
        w = Workbench(io);
        io.gate = Completer();
        final fresh = ProviderContainer(
          overrides: [workbenchProvider.overrideWith((_) => w)],
        );
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: fresh,
            child: const AssistantApp(),
          ),
        );
        await t.pump();
        check();
        io.gate!.complete();
        await t.pump();
        await t.pump();
        check();
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox.shrink());
        await w.disconnect();
      },
    );
  }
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
