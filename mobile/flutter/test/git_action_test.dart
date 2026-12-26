import 'dart:async';
import 'package:code_assistant/git_action.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'project_fixture.dart';

void main() {
  late Workbench w;
  late ProjectReader reader;
  late ProjectFixture io;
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
  Future<ProjectResult> status() =>
      reader.read(const ProjectQuery(ProjectTool.status));
  Future<GitIntent> prepare(GitAction action) async {
    if (action.branchTarget || action == GitAction.create) {
      io.clean = true;
      io.extraBranch = true;
      final origin = await reader.read(
        const ProjectQuery(ProjectTool.branches),
      );
      final intent = GitIntent(
        reader,
        action,
        origin,
        branch: action.branchTarget ? 'feature' : '',
        revision: action.branchTarget ? io.target : '',
      );
      await intent.prepare();
      return intent;
    }
    final page = await status();
    final origin = switch (action) {
      GitAction.stage => await reader.read(page.items[1].target!),
      GitAction.unstage => await reader.read(page.items.first.target!),
      _ => page,
    };
    final intent = GitIntent(reader, action, origin);
    await intent.prepare();
    return intent;
  }

  for (final action in GitAction.values) {
    test('verified ${action.wire} dispatches exactly once', () async {
      if (action == GitAction.abort) io.merging = true;
      final intent = await prepare(action);
      expect(io.writes, isEmpty);
      final input = action == GitAction.create
          ? 'dev/v2'
          : action == GitAction.commit
          ? '修复错误'
          : '';
      final first = intent.execute(input);
      await expectLater(intent.execute(input), throwsStateError);
      expect(await first, contains('已完成'));
      expect(io.writes.single, contains('/workspace/git-action?host=local'));
      expect(io.bodies.single, {
        'version': io.repository,
        'action': action.wire,
        'limit': 200,
        if (action.branchTarget) ...{
          'branch': 'feature',
          'branchRevision': io.target,
        },
        if (action == GitAction.create) 'branch': input,
        if (action == GitAction.commit) 'message': input,
        if ([GitAction.stage, GitAction.unstage].contains(action))
          'path': 'lib/main.dart',
      });
      expect(await intent.ledger.pending(), isNull);
    });
  }
  test(
    'commit verifies every staged page and refuses changed version',
    () async {
      io.staged = 405;
      final intent = await prepare(GitAction.commit);
      expect(intent.paths, hasLength(200));
      expect(intent.ready, isFalse);
      await expectLater(intent.execute('too early'), throwsStateError);
      await intent.nextStaged();
      expect(intent.paths, hasLength(400));
      expect(intent.ready, isFalse);
      await intent.nextStaged();
      expect(intent.ready, isTrue);
      expect(intent.paths, hasLength(405));
      expect(intent.paths.last, 'lib/file404.dart');
      expect(io.calls.where((p) => p.contains('section=staged')), hasLength(3));
      io.repository = '9' * 64;
      await expectLater(intent.execute('fix'), throwsStateError);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'wrong branch tip, account, directory and read-only state stop writes',
    () async {
      final branch = await prepare(GitAction.switchTo);
      io.target = '0' * 40;
      await expectLater(branch.execute(''), throwsStateError);
      io.clean = false;
      final change = await prepare(GitAction.stage);
      io.account = 'b' * 64;
      await expectLater(change.execute(''), throwsStateError);
      io.account = 'a' * 64;
      final moved = await prepare(GitAction.stage);
      io.cwd = '/another';
      await expectLater(moved.execute(''), throwsStateError);
      io.cwd = '/demo/Atlas';
      final readonly = await prepare(GitAction.stageAll);
      io.readOnly = true;
      await expectLater(readonly.execute(''), throwsStateError);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'different scope cannot commit, branch changes require clean tree',
    () async {
      io.scope = 'lib';
      expect(
        GitState.available((await status()).data),
        isNot(contains(GitAction.commit)),
      );
      io.scope = '.';
      final branches = await reader.read(
        const ProjectQuery(ProjectTool.branches),
      );
      await expectLater(
        GitIntent(reader, GitAction.create, branches).prepare(),
        throwsStateError,
      );
      expect(io.writes, isEmpty);
    },
  );
  test('malformed refs and oversized UTF-8 messages are rejected', () {
    for (final value in [
      '@',
      '@{1}',
      '../dev',
      'a.lock',
      'dev//test',
      '-x',
      'a%\n',
      'a:b',
      'a[b',
      'x\\y',
      '.a',
      'abc/.hidden',
      'a..b',
      'release.',
    ]) {
      expect(GitAction.create.validate(value), isNotNull, reason: value);
    }
    expect(GitAction.commit.validate('中' * 5400), isNotNull);
    expect(GitAction.commit.validate('修复缓存'), isNull);
  });
  test(
    'lost receipt persists across reconnect until explicitly reviewed',
    () async {
      final intent = await prepare(GitAction.commit);
      io.lose = true;
      await expectLater(
        intent.execute('fix'),
        throwsA(isA<TimeoutException>()),
      );
      await w.reconnect();
      reader = ProjectReader(w);
      final ledger = GitLedger(reader);
      final marker = await ledger.pending();
      expect(marker, isNotNull);
      await expectLater(prepare(GitAction.stageAll), throwsStateError);
      await expectLater(ledger.acknowledge('stale'), throwsStateError);
      await ledger.acknowledge(marker!);
      expect(await ledger.pending(), isNull);
      expect(io.writes, hasLength(1));
    },
  );
  test('merge conflict is confirmed, malformed receipt stays locked', () async {
    io.conflict = true;
    final merge = await prepare(GitAction.merge);
    expect(await merge.execute(''), contains('冲突'));
    expect(await merge.ledger.pending(), isNull);
    io.conflict = false;
    io.corrupt = true;
    final switchTo = await prepare(GitAction.switchTo);
    await expectLater(switchTo.execute(''), throwsStateError);
    expect(await switchTo.ledger.pending(), isNotNull);
  });
  test(
    'concurrent dialogs and late reply cannot transfer between conversations',
    () async {
      final a = await prepare(GitAction.stage);
      final b = await prepare(GitAction.unstage);
      io.receipt = Completer<void>();
      final sent = a.execute('');
      await Future<void>.delayed(Duration.zero);
      await expectLater(b.execute(''), throwsStateError);
      await w.open(w.chats[1]);
      io.receipt!.complete();
      await expectLater(sent, throwsStateError);
      expect(io.writes, hasLength(1));
      expect(w.selected?.id, second);
      expect(await GitLedger(ProjectReader(w)).pending(), isNotNull);
    },
  );
  test('Codex CLI and DeepSeek retain the selected host and session', () async {
    for (final e in w.api.entries.skip(1)) {
      await w.choose(e);
      reader = ProjectReader(w);
      final action = await prepare(GitAction.stageAll);
      await action.execute('');
      expect(
        io.writes.last,
        contains(
          e.deep
              ? '/deepseek/workspace/git-action?sessionId=$first'
              : '/workspace/git-action?host=codex%3A',
        ),
      );
    }
  });
  testWidgets('review commit, cancel, validate message, then confirm once', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    addTearDown(store.dispose);
    final app = store.read(workbenchProvider);
    await app.connect(machine);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('会话详情与工作区'));
    await tap(find.text('项目文件'));
    await tap(find.text('变更'));
    for (final cancel in [true, false]) {
      await tap(find.byTooltip('Git 操作'));
      await tap(find.text('提交到本地分支'));
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('lib/main.dart'),
        ),
        findsOneWidget,
      );
      expect(io.writes, isEmpty);
      if (cancel) {
        await tap(find.text('取消'));
      } else {
        await tap(find.text('确认执行'));
        expect(find.textContaining('16000'), findsOneWidget);
        await tester.enterText(find.byType(TextField), '保存本地改动');
        await tester.pumpAndSettle();
        await tap(find.text('确认执行'));
      }
    }
    expect(io.bodies.single['message'], '保存本地改动');
    expect(tester.takeException(), isNull);
    await app.disconnect();
  });
}
