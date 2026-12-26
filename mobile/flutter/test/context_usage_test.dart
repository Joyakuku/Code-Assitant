import 'package:code_assistant/composer_controls.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';

class _UsageFixture extends ControlFixture {
  bool compact = true;
  Json usage = {'usedTokens': 79000, 'contextWindow': 128000};

  @override
  Future<Json> request(String path, [Json? body]) async {
    final result = await super.request(path, body);
    final meta = obj(result['meta']);
    if (meta.containsKey('contextUsage')) {
      meta['contextUsage'] = usage;
      obj(meta['capabilities'])['compact'] = compact;
    }
    return result;
  }
}

void main() {
  late _UsageFixture io;
  late Workbench w;
  late ProviderContainer store;
  setUp(() async {
    io = _UsageFixture();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('保留输入');
  });
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });

  Future<void> tap(WidgetTester tester, String name) async {
    final target = find.text(name);
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, {bool menu = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => menu
                  ? ComposerControls(w).menu(context)
                  : ComposerControls(w).run(context, 'context'),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tap(tester, '打开');
    if (menu) await tap(tester, '上下文用量');
  }

  testWidgets(
    'context usage uses the current grant and confirms exactly one compact',
    (t) async {
      await open(t, menu: true);
      expect(find.text('62% 已用'), findsOneWidget);
      expect(find.text('当前对话 · 79000 / 128000 tokens'), findsOneWidget);
      expect(
        t
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        79000 / 128000,
      );
      await tap(t, '压缩上下文');
      expect(find.text('压缩上下文？'), findsOneWidget);
      expect(io.writes, isEmpty);
      await tap(t, '取消');
      expect(io.writes, isEmpty);
      await open(t);
      await tap(t, '压缩上下文');
      await tap(t, '压缩上下文');
      expect(io.bodies.single['action'], 'compact');
      expect(io.bodies.single['version'], io.commandVersion);
      expect(w.draft, '保留输入');
    },
  );

  testWidgets(
    'a missing denominator and a read-only capability never invent usage or actions',
    (t) async {
      io.usage = {'usedTokens': 54321, 'cached': true};
      io.compact = false;
      await w.refresh();
      await open(t);
      expect(find.text('上次记录 · 54321 tokens'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('压缩上下文'), findsNothing);
      expect(io.writes, isEmpty);
    },
  );

  testWidgets(
    'current count refreshes while a revoked grant removes the action at large type',
    (t) async {
      t.view.physicalSize = const Size(320, 510);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await open(t);
      expect(find.text('压缩上下文'), findsOneWidget);
      io.compact = false;
      io.usage = {'usedTokens': 150000, 'contextWindow': 100000};
      await w.refresh();
      await t.pumpAndSettle();
      expect(find.text('150% 已用'), findsOneWidget);
      expect(
        t
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        1,
      );
      expect(find.text('压缩上下文'), findsNothing);
      expect(t.takeException(), isNull);
      expect(io.writes, isEmpty);
    },
  );

  testWidgets(
    'a changed composer after opening the confirmation cannot write',
    (t) async {
      await open(t);
      await tap(t, '压缩上下文');
      io.commandVersion = 'b' * 24;
      await w.refresh();
      await t.pumpAndSettle();
      await tap(t, '压缩上下文');
      expect(w.draft, '保留输入');
      expect(io.writes, isEmpty);
    },
  );

  testWidgets('an unknown response locks the context action without a replay', (
    t,
  ) async {
    io.wrong = true;
    await open(t);
    await tap(t, '压缩上下文');
    await tap(t, '压缩上下文');
    expect(w.pending, isNotEmpty);
    await open(t);
    expect(
      t.widget<ListTile>(find.widgetWithText(ListTile, '压缩上下文')).enabled,
      isFalse,
    );
    expect(io.writes, hasLength(1));
    expect(w.draft, '保留输入');
  });
}
