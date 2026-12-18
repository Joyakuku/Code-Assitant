import 'dart:async';
import 'package:code_assistant/document_reader.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/project_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'project_fixture.dart';

class TrailFixture extends ProjectFixture {
  String? markdown, program;
  bool replaceFolder = false,
      blocked = false,
      rename = false,
      noHistory = false,
      noPatch = false;
  String holdOperation = '';
  bool previewUnavailable = false;
  Completer<void>? gate;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path),
        op = uri.pathSegments.last,
        file = uri.queryParameters['path'];
    final raw = await super.request(path, body);
    if (!uri.path.contains('/workspace')) return raw;
    if (holdOperation == op) await gate?.future;
    if (op == 'workspace' && file == '' && replaceFolder) {
      return {
        ...raw,
        'entries': [
          for (final item in rows(raw['entries']))
            if (item['name'] == 'lib')
              {...item, 'kind': 'file', 'size': 2}
            else
              item,
        ],
      };
    }
    if (op == 'workspace' && file == 'lib' && blocked) {
      return {
        ...raw,
        'entries': [
          {'name': 'main.dart', 'path': 'lib/main.dart', 'kind': 'blocked'},
        ],
      };
    }
    if (op == 'preview') {
      if (previewUnavailable) throw StateError('暂不可用');
      if (file == 'README.md' && markdown != null) {
        return {...raw, 'text': markdown};
      }
      if (file == 'lib/main.dart' && program != null) {
        return {...raw, 'text': program};
      }
    }
    if (op == 'git-history' && noHistory) return {'commits': []};
    if (op == 'git-commit' && noPatch) return {...raw, 'entries': []};
    if (op == 'git-branches' && rename) {
      return {
        'branches': [
          {'name': 'new', 'current': true, 'id': revision},
        ],
      };
    }
    return raw;
  }
}

