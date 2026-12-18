import 'dart:async';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/project_positions.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/project_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'tab_fixture.dart';

void main() {
  late TabFixture io;
  late Workbench w;
  setUp(() async {
    io = TabFixture()..staged = 235;
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('输入框保留');
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  });
  Future<void> open(
    WidgetTester t, {
    ProjectTool tool = ProjectTool.files,
  }) async {
    await t.pumpWidget(
      MaterialApp(
        home: ProjectPage(ProjectReader(w), ProjectQuery(tool), root: true),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tab(WidgetTester t, String label) async {
    final bar = find.byType(NavigationBar);
    final f = find.descendant(of: bar, matching: find.text(label)).first;
    await t.tap(f);
    await t.pumpAndSettle();
  }

  ScrollController list(WidgetTester t) =>
      t.widget<ListView>(find.byType(ListView)).controller!;
  Future<double> move(WidgetTester t, double pixels) async {
    list(t).jumpTo(pixels);
    await t.pumpAndSettle();
    return list(t).offset;
  }

  Future<void> more(WidgetTester t) async {
    for (int i = 0; i < 6; i++) {
      final c = list(t);
      c.jumpTo(c.position.maxScrollExtent);
      await t.pumpAndSettle();
      if (find.text('加载更多').hitTestable().evaluate().isNotEmpty) break;
    }
    await t.tap(find.text('加载更多').hitTestable());
    await t.pumpAndSettle();
  }

  for (final (tool, name) in [
    (ProjectTool.files, '文件'),
    (ProjectTool.status, '变更'),
    (ProjectTool.branches, '分支'),
    (ProjectTool.history, '历史'),
  ]) {
    testWidgets('$name restores independently on fresh read', (t) async {
      await open(t, tool: tool);
      final pixels = await move(t, 985.5);
      final calls = io.calls.length;
      await tab(t, name == '文件' ? '变更' : '文件');
      expect(list(t).offset, 0);
      await move(t, 542);
      await tab(t, name);
      expect(list(t).offset, closeTo(pixels, .1));
      expect(io.calls.length, greaterThan(calls));
      expect(w.draft, '输入框保留');
    });
  }
  for (final (tool, name) in [
    (ProjectTool.files, '文件'),
    (ProjectTool.status, '变更'),
    (ProjectTool.history, '历史'),
  ]) {
    testWidgets('$name restores the second page with fresh parameters', (
      t,
    ) async {
      await open(t, tool: tool);
      if (tool == ProjectTool.history) {
        await t.tap(find.text('仅当前分支'));
        await t.pumpAndSettle();
      }
      await more(t);
      final pixels = await move(t, list(t).position.maxScrollExtent - 245);
      await tab(t, '分支');
      io.calls.clear();
      io.repository = '2' * 64;
      await tab(t, name);
      final reads = io.calls
          .where((p) => p.contains('/workspace'))
          .map(Uri.parse)
          .toList();
      expect(list(t).offset, closeTo(pixels, 1));
      if (tool == ProjectTool.history) {
        expect(reads.single.queryParameters['ref'], 'current');
        expect(reads.single.queryParameters['limit'], '80');
        expect(
          t.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
          isTrue,
        );
      } else {
        expect(reads.map((r) => r.queryParameters['offset']), ['0', '200']);
        if (tool == ProjectTool.status) {
          expect(reads.first.queryParameters.containsKey('version'), isFalse);
          expect(reads.last.queryParameters['version'], io.repository);
        }
      }
    });
  }
  testWidgets(
    'switch keeps submitted filter, sorting, hidden files and unsubmitted query separate',
    (t) async {
      await open(t);
      final field = find.byType(TextField);
      await t.enterText(field, 'atlas');
      await t.tap(find.byTooltip('搜索文件'));
      await t.pumpAndSettle();
      for (final name in ['显示隐藏文件', '最近修改']) {
        await t.tap(find.byTooltip('排序与隐藏文件'));
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(CheckedPopupMenuItem<String>, name));
        await t.pumpAndSettle();
      }
      await t.enterText(field, '未提交');
      await tab(t, '分支');
      await tab(t, '文件');
      expect(t.widget<TextField>(field).controller!.text, '未提交');
      final params = Uri.parse(
        io.calls.lastWhere((p) => p.contains('/workspace')),
      ).queryParameters;
      expect(params['search'], 'atlas');
      expect(params['sort'], 'modified-desc');
      expect(params['hidden'], 'true');
    },
  );
  testWidgets('changed row cannot take old position', (t) async {
    await open(t);
    await move(t, 1990);
    await tab(t, '变更');
    io.prefix = 'another';
    await tab(t, '文件');
    expect(list(t).offset, 0);
    expect(find.text('another-0.dart'), findsOneWidget);
  });
  testWidgets('shortened data returns to top and never follows stale offsets', (
    t,
  ) async {
    await open(t);
    await more(t);
    await move(t, list(t).position.maxScrollExtent - 145);
    await tab(t, '历史');
    io.total = 1;
    io.calls.clear();
    await tab(t, '文件');
    expect(list(t).offset, 0);
    expect(io.calls.where((p) => p.contains('/workspace')), hasLength(1));
  });
  testWidgets('failed restore preserves bookmark for retry', (t) async {
    await open(t);
    await move(t, 785);
    await tab(t, '历史');
    io.failNext = true;
    await tab(t, '文件');
    expect(find.byType(ListView), findsNothing);
    await t.tap(find.textContaining('点此重试'));
    await t.pumpAndSettle();
    expect(list(t).offset, 785);
  });
  testWidgets('late page after tab switch cannot read further pages', (
    t,
  ) async {
    await open(t);
    await more(t);
    await move(t, list(t).position.maxScrollExtent - 150);
    await tab(t, '历史');
    io.firstPage = Completer();
    io.calls.clear();
    await t.tap(find.text('文件').first);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(io.calls.where((p) => p.contains('/workspace?')), hasLength(1));
    await tab(t, '分支');
    io.firstPage!.complete();
    await t.pumpAndSettle();
    expect(io.calls.where((p) => p.contains('/workspace?')), hasLength(1));
    expect(find.text('main'), findsOneWidget);
  });
  testWidgets('repeated entries fail closed on restored second page', (
    t,
  ) async {
    await open(t);
    await more(t);
    await move(t, list(t).position.maxScrollExtent - 100);
    await tab(t, '分支');
    io.duplicate = true;
    await tab(t, '文件');
    expect(find.textContaining('点此重试'), findsOneWidget);
    expect(find.byType(ListView), findsNothing);
  });
  testWidgets('an abandoned widget without a completed return saves nothing', (
    t,
  ) async {
    await open(t);
    await t.enterText(find.byType(TextField), 'atlas');
    await move(t, 750);
    await tab(t, '历史');
    await t.pumpWidget(const SizedBox());
    await open(t);
    expect(list(t).offset, 0);
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });
  testWidgets('account change removes the old workspace', (t) async {
    await open(t);
    await move(t, 995);
    await tab(t, '变更');
    io.account = 'e' * 64;
    await w.refresh();
    await t.pumpAndSettle();
    expect(find.byType(ListView), findsNothing);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.textContaining('已离开原会话'), findsOneWidget);
    await w.disconnect();
  });
  testWidgets('large type keeps a file list position', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.view.physicalSize = const Size(360, 730);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await open(t);
    await move(t, 954);
    await tab(t, '分支');
    await tab(t, '文件');
    expect(list(t).offset, 954);
    expect(t.takeException(), isNull);
  });
  test(
    'git capability revocation prevents Git reads and keeps file reads',
    () async {
      final reader = ProjectReader(w);
      io.gitDenied = true;
      await w.refresh();
      expect(w.view!.caps['git'], isFalse);
      io.calls.clear();
      await expectLater(
        reader.read(const ProjectQuery(ProjectTool.branches)),
        throwsStateError,
      );
      expect(io.calls, isEmpty);
      await reader.read(const ProjectQuery(ProjectTool.files));
    },
  );

  Future<void> home(WidgetTester t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                TextButton(
                  onPressed: () => openProject(context, w),
                  child: const Text('open'),
                ),
                TextButton(
                  onPressed: () =>
                      openProject(context, w, tool: ProjectTool.status),
                  child: const Text('git'),
                ),
                TextButton(
                  onPressed: () => chooseProjectReference(context, w),
                  child: const Text('choose'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> click(WidgetTester t, String label) async {
    await t.tap(find.text(label).first);
    await t.pumpAndSettle();
  }

  Future<void> back(WidgetTester t) async {
    await t.pageBack();
    await t.pumpAndSettle();
  }

  Future<void> remember(WidgetTester t) async {
    await home(t);
    await click(t, 'open');
    await t.enterText(find.byType(TextField), 'atlas');
    await t.tap(find.byTooltip('搜索文件'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '未提交内容');
    await move(t, 895);
    await back(t);
    io.calls.clear();
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets('reopen files and Git via explicit shortcuts at $scale', (
      t,
    ) async {
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await remember(t);
      await click(t, 'git');
      expect(list(t).offset, 0);
      await move(t, 730);
      await tab(t, '文件');
      expect(list(t).offset, closeTo(895, 1));
      expect(find.text('未提交内容'), findsOneWidget);
      expect(
        Uri.parse(
          io.calls.lastWhere((p) => p.contains('/workspace?')),
        ).queryParameters['search'],
        'atlas',
      );
      await back(t);
      await click(t, 'git');
      expect(list(t).offset, closeTo(730, 1));
      await back(t);
      await click(t, 'open');
      expect(list(t).offset, closeTo(895, 1));
      expect(w.draft, '输入框保留');
    });
  }

  for (final kind in ['account', 'cwd']) {
    testWidgets(
      'reopen checks $kind before displaying or transmitting filters',
      (t) async {
        await remember(t);
        final old = io.account;
        if (kind == 'account') {
          io.account = 'b' * 64;
        } else {
          io.cwd = '/other';
        }
        await click(t, 'open');
        expect(find.text('无法核对原项目，点按重试'), findsOneWidget);
        expect(find.text('未提交内容'), findsNothing);
        expect(find.byType(NavigationBar), findsNothing);
        await click(t, '无法核对原项目，点按重试');
        expect(io.calls.where((p) => p.contains('/workspace')), isEmpty);
        io.account = old;
        io.cwd = '/demo/Atlas';
        await click(t, '无法核对原项目，点按重试');
        expect(list(t).offset, closeTo(895, 1));
        expect(find.text('未提交内容'), findsOneWidget);
      },
    );
  }

  testWidgets('refresh uses the submitted filter and fresh page sequence', (
    t,
  ) async {
    await remember(t);
    await click(t, 'open');
    await more(t);
    final offset = await move(t, list(t).position.maxScrollExtent - 260);
    io.calls.clear();
    await t.tap(find.byTooltip('刷新项目内容'));
    await t.pumpAndSettle();
    expect(list(t).offset, closeTo(offset, 1));
    final requests = io.calls
        .where((p) => p.contains('/workspace?'))
        .map((p) => Uri.parse(p).queryParameters);
    expect(requests.map((q) => q['search']), ['atlas', 'atlas']);
    expect(requests.map((q) => q['offset']), ['0', '200']);
    expect(find.text('未提交内容'), findsOneWidget);
  });

  testWidgets('picker neither consumes nor overwrites workspace search', (
    t,
  ) async {
    await remember(t);
    await click(t, 'choose');
    expect(list(t).offset, 0);
    expect(find.text('未提交内容'), findsNothing);
    await t.enterText(find.byType(TextField), 'picker');
    await back(t);
    await click(t, 'open');
    expect(find.text('未提交内容'), findsOneWidget);
    expect(list(t).offset, 895);
  });

  testWidgets(
    'another session does not inherit the prior same-directory search',
    (t) async {
      await remember(t);
      await w.open(w.chats[1]);
      await click(t, 'open');
      expect(find.text('未提交内容'), findsNothing);
      expect(list(t).offset, 0);
      await back(t);
      await w.open(w.chats.first);
      await click(t, 'open');
      expect(find.text('未提交内容'), findsOneWidget);
      expect(list(t).offset, 895);
      await w.disconnect();
    },
  );

  testWidgets('explicit disconnect purges positions', (t) async {
    await remember(t);
    await w.disconnect();
    await w.connect(machine);
    await click(t, 'open');
    expect(find.text('未提交内容'), findsNothing);
    expect(list(t).offset, 0);
    await w.disconnect();
  });

  testWidgets('changed project rows after reopen return to top', (t) async {
    await remember(t);
    io.prefix = 'other';
    await click(t, 'open');
    expect(list(t).offset, 0);
    expect(find.text('other-0.dart'), findsOneWidget);
  });

  testWidgets('reopening a paginated Git list starts from a fresh version', (
    t,
  ) async {
    await home(t);
    await click(t, 'git');
    await more(t);
    final offset = await move(t, list(t).position.maxScrollExtent - 290);
    await back(t);
    io.repository = '2' * 64;
    io.calls.clear();
    await click(t, 'git');
    expect(list(t).offset, closeTo(offset, 1));
    final reads = io.calls
        .where((p) => p.contains('git-status'))
        .map((p) => Uri.parse(p).queryParameters);
    expect(reads.map((q) => q['version']), [null, io.repository]);
  });

  testWidgets('git capability withdrawal blocks saved Git tab on reentry', (
    t,
  ) async {
    await home(t);
    await click(t, 'git');
    await move(t, 870);
    await back(t);
    io.gitDenied = true;
    io.calls.clear();
    await click(t, 'git');
    expect(find.text('无法核对原项目，点按重试'), findsOneWidget);
    expect(io.calls.where((p) => p.contains('git-status')), isEmpty);
  });

  test(
    'the workspace keeps at most twelve recently used sessions in memory',
    () {
      final s = w.view!;
      Snapshot sample(int n) =>
          Snapshot(Chat(s.chat.entry, {...s.chat.row, 'id': 'session$n'}), {
            ...s.wire,
            'meta': {...s.meta, 'id': 'session$n'},
          });
      final cache = ProjectPositions();
      const saved = {
        ProjectTool.files: TabPosition(
          ProjectQuery(ProjectTool.files),
          TextEditingValue.empty,
          0,
          0,
          null,
        ),
      };
      for (var i = 0; i < 12; i++) {
        cache.save(w.scope, sample(i), saved);
      }
      expect(cache.read(w.scope, sample(0)), isNotEmpty);
      cache.save(w.scope, sample(12), saved);
      expect(cache.read(w.scope, sample(1)), isEmpty);
      expect(cache.read(w.scope, sample(0)), isNotEmpty);
      expect(cache.read('changed', sample(0)), isEmpty);
      expect(cache.read(w.scope, sample(0)), isEmpty);
    },
  );
}
