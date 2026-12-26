import 'dart:async';
import 'package:code_assistant/dialogs.dart';
import 'package:code_assistant/model_directory.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'picker_fixture.dart';

void main() {
  final data = <String, dynamic>{
    'model': 'main',
    'effort': 'high',
    'fresh': true,
    'catalog': 'f' * 24,
    'models': [
      {
        'id': 'main',
        'name': '主要',
        'efforts': ['high', 'low', 'low'],
      },
      {
        'id': 'next',
        'name': '备选',
        'efforts': ['minimal', 'medium'],
        'defaultEffort': 'medium',
      },
      {'id': 'auto', 'name': '自动'},
    ],
  };
  ModelDirectory parse(Json change, {bool deep = false}) => ModelDirectory(
    {...data, ...change},
    deep: deep,
    model: 'main',
    effort: 'high',
  );
  test(
    'preserves current effort, falls back to preferred or client default',
    () {
      final d = parse({});
      expect(d.find('main')!.efforts, ['high', 'low']);
      expect(d.find('next')!.prefer('minimal'), 'minimal');
      expect(d.find('next')!.prefer('high'), 'medium');
      expect(d.find('auto')!.prefer('high'), '');
      expect(d.allows('auto', ''), isTrue);
      expect(d.allows('main', 'high'), isFalse);
      expect(d.allows('main', 'low'), isTrue);
      expect(d.allows('main', ''), isFalse);
      expect(
        d.matches({
          'model': 'auto',
          'effort': '',
          'catalog': d.stamp,
          'manual': true,
        }),
        isFalse,
      );
    },
  );
  for (final item in <String, Json>{
    'stale': {'fresh': false},
    'old effort': {'effort': 'low'},
    'old model': {'model': 'other'},
    'bad stamp': {'catalog': 'bad'},
    'no models': {'models': null},
    'non-object': {
      'models': [1],
    },
    'duplicates': {
      'models': [
        {'id': 'a'},
        {'id': 'a'},
      ],
    },
    'oversized': {
      'models': List.generate(2001, (i) => {'id': '$i'}),
    },
    'unknown effort': {
      'models': [
        {
          'id': 'a',
          'efforts': ['unexpected'],
        },
      ],
    },
    'no id': {
      'models': [
        {'name': 'unused'},
      ],
    },
    'space': {
      'models': [
        {'id': 'a b'},
      ],
    },
    'invisible': {
      'models': [
        {'id': 'a\u200bb'},
      ],
    },
    'bad label': {
      'models': [
        {'id': 'x', 'name': '  '},
      ],
    },
    'long id': {
      'models': [
        {'id': 'x' * 201},
      ],
    },
    'malformed effort': {
      'models': [
        {
          'id': 'x',
          'efforts': [2],
        },
      ],
    },
  }.entries) {
    test(
      'reject ${item.key}',
      () => expect(() => parse(item.value), throwsFormatException),
    );
  }
  test('DeepSeek allows provider tokens and honors effort capability', () {
    final model = {
      'id': 'provider/name',
      'efforts': ['custom_effort'],
    };
    expect(
      parse({
        'models': [model],
      }, deep: true).allows('provider/name', 'custom_effort'),
      isTrue,
    );
    final d = parse({
      'models': [model],
      'capabilities': {'effort': false},
    }, deep: true);
    expect(d.matches({'model': 'provider/name', 'effort': ''}), isTrue);
    expect(d.allows('provider/name', 'custom_effort'), isFalse);
    expect(
      d.matches({'model': 'provider/name', 'effort': '', 'catalog': 'f' * 24}),
      isFalse,
    );
  });
  for (final value in ['id', 'x/', '/x', 'x/invalid id', 'x/\u0000']) {
    test(
      'invalid DeepSeek id $value',
      () => expect(
        () => parse({
          'models': [
            {'id': value},
          ],
        }, deep: true),
        throwsFormatException,
      ),
    );
  }
  for (final error in <Json>[
    {'modelError': '刷新失败'},
    {
      'cache': {'state': 'stale'},
    },
  ]) {
    test('DeepSeek rejects outdated directory $error', () {
      expect(
        () => parse({
          ...error,
          'models': [
            {'id': 'provider/model'},
          ],
        }, deep: true),
        throwsFormatException,
      );
    });
  }
  late PickerFixture io;
  late Workbench w;
  bool valid = true;
  Future<void> setup() async {
    valid = true;
    io = PickerFixture();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('原始草稿');
    addTearDown(() async {
      w.dispose();
      await io.events.close();
    });
  }

  void widget(String name, WidgetTesterCallback body) {
    testWidgets(name, (t) async {
      await setup();
      try {
        await body(t);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      }
    });
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester t, {
    bool effort = false,
    bool large = false,
    bool loading = false,
  }) async {
    t.view.physicalSize = const Size(360, 740);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    if (large) {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    }
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => models(
                context,
                w,
                w.view!,
                effortFirst: effort,
                sourceValid: () => valid,
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开'));
    if (loading) {
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
    } else {
      await t.pumpAndSettle();
    }
  }

  widget('model labels stay local to the verified active editor', (t) async {
    io.selections.first['displayName'] = '校验目录名称';
    final source = w.view!;
    expect(w.modelLabel(source), 'GPT-5');
    await open(t);
    expect(w.modelLabel(source), '校验目录名称');
    source.meta['status'] = 'active';
    source.meta['effort'] = 'persistent';
    expect(w.modelLabel(source), '校验目录名称');
    expect(effortLabels[source.meta['effort']], '持续');
    expect(source.canModel, isFalse);
    source.meta['model'] = 'atlas-2';
    expect(w.modelLabel(source), 'Atlas 2');
    source.meta['model'] = 'unlisted';
    expect(w.modelLabel(source), 'unlisted');
    source.meta['model'] = 'GPT-5';
    source.meta['owner'] = 'different-owner';
    expect(w.modelLabel(source), 'GPT-5');
    expect(io.writes, isEmpty);
    expect(io.catalogReads, hasLength(1));
  });

  test('display-only effort labels do not extend Codex write options', () {
    expect(
      () => parse({
        'models': [
          {
            'id': 'main',
            'efforts': ['persistent'],
          },
        ],
      }),
      throwsFormatException,
    );
  });

  widget('paging, ID search, back, filter and clear', (t) async {
    await open(t);
    expect(find.text('1 / 3'), findsOneWidget);
    await tap(t, find.byTooltip('下一页'));
    expect(find.text('Atlas 8'), findsOneWidget);
    await tap(t, find.byTooltip('上一页'));
    await t.enterText(find.byType(TextField), 'ReViEw');
    await t.pumpAndSettle();
    await tap(t, find.text('代码审查'));
    expect(find.text('极高'), findsOneWidget);
    await tap(t, find.byTooltip('返回模型列表'));
    expect(find.text('ReViEw'), findsOneWidget);
    await t.enterText(find.byType(TextField), '找不到');
    await t.pumpAndSettle();
    expect(find.text('没有匹配的模型'), findsOneWidget);
    await tap(t, find.byTooltip('清空搜索'));
    expect(find.text('1 / 3'), findsOneWidget);
    expect(io.writes, isEmpty);
  });
  widget('only apply submits, with current catalog and fallback effort', (
    t,
  ) async {
    await open(t);
    await tap(t, find.text('Atlas 1'));
    expect(
      t.widget<ListTile>(find.widgetWithText(ListTile, '中')).selected,
      isTrue,
    );
    expect(io.writes, isEmpty);
    await tap(t, find.text('应用'));
    expect(io.writes, hasLength(1));
    expect(io.bodies.single, {
      'catalog': io.version,
      'model': 'atlas-1',
      'effort': 'medium',
      'account': io.account,
    });
    expect(io.catalogReads, hasLength(2));
    expect(w.draft, '原始草稿');
    expect(w.pending, isEmpty);
  });
  widget('effort command opens directly and rejects unchanged choice', (
    t,
  ) async {
    await open(t, effort: true);
    expect(
      t.widget<FilledButton>(find.widgetWithText(FilledButton, '应用')).onPressed,
      isNull,
    );
    await tap(t, find.text('低'));
    await tap(t, find.byTooltip('刷新模型目录'));
    expect(io.catalogReads.last.queryParameters['refresh'], 'true');
    expect(
      t.widget<ListTile>(find.widgetWithText(ListTile, '低')).selected,
      isTrue,
    );
    await tap(t, find.text('应用'));
    expect(io.bodies.single['effort'], 'low');
  });
  widget('no-effort option and 200 percent keyboard layout', (t) async {
    await open(t, large: true);
    t.view.viewInsets = const FakeViewPadding(bottom: 300);
    await t.enterText(find.byType(TextField), '文档');
    await t.pumpAndSettle();
    await tap(t, find.text('文档阅读'));
    expect(t.takeException(), isNull);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(find.text('思考强度由原客户端决定'), findsOneWidget);
    await tap(t, find.text('应用'));
    expect(io.bodies.single['effort'], '');
  });
  widget('stale selection removed during refresh', (t) async {
    await open(t);
    await tap(t, find.text('Atlas 2'));
    io.selections.removeAt(2);
    await tap(t, find.byTooltip('刷新模型目录'));
    expect(find.text('应用'), findsNothing);
    expect(find.text('Atlas 2'), findsNothing);
    expect(io.writes, isEmpty);
  });
  widget('failure allows explicit retry, cancel keeps draft', (t) async {
    io.fail = true;
    await open(t);
    expect(find.textContaining('无法核对模型'), findsOneWidget);
    io.fail = false;
    await tap(t, find.byTooltip('刷新模型目录'));
    await tap(t, find.text('Atlas 1'));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(io.writes, isEmpty);
    expect(w.draft, '原始草稿');
  });
  widget('closing during loading drops response', (t) async {
    io.barrier = Completer<void>();
    await open(t, loading: true);
    expect(find.text('正在核对模型'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    io.barrier!.complete();
    await t.pumpAndSettle();
    expect(find.text('Atlas 1'), findsNothing);
    expect(io.writes, isEmpty);
  });
  for (final mode in [
    'stamp',
    'draft',
    'session',
    'removed',
    'disabled',
    'stale',
  ]) {
    widget('stale confirmation does not write $mode', (t) async {
      await open(t);
      await tap(t, find.text('Atlas 1'));
      switch (mode) {
        case 'stamp':
          io.stamp = 'b' * 24;
        case 'draft':
          valid = false;
        case 'session':
          await w.open(w.chats[1]);
        case 'removed':
          io.selections.removeAt(1);
        case 'disabled':
          io.selections[1]['efforts'] = ['low'];
        case 'stale':
          io.stale = true;
      }
      await tap(t, find.text('应用'));
      expect(io.writes, isEmpty);
      expect(w.pending, isEmpty);
    });
  }
  for (final deep in [false, true]) {
    widget('wrong model receipt kept for manual verification deep=$deep', (
      t,
    ) async {
      if (deep) {
        await w.choose(w.api.entries.last);
        io.selections.removeWhere((m) => !m['id'].contains('/'));
      }
      io.wrongReply = true;
      await open(t);
      await tap(t, find.text(deep ? '代码审查' : 'Atlas 1'));
      await tap(t, find.text('应用'));
      expect(io.writes, hasLength(1));
      expect(w.pending, isNotEmpty);
      expect(w.canCheckMessage, isFalse);
    });
  }
}
