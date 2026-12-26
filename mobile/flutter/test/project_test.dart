import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'project_fixture.dart';

void main() {
  late ProjectFixture io;
  late Workbench w;
  late ProjectReader reader;
  setUp(() async {
    io = ProjectFixture();
    w = Workbench(io);
    await w.connect(machine);
    reader = ProjectReader(w);
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });

  test(
    'project paths are relative and blocked links never produce a route',
    () async {
      for (final path in [
        '../x',
        'x/../y',
        '/tmp',
        'a//b',
        './etc',
        'a\\b',
        'C:/x',
        '.git/config',
        'x/.git./y',
        'x\n',
        'a/\u202eb',
      ]) {
        await expectLater(
          reader.read(ProjectQuery(ProjectTool.preview, path: path)),
          throwsStateError,
        );
      }
      expect(io.calls.where((p) => p.contains('workspace')), isEmpty);
      final files = await reader.read(const ProjectQuery(ProjectTool.files));
      expect(files.items.last.target, isNull);
      final query = const ProjectQuery(
        ProjectTool.preview,
        path: 'a ?#&b.md',
      ).route(w.selected!);
      expect(Uri.parse(query).queryParameters['path'], 'a ?#&b.md');
      expect(
        Uri.parse(query).queryParameters.keys,
        unorderedEquals(['path', 'host']),
      );
      expect(io.writes, isEmpty);
    },
  );

  test(
    'directory search, hidden files, nested preview on every entry',
    () async {
      for (final e in w.api.entries) {
        await w.choose(e);
        final reader = ProjectReader(w);
        final hidden = await reader.read(
          const ProjectQuery(
            ProjectTool.files,
            search: 'git',
            hidden: true,
            sort: 'size-asc',
          ),
        );
        expect(hidden.items.single.name, '.gitignore');
        final files = await reader.read(const ProjectQuery(ProjectTool.files));
        final lib = await reader.read(files.items.first.target!);
        final source = await reader.read(lib.items.single.target!);
        expect(source.source, contains('runApp'));
        expect(io.calls.last, contains(e.deep ? 'sessionId=$first' : 'host='));
      }
      expect(io.writes, isEmpty);
    },
  );
  test('Git version after diff and membership before project read', () async {
    final status = await reader.read(const ProjectQuery(ProjectTool.status));
    expect(status.items.map((r) => r.note), ['已暂存', '未暂存', '未跟踪']);
    expect((await reader.read(status.items[1].target!)).source, contains('@@'));
    io.swapped = true;
    await expectLater(
      reader.read(status.items.first.target!),
      throwsStateError,
    );
    io.cwd = '/other';
    await expectLater(
      reader.read(const ProjectQuery(ProjectTool.files)),
      throwsStateError,
    );
    expect(io.calls.last, contains('member='));
    expect(io.writes, isEmpty);
  });
  test(
    'old file response cannot be displayed after switching session',
    () async {
      io.wait = Completer<void>();
      final loading = reader.read(const ProjectQuery(ProjectTool.files));
      await Future<void>.delayed(Duration.zero);
      await w.open(w.chats[1]);
      io.wait!.complete();
      await expectLater(loading, throwsStateError);
      expect(reader.current, isFalse);
    },
  );
  test('Git history and branches lead to commit-scoped patches', () async {
    for (final tool in [ProjectTool.history, ProjectTool.branches]) {
      final result = await reader.read(ProjectQuery(tool));
      final commit = await reader.read(result.items.single.target!);
      final patch = await reader.read(commit.items.single.target!);
      expect(patch.source, contains('+  runApp'));
      expect(io.calls.last, contains('revision=${io.revision}'));
    }
    expect(io.writes, isEmpty);
  });
  test('malformed child, file and pagination responses are rejected', () {
    expect(
      () => ProjectResult(const ProjectQuery(ProjectTool.files), {
        'path': '',
        'sort': 'name-asc',
        'entries': [
          {'name': 'abc', 'path': 'other/abc', 'kind': 'file', 'size': 1},
        ],
        'total': 1,
      }),
      throwsStateError,
    );
    expect(
      () => ProjectResult(const ProjectQuery(ProjectTool.files), {
        'path': '',
        'sort': 'name-asc',
        'entries': [],
        'total': 300,
        'nextOffset': 0,
      }),
      throwsStateError,
    );
    expect(
      () => ProjectResult(const ProjectQuery(ProjectTool.preview, path: 'x'), {
        'path': 'z',
        'name': 'x',
        'kind': 'text',
        'text': 'other',
      }),
      throwsStateError,
    );
  });
  test('document links stay within the project and retain line anchors', () {
    ProjectQuery? link(String path) => projectLink('docs/intro.md', path);
    expect(
      link('../src/hello%20world.dart#L9-L15')!.path,
      'src/hello world.dart',
    );
    expect(link('#L9')!.line, 9);
    expect(link('./sub/a.md')!.path, 'docs/sub/a.md');
    for (final bad in [
      'https://other.test',
      'file:///tmp/a',
      '//other',
      '/a',
      '../../escape',
      '../.git/index',
      '%2e%2e/a',
      'a%2fb',
      '%5c',
      '%zz',
      'a?host=other',
      'a#L0',
      'a#L-1',
    ]) {
      expect(link(bad), isNull, reason: bad);
    }
  });

  testWidgets(
    'phone project navigation and markdown source preserve composer',
    (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final app = store.read(workbenchProvider);
      await app.connect(machine);
      await app.edit('草稿不变');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('会话详情与工作区'));
      await tap(find.text('项目文件'));
      await tap(find.text('README.md'));
      await tap(find.text('示例截图'));
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(find.byTooltip('查看源码'));
      expect(find.text('# Atlas 项目'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(find.text('变更'));
      await tap(find.text('未暂存'));
      expect(find.text('+  runApp(const Atlas());'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(app.draft, '草稿不变');
      expect(tester.takeException(), isNull);
      expect(io.writes, isEmpty);
      await app.disconnect();
    },
  );
}