void main() {
  late TrailFixture io;
  late Workbench w;
  setUp(() async {
    io = TrailFixture();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('草稿原文');
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  });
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

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> click(WidgetTester t, String label) =>
      tap(t, find.text(label).first);
  Future<void> close(WidgetTester t) => tap(t, find.byTooltip('返回聊天'));
  Future<void> back(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
  }

  Future<void> file(WidgetTester t) async {
    await home(t);
    await click(t, 'open');
    await click(t, 'lib');
    await click(t, 'main.dart');
    expect(find.text('void main() {'), findsOneWidget);
  }

  Iterable<Uri> reads() =>
      io.calls.where((p) => p.contains('/workspace')).map(Uri.parse);
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'nested source resumes on close but back removes a level at $scale',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(360, 800);
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await file(t);
        await t.enterText(find.byType(TextField), 'runApp');
        await t.pumpAndSettle();
        await close(t);
        expect(find.byType(ProjectPage), findsNothing);
        final hint = w.projectPositions.read(
          w.scope,
          w.view!,
        )[ProjectTool.files]!;
        expect(hint.trail, hasLength(2));
        expect(hint.document!.filter, 'runApp');
        io.calls.clear();
        await click(t, 'open');
        expect(reads().map((u) => u.queryParameters['path']), [
          '',
          'lib',
          'lib/main.dart',
        ]);
        expect(find.text('runApp'), findsOneWidget);
        expect(find.text('void main() {'), findsNothing);
        await back(t);
        expect(find.text('main.dart'), findsOneWidget);
        await close(t);
        await click(t, 'open');
        expect(find.byType(DocumentReader), findsNothing);
        await back(t);
        expect(find.text('README.md'), findsOneWidget);
        expect(find.byTooltip('返回聊天'), findsNothing);
        await back(t);
        expect(w.draft, '草稿原文');
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final reason in ['folder', 'file', 'modified']) {
    testWidgets('reopen after $reason changes never reads a stale child', (
      t,
    ) async {
      await file(t);
      await t.enterText(find.byType(TextField), 'runApp');
      await t.pumpAndSettle();
      await close(t);
      io.calls.clear();
      io.replaceFolder = reason == 'folder';
      io.blocked = reason == 'file';
      if (reason == 'modified') io.program = '新内容';
      await click(t, 'open');
      if (reason == 'modified') {
        expect(find.text('新内容'), findsOneWidget);
        expect(find.text('runApp'), findsNothing);
      } else {
        expect(reads().length, reason == 'file' ? 2 : 1);
        expect(find.byType(DocumentReader), findsNothing);
        expect(find.textContaining('原位置已变化'), findsOneWidget);
      }
    });
  }
  for (final via in ['历史', '分支']) {
    for (final reason in ['same', 'revision', 'file', 'label']) {
      testWidgets('$via commit and patch path $reason', (t) async {
        await home(t);
        await click(t, 'open');
        await click(t, via);
        await click(t, via == '历史' ? '保留分支切换前的阅读位置' : 'main');
        await click(t, 'lib/main.dart');
        await close(t);
        io.calls.clear();
        if (reason == 'revision') io.revision = 'e' * 40;
        if (reason == 'file') io.noPatch = true;
        if (reason == 'label') {
          io.noHistory = true;
          io.rename = true;
        }
        await click(t, 'open');
        expect(reads().length, 1);
        await click(t, via);
        final ops = reads().map((p) => p.pathSegments.last);
        expect(
          ops.contains('git-commit'),
          reason == 'same' || reason == 'file',
        );
        expect(ops.contains('git-history-diff'), reason == 'same');
        if (reason == 'same') {
          expect(find.text('+  runApp(const Atlas());'), findsOneWidget);
          await back(t);
          expect(find.text('lib/main.dart'), findsOneWidget);
          await back(t);
          expect(find.byTooltip('返回聊天'), findsNothing);
        }
      });
    }
  }
  testWidgets('files and worktree diff resume separately with fresh versions', (
    t,
  ) async {
    await file(t);
    await click(t, '变更');
    await click(t, '未暂存');
    await close(t);
    final hint = w.projectPositions.read(w.scope, w.view!)[ProjectTool.status]!;
    expect(hint.request.version, isEmpty);
    expect(hint.request.section, 'unstaged');
    io.repository = '7' * 64;
    io.calls.clear();
    await click(t, 'git');
    expect(reads().map((u) => u.pathSegments.last), [
      'git-status',
      'git-diff',
      'git-status',
    ]);
    expect(reads().last.queryParameters['version'], io.repository);
    expect(find.byTooltip('暂存文件'), findsOneWidget);
    await click(t, '文件');
    expect(find.text('void main() {'), findsOneWidget);
    io.clean = true;
    await click(t, '变更');
    expect(find.byType(DocumentReader), findsNothing);
    expect(find.textContaining('工作区干净'), findsOneWidget);
  });
  for (final changed in [false, true]) {
    testWidgets(
      'markdown href and line survive only unchanged source $changed',
      (t) async {
        await home(t);
        await click(t, 'open');
        await click(t, 'README.md');
        await tap(t, find.text('查看入口', findRichText: true));
        expect(find.text('第 2 行'), findsOneWidget);
        await close(t);
        if (changed) io.markdown = '# Changed\n\n[查看入口](other.dart#L2)';
        io.calls.clear();
        await click(t, 'open');
        expect(reads().length, changed ? 2 : 3);
        expect(find.text('第 2 行'), changed ? findsNothing : findsOneWidget);
        if (!changed) {
          await back(t);
          expect(find.text('查看入口', findRichText: true), findsOneWidget);
        }
      },
    );
  }
  testWidgets('relative image is reloaded after switching between tabs', (
    t,
  ) async {
    await home(t);
    await click(t, 'open');
    await click(t, 'README.md');
    await click(t, '示例截图');
    await click(t, '分支');
    io.calls.clear();
    await click(t, '文件');
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(reads().last.queryParameters['path'], 'assets/atlas.png');
  });
  testWidgets(
    'reopening restores three independent offsets and submitted search',
    (t) async {
      io.markdown = List.generate(175, (i) => '段落 $i 开发手册').join('\n\n');
      await home(t);
      await click(t, 'open');
      await t.enterText(find.byType(TextField), 'README');
      await tap(t, find.byTooltip('搜索文件'));
      await t.enterText(find.byType(TextField), '另一个筛选');
      await click(t, 'README.md');
      ScrollController rendered() =>
          t.widget<ListView>(find.byType(ListView)).controller!;
      ScrollController source() =>
          t.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
      rendered().jumpTo(365);
      await t.pumpAndSettle();
      await tap(t, find.byTooltip('查看源码'));
      source().jumpTo(460);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '段落');
      await t.pumpAndSettle();
      source().jumpTo(730);
      await t.pumpAndSettle();
      await close(t);
      await click(t, 'open');
      expect(find.text('段落'), findsOneWidget);
      expect(source().offset, closeTo(730, 1));
      await tap(t, find.byTooltip('清除行筛选'));
      expect(source().offset, closeTo(460, 1));
      await tap(t, find.byTooltip('预览文档'));
      expect(rendered().offset, closeTo(365, 1));
      await back(t);
      expect(find.text('另一个筛选'), findsOneWidget);
      expect(reads().last.queryParameters['search'], 'README');
    },
  );
  for (final mode in ['tab', 'close', 'switch']) {
    testWidgets('late parent response cannot reopen after $mode', (t) async {
      await file(t);
      await close(t);
      io.calls.clear();
      io.holdOperation = 'workspace';
      io.gate = Completer();
      await t.tap(find.text('open'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(reads(), hasLength(1));
      switch (mode) {
        case 'tab':
          await t.tap(find.text('变更').first);
          await t.pump();
          expect(reads().last.pathSegments.last, 'git-status');
        case 'close':
          await t.binding.handlePopRoute();
          await t.pump(const Duration(milliseconds: 400));
        case 'switch':
          await w.open(w.chats[1]);
      }
      io.gate!.complete();
      await t.pumpAndSettle();
      expect(reads().where((u) => u.queryParameters['path'] == 'lib'), isEmpty);
      expect(find.byType(DocumentReader), findsNothing);
      if (mode == 'switch') await w.disconnect();
    });
  }
  testWidgets(
    'a directory jump can be restored without changing the parent filter',
    (t) async {
      await home(t);
      await click(t, 'open');
      await t.enterText(find.byType(TextField), 'README');
      await tap(t, find.byTooltip('搜索文件'));
      await tap(t, find.byTooltip('前往目录'));
      await t.enterText(find.byType(TextField).last, 'lib');
      await t.testTextInput.receiveAction(TextInputAction.go);
      await t.pumpAndSettle();
      await click(t, 'main.dart');
      await close(t);
      await click(t, 'open');
      expect(find.text('void main() {'), findsOneWidget);
      await back(t);
      await back(t);
      expect(find.text('README'), findsOneWidget);
      expect(find.text('lib'), findsNothing);
    },
  );
  testWidgets('no access from attachment selector or another account', (
    t,
  ) async {
    await file(t);
    await close(t);
    io.calls.clear();
    await click(t, 'choose');
    expect(reads().length, 1);
    expect(find.byTooltip('返回聊天'), findsNothing);
    await back(t);
    io.calls.clear();
    io.account = 'f' * 64;
    await click(t, 'open');
    expect(reads(), isEmpty);
    expect(find.text('无法核对原项目，点按重试'), findsOneWidget);
    expect(find.text('main.dart'), findsNothing);
  });

  for (final action in ['retry', 'discard', 'account']) {
    testWidgets(
      'nested read failure can $action without reusing an unchecked filter',
      (t) async {
        await file(t);
        await t.enterText(find.byType(TextField), 'runApp');
        await t.pumpAndSettle();
        await close(t);
        io.previewUnavailable = true;
        await click(t, 'open');
        expect(find.text('放弃恢复，返回列表'), findsOneWidget);
        expect(find.text('runApp'), findsNothing);
        io.calls.clear();
        io.previewUnavailable = false;
        if (action == 'discard') {
          await click(t, '放弃恢复，返回列表');
          expect(find.text('README.md'), findsOneWidget);
          await back(t);
          await click(t, 'open');
          expect(find.text('README.md'), findsOneWidget);
          expect(reads().where((p) => p.path.endsWith('/preview')), isEmpty);
        } else {
          if (action == 'account') io.account = 'c' * 64;
          await tap(t, find.textContaining('点此重试'));
          if (action == 'account') {
            expect(reads(), isEmpty);
            expect(find.text('无法核对原项目，点按重试'), findsOneWidget);
          } else {
            expect(find.text('runApp'), findsOneWidget);
            expect(reads(), hasLength(3));
          }
        }
      },
    );
  }
  testWidgets('warm tab checks target before any nested filter is used', (
    t,
  ) async {
    await file(t);
    await click(t, '历史');
    io.calls.clear();
    io.account = 'e' * 64;
    await click(t, '文件');
    expect(reads(), isEmpty);
    expect(find.text('无法核对原项目，点按重试'), findsOneWidget);
  });
  testWidgets('reopen after refresh does not reuse the old Git token', (
    t,
  ) async {
    await home(t);
    await click(t, 'git');
    await click(t, '已暂存');
    io.calls.clear();
    io.repository = '8' * 64;
    await tap(t, find.byTooltip('刷新项目内容'));
    expect(reads().last.queryParameters['version'], io.repository);
    expect(reads().first.queryParameters.containsKey('version'), isFalse);
    expect(find.byTooltip('取消暂存'), findsOneWidget);
  });

  testWidgets(
    'a second-page diff is found through new status pages and version',
    (t) async {
      io.staged = 235;
      await home(t);
      await click(t, 'git');
      final list = t.widget<ListView>(find.byType(ListView)).controller!;
      for (var i = 0; i < 6; i++) {
        list.jumpTo(list.position.maxScrollExtent);
        await t.pumpAndSettle();
        if (find.text('加载更多').hitTestable().evaluate().isNotEmpty) break;
      }
      await click(t, '加载更多');
      list.jumpTo(list.position.maxScrollExtent);
      await t.pumpAndSettle();
      await click(t, 'lib/file233.dart');
      await close(t);
      io.calls.clear();
      io.repository = 'b' * 64;
      await click(t, 'git');
      expect(reads().map((u) => u.pathSegments.last), [
        'git-status',
        'git-status',
        'git-diff',
        'git-status',
      ]);
      expect(reads().map((u) => u.queryParameters['offset']), [
        '0',
        '200',
        null,
        '200',
      ]);
      expect(reads().map((u) => u.queryParameters['version']), [
        null,
        io.repository,
        null,
        io.repository,
      ]);
      expect(find.byTooltip('取消暂存'), findsOneWidget);
      await back(t);
      expect(find.text('lib/file233.dart'), findsOneWidget);
    },
  );

  testWidgets('deep project navigation retains a bounded trail and root', (
    t,
  ) async {
    await home(t);
    await click(t, 'open');
    for (var i = 0; i < 34; i++) {
      await tap(t, find.byTooltip('前往目录'));
      await t.enterText(find.byType(TextField).last, 'sub$i');
      await t.testTextInput.receiveAction(TextInputAction.go);
      await t.pumpAndSettle();
    }
    await close(t);
    final hint = w.projectPositions.read(w.scope, w.view!)[ProjectTool.files]!;
    expect(hint.trail, hasLength(31));
    expect(hint.trail.first.parent.request.path, isEmpty);
    expect(hint.trail.first.jump, isTrue);
    expect(hint.trail.every((e) => e.parent.trail.isEmpty), isTrue);
    expect(hint.request.path, 'sub33');
    await click(t, 'open');
    expect(find.text('sub33'), findsOneWidget);
    await back(t);
    expect(find.text('sub32'), findsOneWidget);
  });
}
