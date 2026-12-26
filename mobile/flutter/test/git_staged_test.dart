import 'dart:async';
import 'package:code_assistant/git_action.dart';
import 'package:code_assistant/git_dialog.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'project_fixture.dart';

class _Staged extends ProjectFixture {
  bool duplicate = false, wrongPartition = false;
  Completer<void>? gate;
  @override
  Json gitStatus(Map<String, String> query) {
    final result = super.gitStatus(query);
    if (query['section'] == 'staged') {
      if (wrongPartition) result['section'] = 'all';
      if (duplicate && query['offset'] == '200') {
        rows(result['entries']).last['path'] = 'lib/main.dart';
      }
    } else if (query['offset'] == '200') {
      // A non-staged file precedes this page in the complete listing.
      // The staged-only offset still belongs to file200.
      rows(result['entries']).first['path'] = 'lib/file199.dart';
    }
    return result;
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final q = Uri.parse(path).queryParameters;
    if (q['section'] == 'staged' && q['offset'] == '200' && gate != null) {
      await gate!.future;
    }
    return super.request(path, body);
  }
}

void main() {
  late _Staged io;
  late Workbench w;
  late GitIntent intent;
  setUp(() async {
    io = _Staged()..staged = 201;
    w = Workbench(io);
    await w.connect(machine);
    final reader = ProjectReader(w);
    final source = await reader.read(const ProjectQuery(ProjectTool.status));
    intent = GitIntent(reader, GitAction.commit, source);
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });

  for (final reason in ['duplicate', 'version', 'partition', 'owner']) {
    test('page two fails closed on $reason and cannot submit', () async {
      await intent.prepare();
      expect(intent.ready, isFalse);
      expect(intent.paths, hasLength(200));
      switch (reason) {
        case 'duplicate':
          io.duplicate = true;
        case 'version':
          io.repository = 'f' * 64;
        case 'partition':
          io.wrongPartition = true;
        case 'owner':
          await w.open(w.chats[1]);
      }
      await expectLater(intent.nextStaged(), throwsStateError);
      expect(intent.paths, hasLength(200));
      expect(intent.ready, isFalse);
      await expectLater(intent.execute('blocked'), throwsStateError);
      expect(io.writes, isEmpty);
    });
  }

  test(
    'diff is verified against the filtered page, including after GET',
    () async {
      await intent.prepare();
      await expectLater(
        intent.stagedDiff(0, 'lib/file200.dart'),
        throwsStateError,
      );
      await intent.nextStaged();
      final diff = await intent.stagedDiff(1, 'lib/file200.dart');
      expect(diff.query.offset, 200);
      expect(diff.source, contains('runApp'));
      expect(intent.ready, isTrue);
      io.swapped = true;
      await expectLater(
        intent.stagedDiff(1, 'lib/file200.dart'),
        throwsStateError,
      );
      expect(intent.ready, isFalse);
      expect(io.writes, isEmpty);
    },
  );

  Future<void> start(WidgetTester t) async {
    t.view.physicalSize = const Size(390, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => GitDialog(intent),
              ),
              child: const Text('核对'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('核对'));
    await t.pumpAndSettle();
    expect(find.text('暂存文件 · 第 1 页'), findsOneWidget);
    expect(find.text('lib/main.dart'), findsOneWidget);
    expect(find.textContaining('runApp(const Atlas'), findsOneWidget);
    expect(find.textContaining('runApp(Atlas').hitTestable(), findsOneWidget);
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, '确认执行'))
          .onPressed,
      isNull,
    );
  }

  testWidgets('page by page, inspect files and retain typed commit text', (
    t,
  ) async {
    await start(t);
    await t.tap(find.text('lib/main.dart'));
    await t.pumpAndSettle();
    await t.tap(find.text('lib/file1.dart'));
    await t.pumpAndSettle();
    expect(find.text('lib/file1.dart'), findsOneWidget);
    await t.enterText(find.byType(TextField), '本地提交说明');
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('查看下一页暂存文件'));
    await t.tap(find.text('查看下一页暂存文件'));
    await t.pumpAndSettle();
    expect(find.text('暂存文件 · 第 2 页'), findsOneWidget);
    expect(find.text('lib/file200.dart'), findsOneWidget);
    expect(find.text('本地提交说明'), findsOneWidget);
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, '确认执行'))
          .onPressed,
      isNotNull,
    );
    await t.tap(find.text('上一页'));
    await t.pumpAndSettle();
    expect(find.text('暂存文件 · 第 1 页'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(intent.cancelled, isTrue);
    expect(io.writes, isEmpty);
  });

  testWidgets(
    'cancel while next page is in flight cannot restore a write grant',
    (t) async {
      await start(t);
      io.gate = Completer();
      await t.tap(find.text('查看下一页暂存文件'));
      await t.pump();
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(intent.cancelled, isTrue);
      io.gate!.complete();
      await t.pumpAndSettle();
      expect(intent.paths, hasLength(200));
      expect(intent.ready, isFalse);
      expect(find.byType(GitDialog), findsNothing);
      expect(io.writes, isEmpty);
      expect(t.takeException(), isNull);
    },
  );
}
