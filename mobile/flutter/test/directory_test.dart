import 'dart:async';
import 'package:code_assistant/attachments.dart';
import 'package:code_assistant/composer_controls.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/project_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'file_fixture.dart';
import 'fixture.dart';

class DirectoryFixture extends FileFixture {
  Completer<void>? gate;
  bool revoked = false, long = false, wrong = false;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path);
    final data = await super.request(path, body);
    if (uri.path.endsWith('/workspace/info')) {
      await gate?.future;
      if (wrong) return {...data, 'kind': 'file'};
    }
    if (uri.path.endsWith('/sync') && revoked && data['meta'] != null) {
      final meta = obj(data['meta']);
      meta['capabilities'] = {...obj(meta['capabilities']), 'workspace': false};
    }
    if (long &&
        uri.path.endsWith('/workspace') &&
        uri.queryParameters['path'] == '') {
      return {
        ...data,
        'total': 100,
        'entries': [
          for (int i = 0; i < 100; i++)
            {'name': 'item$i', 'path': 'item$i', 'size': 10, 'kind': 'file'},
        ],
      };
    }
    return data;
  }
}

void main() {
  const q = ProjectQuery(
    ProjectTool.files,
    path: 'a',
    offset: 200,
    hidden: true,
    sort: 'size-desc',
    search: 'needle',
  );
  for (final path in [
    '',
    'a/b',
    '文档/源 码 + 🧭',
    'lib/#?&host=else',
    'a/%2e%2e/b',
    'a' * 4096,
  ]) {
    test('literal folder path ${path.length} ${path.hashCode}', () {
      final next = q.directory(path);
      expect(next.path, path);
      expect(next.hidden, isTrue);
      expect(next.sort, 'size-desc');
      expect(next.offset, 0);
      expect(next.search, isEmpty);
      expect(next.tool, ProjectTool.files);
    });
  }
  for (final path in [
    '/tmp',
    '../outside',
    'foo/../a',
    'a/.',
    '//other',
    'a//c',
    r'a\b',
    'C:/a',
    'file:///tmp',
    'repo/.git/config',
    '.Git. /config',
    'a/.bridge-upload-001',
    'a\u202eb',
    'a\nc',
    'a' * 4097,
  ]) {
    test('reject invalid directory ${path.hashCode}', () {
      expect(() => q.directory(path), throwsStateError);
    });
  }
  test('no jumping between tools', () {
    expect(
      () => const ProjectQuery(ProjectTool.status).directory('lib'),
      throwsStateError,
    );
  });
  late Workbench w;
  late DirectoryFixture io;
  setUp(() async {
    io = DirectoryFixture();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('原文');
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  test(
    'distinct targets stay encoded and use only the original entry',
    () async {
      for (final e in w.api.entries) {
        await w.choose(e);
        const path = 'lib/中 + %2f #&host=other';
        await ProjectReader(w).read(q.directory(path));
        final uri = Uri.parse(io.calls.last);
        expect(uri.queryParameters['path'], path);
        expect(uri.queryParametersAll['host']?.contains('other'), isNot(true));
        expect(uri.queryParameters['sort'], 'size-desc');
        expect(uri.queryParameters['hidden'], 'true');
        expect(canReferenceProject(w.view!), !w.view!.deep);
      }
      expect(io.writes, isEmpty);
    },
  );
  for (final event in [
    'revoke',
    'account',
    'cwd',
    'wrongType',
    'cancel',
    'disconnect',
    'switch',
  ]) {
    test('do not attach folder on $event', () async {
      final shown = w.view!, key = w.draftKey;
      bool active = true;
      switch (event) {
        case 'revoke':
          io.revoked = true;
        case 'account':
          io.account = 'c' * 64;
        case 'cwd':
          io.cwd = '/other';
        case 'wrongType':
          io.wrong = true;
        default:
          io.gate = Completer();
      }
      final attempt = expectLater(
        w.attachReference(shown, 'lib', true, active: () => active),
        throwsStateError,
      );
      if (io.gate != null) {
        await Future<void>.delayed(Duration.zero);
        expect(io.calls.last, contains('/workspace/info'));
        switch (event) {
          case 'cancel':
            active = false;
          case 'disconnect':
            await w.disconnect();
          case 'switch':
            await w.open(w.chats.last);
        }
        io.gate!.complete();
      }
      await attempt;
      expect(w.files, isEmpty);
      expect(io.vault['files:$key'], isNull);
      expect(io.writes, isEmpty);
      expect(io.posted, isEmpty);
    });
  }
  test('reference cannot be sent after workspace access is revoked', () async {
    await w.attachReference(w.view!, 'lib', true);
    expect(w.canSubmit, isTrue);
    io.revoked = true;
    final fresh = await w.api.recent(w.view!.chat);
    expect(attachmentsReady(fresh, w.files), isFalse);
    expect(w.files.single.path, 'lib');
    expect(io.writes, isEmpty);
  });
  Future<void> home(WidgetTester t, {bool large = false}) async {
    t.view.physicalSize = Size(large ? 320 : 370, 710);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        builder: (_, child) => MediaQuery(
          data: MediaQueryData(
            size: Size(large ? 320 : 370, 710),
            textScaler: TextScaler.linear(large ? 2 : 1),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextButton(
                  onPressed: () => openProject(context, w),
                  child: const Text('工作台'),
                ),
                TextButton(
                  onPressed: () => ComposerControls(w).menu(context),
                  child: const Text('附件'),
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

  Future<void> finish(WidgetTester t) async {
    expect(io.writes, isEmpty);
    expect(io.posted, isEmpty);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  }

  testWidgets('jump, parent and root preserve source position and query', (
    t,
  ) async {
    io.long = true;
    await home(t);
    await tap(t, find.text('工作台'));
    await t.enterText(find.byType(TextField), 'item');
    await tap(t, find.byTooltip('搜索文件'));
    await t.drag(find.byType(ListView), const Offset(0, -362));
    await t.pumpAndSettle();
    double offset() =>
        t.widget<ListView>(find.byType(ListView)).controller!.offset;
    final old = offset();
    expect(old, greaterThan(100));
    await tap(t, find.byTooltip('前往目录'));
    await t.enterText(find.byType(TextField).last, 'lib/src');
    await t.testTextInput.receiveAction(TextInputAction.go);
    await t.pumpAndSettle();
    expect(find.text('src'), findsOneWidget);
    await tap(t, find.byTooltip('前往目录'));
    await tap(t, find.text('上一级'));
    expect(find.text('main.dart'), findsOneWidget);
    await tap(t, find.byTooltip('前往目录'));
    await tap(t, find.text('项目根目录'));
    expect(find.text('item0'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await t.pageBack();
      await t.pumpAndSettle();
    }
    expect(find.text('item'), findsOneWidget);
    expect(offset(), closeTo(old, 1));
    await finish(t);
  });
  testWidgets('large font invalid path cannot generate a request', (t) async {
    await home(t, large: true);
    await tap(t, find.text('工作台'));
    final count = io.calls.length;
    await tap(t, find.byTooltip('前往目录'));
    await t.enterText(find.byType(TextField).last, '../x');
    await t.pumpAndSettle();
    await t.testTextInput.receiveAction(TextInputAction.go);
    await t.pumpAndSettle();
    expect(find.textContaining('请检查目录名'), findsOneWidget);
    await tap(t, find.text('取消'));
    expect(io.calls.length, count);
    await finish(t);
  });
  for (final mode in ['file', 'folder', 'cancel']) {
    testWidgets('composer project chooser $mode', (t) async {
      await home(t);
      await tap(t, find.text('附件'));
      await tap(t, find.text('引用项目文件'));
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.text('引用此文件夹'), findsNothing);
      expect(find.byTooltip('上传到项目'), findsNothing);
      await tap(t, find.text('lib'));
      if (mode == 'cancel') {
        io.gate = Completer();
        await t.tap(find.text('引用此文件夹'));
        await t.pump();
        expect(w.projectBusy, isTrue);
        await t.pageBack();
        await t.pump(const Duration(milliseconds: 400));
        io.gate!.complete();
        await t.pumpAndSettle();
        expect(w.files, isEmpty);
      } else {
        await tap(t, find.text(mode == 'file' ? 'main.dart' : '引用此文件夹'));
        expect(w.files.single.path, mode == 'file' ? 'lib/main.dart' : 'lib');
        expect(find.text('附件'), findsOneWidget);
      }
      expect(w.draft, '原文');
      expect(io.calls.where((s) => s.contains('/workspace/preview')), isEmpty);
      await finish(t);
    });
  }
  testWidgets(
    'directory menu supports ZIP cancellation and current reference',
    (t) async {
      await home(t);
      await tap(t, find.text('工作台'));
      await tap(t, find.text('lib'));
      await tap(t, find.byTooltip('当前文件夹操作'));
      await tap(t, find.text('下载当前文件夹 ZIP'));
      await tap(t, find.text('取消'));
      expect(io.ranges, isEmpty);
      await tap(t, find.byTooltip('当前文件夹操作'));
      await tap(t, find.text('引用此文件夹'));
      expect(w.files.single.path, 'lib');
      await finish(t);
    },
  );
}
