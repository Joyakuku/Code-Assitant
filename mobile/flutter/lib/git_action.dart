import 'dart:convert';
import 'gateway.dart';
import 'project.dart';
import 'transport.dart';

enum GitAction {
  stage('stage', '暂存文件'),
  unstage('unstage', '取消暂存'),
  stageAll('stage-all', '全部暂存'),
  unstageAll('unstage-all', '全部取消暂存'),
  commit('commit', '提交到本地分支'),
  create('create-branch', '创建并切换分支'),
  switchTo('switch-branch', '切换分支'),
  merge('merge', '合并到当前分支'),
  abort('abort-merge', '中止合并');

  const GitAction(this.wire, this.title);
  final String wire, title;
  bool get needsInput => this == commit || this == create;
  bool get branchTarget => this == switchTo || this == merge;

  String? validate(String text) {
    if (this == commit) {
      if (text.trim().isEmpty ||
          text.contains('\x00') ||
          utf8.encode(text).length > 16000) {
        return '请填写提交说明，最多 16000 字节';
      }
    } else if (this == create) {
      if (!branchName(text)) return '请填写有效的本地分支名，最多 200 个字符';
    } else if (text.isNotEmpty) {
      return '此操作不接受输入';
    }
    return null;
  }
}

bool branchName(String name) =>
    name.isNotEmpty &&
    name.length <= 200 &&
    name != '@' &&
    !name.startsWith('-') &&
    !name.endsWith('.') &&
    !RegExp(
      r'[\s~^:?*\[\x00-\x1f\x7f\\\u202a-\u202e\u2066-\u2069]|\.\.|@\{',
    ).hasMatch(name) &&
    name
        .split('/')
        .every(
          (s) => s.isNotEmpty && !s.startsWith('.') && !s.endsWith('.lock'),
        );

void _require(bool condition, [String message = '仓库或会话已变化，请刷新后重新核对']) {
  if (!condition) throw StateError(message);
}

final _sha = RegExp(r'^(?:[0-9a-f]{40}|[0-9a-f]{64})$');
final _version = RegExp(r'^[0-9a-f]{64}$');

bool gitWritable(Snapshot? snapshot) =>
    snapshot != null &&
    snapshot.writable &&
    snapshot.caps['workspace'] != false &&
    snapshot.caps['git'] != false &&
    snapshot.caps['gitWrite'] != false &&
    snapshot.access['canWriteWorkspace'] != false;

class GitState {
  GitState(this.data) {
    _require(
      data['available'] == true &&
          data['section'] == 'all' &&
          _version.hasMatch(version) &&
          scope.isNotEmpty &&
          branch.isNotEmpty &&
          (_sha.hasMatch(commit) || commit == '(initial)') &&
          data.containsKey('operation') &&
          [null, 'merge'].contains(data['operation']),
    );
    _require(
      total == data['total'] &&
          staged <= total &&
          conflicts <= total &&
          pending <= total,
    );
  }
  final Json data;
  String get version => str(data['version']);
  String get branch => str(data['branch']);
  String get scope => str(data['scope']);
  String get commit => str(data['commit']);
  bool get merging => data['operation'] == 'merge';
  int count(String key) {
    final n = obj(data['counts'])[key];
    _require(n is int && n >= 0);
    return n as int;
  }

  int get total => count('total');
  int get staged => count('staged');
  int get conflicts => count('conflict');
  int get pending => count('unstaged') + count('untracked');
  String get proof => jsonEncode([
    version,
    branch,
    commit,
    scope,
    merging,
    total,
    staged,
    conflicts,
    pending,
  ]);
  List<GitAction> get actions => [
    if (pending + conflicts > 0) GitAction.stageAll,
    if (staged > 0) GitAction.unstageAll,
    if (scope == '.' &&
        branch != '(detached)' &&
        conflicts == 0 &&
        (staged > 0 || merging))
      GitAction.commit,
    if (scope == '.' && merging) GitAction.abort,
  ];
  static List<GitAction> available(Json data) {
    try {
      return GitState(data).actions;
    } catch (_) {
      return [];
    }
  }
}

// A persisted marker belongs to the project, even when it is opened from a
// different conversation. Only a verified receipt or an explicit review clears it.
class GitLedger {
  GitLedger(this.reader)
    : key =
          'git:${jsonEncode([reader.w.scope, reader.snapshot.chat.entry.host, reader.snapshot.meta['cwd'] ?? reader.snapshot.chat.row['cwd']])}';
  final ProjectReader reader;
  final String key;
  Future<String?> pending() async {
    _require(reader.current);
    final value = await reader.w.io.read(key);
    _require(reader.current);
    return value;
  }

  Future<void> acknowledge(String marker) => reader.w.projectMutation(() async {
    final status = await reader.read(const ProjectQuery(ProjectTool.status));
    _require(
      status.data['available'] == true &&
          await pending() == marker &&
          reader.current,
    );
    await reader.w.io.save(key, null);
  });
}

class GitIntent {
  GitIntent(
    this.reader,
    this.action,
    this.origin, {
    this.branch = '',
    this.revision = '',
  }) : ledger = GitLedger(reader),
       _permit = reader.w.writePermit {
    final q = origin.query;
    switch (q.tool) {
      case ProjectTool.diff:
        _require(
          action ==
                  (q.section == 'staged'
                      ? GitAction.unstage
                      : GitAction.stage) &&
              projectPath(q.path) &&
              sections.containsKey(q.section) &&
              origin.data['path'] == q.path &&
              origin.data['section'] == q.section &&
              _version.hasMatch(q.version),
        );
        _expected = q.version;
      case ProjectTool.status:
        _require(GitState.available(origin.data).contains(action));
        _expected = str(origin.data['version']);
      case ProjectTool.branches:
        _require(
          action == GitAction.create ||
              action.branchTarget &&
                  branchName(branch) &&
                  _sha.hasMatch(revision) &&
                  _hasBranch(origin.data),
        );
      default:
        throw StateError('无效的 Git 操作来源');
    }
    _require(action.branchTarget || branch.isEmpty && revision.isEmpty);
  }
  final ProjectReader reader;
  final GitLedger ledger;
  final Object? _permit;
  final GitAction action;
  final ProjectResult origin;
  final String branch, revision;
  String _expected = '', detail = '';
  GitState? _state;
  bool _started = false,
      _ready = false,
      _consumed = false,
      posted = false,
      cancelled = false;
  final _paths = <String>{};
  final _pages = <List<String>>[];
  ProjectQuery? _nextStaged;
  bool _reading = false;
  Iterable<String> get paths => _paths;
  int get stagedPages => _pages.length;
  bool get moreStaged => _nextStaged != null;
  bool get valid =>
      !cancelled &&
      _permit != null &&
      _permit == reader.w.writePermit &&
      reader.current &&
      gitWritable(reader.w.view);
  bool get ready => _ready && !_consumed && !_reading && valid;
  List<String> stagedFiles(int index) {
    _check();
    _require(index >= 0 && index < stagedPages);
    return _pages[index];
  }

  String get title => action == GitAction.commit && _state?.merging == true
      ? '完成合并'
      : action.title;

  bool _hasBranch(Json data) {
    final match = rows(
      data['branches'],
    ).where((r) => r['name'] == branch).singleOrNull;
    return match != null &&
        match['id'] == revision &&
        match['current'] == false;
  }

  void _check() => _require(valid);

  Future<GitState> _inspect({String input = ''}) async {
    _check();
    final q = origin.query;
    final page = await reader.read(
      ProjectQuery(ProjectTool.status, offset: q.offset, version: _expected),
    );
    _check();
    final state = GitState(page.data);
    _require(_state == null || state.proof == _state!.proof);
    final subject = state.branch == '(detached)'
        ? '分离 HEAD ${state.commit.substring(0, 12)}'
        : state.branch;
    if (q.tool == ProjectTool.diff) {
      final match = rows(
        page.data['entries'],
      ).where((r) => r['path'] == q.path).singleOrNull;
      _require(
        match != null &&
            match['submodule'] == false &&
            page.items.any(
              (r) => r.target?.path == q.path && r.target?.section == q.section,
            ),
      );
      detail = [
        subject,
        q.path,
        if (str(match!['oldPath']).isNotEmpty) '原路径 ${match['oldPath']}',
        if (q.section == 'conflict') '暂存会将此冲突标记为已解决，请确认文件内容。',
      ].join('\n');
    } else if (q.tool == ProjectTool.status) {
      _require(state.actions.contains(action));
      detail =
          '$subject\n${switch (action) {
            GitAction.stageAll => '将暂存项目全部工作区改动，包括未跟踪文件和其他页面的变更。共 ${state.total} 项变更。'
                '${state.conflicts > 0 ? '其中 ${state.conflicts} 项冲突将标记为已解决。' : ''}',
            GitAction.unstageAll => '取消全部 ${state.staged} 项暂存，保留工作区文件。操作包括其他页面。',
            GitAction.commit => '提交全部 ${state.staged} 项暂存内容，保留未暂存的改动。',
            GitAction.abort => '将尝试恢复合并前的工作区。解决冲突时的改动可能丢失。',
            _ => throw StateError('无效操作'),
          }}';
    } else {
      _require(
        state.scope == '.' && !state.merging && state.total == 0,
        '请在仓库根目录操作，并先处理未提交的改动或合并。',
      );
      final branches = await reader.read(
        const ProjectQuery(ProjectTool.branches),
      );
      _check();
      if (action == GitAction.create) {
        _require(
          input.isEmpty ||
              !rows(branches.data['branches']).any((r) => r['name'] == input),
          '已有同名分支',
        );
        detail = '从 $subject 创建本地分支并切换到该分支。';
      } else {
        _require(state.branch != branch && _hasBranch(branches.data));
        detail = action == GitAction.merge
            ? '将 $branch 合并到 $subject，可能产生提交或冲突。'
            : '从 $subject 切换到 $branch，工作区文件将更新。';
        detail += '\n目标提交 $revision';
      }
    }
    return state;
  }

  Future<void> prepare() async {
    _require(!_started);
    _started = true;
    _check();
    _require(await ledger.pending() == null, '上次 Git 操作结果待核对');
    final state = await _inspect();
    _state = state;
    _expected = state.version;
    if (action == GitAction.commit) {
      _nextStaged = ProjectQuery(
        ProjectTool.status,
        version: _expected,
        section: 'staged',
      );
      await nextStaged();
    } else {
      _check();
      _ready = true;
    }
  }

  // Each page is requested by the reviewer. Validate all of it before
  // publishing any path, and block execution until we cover the exact total.
  Future<void> nextStaged() async {
    final query = _nextStaged, state = _state;
    _check();
    _require(!_reading && !_consumed && query != null && state != null);
    _reading = true;
    try {
      final result = await reader.read(query!);
      _check();
      final data = result.data;
      _require(
        data['section'] == 'staged' &&
            data['version'] == state!.version &&
            data['branch'] == state.branch &&
            data['scope'] == '.' &&
            data['total'] == state.staged &&
            data['commit'] == state.commit &&
            data['operation'] == state.data['operation'] &&
            data['offset'] == _paths.length,
      );
      final additions = <String>{};
      final entries = rows(data['entries']);
      _require(
        data['entries'] is List &&
            entries.length == (data['entries'] as List).length,
      );
      for (final row in entries) {
        final path = str(row['path']);
        _require(
          projectPath(path) &&
              !_paths.contains(path) &&
              additions.add(path) &&
              row['untracked'] == false &&
              row['conflict'] == false &&
              str(row['index']).isNotEmpty &&
              row['index'] != '.',
        );
      }
      final next = result.next;
      _require(
        _paths.length + additions.length == (next?.offset ?? state!.staged),
      );
      _paths.addAll(additions);
      if (additions.isNotEmpty) _pages.add(List.unmodifiable(additions));
      _nextStaged = next;
      _ready = next == null;
    } catch (_) {
      cancelled = true;
      rethrow;
    } finally {
      _reading = false;
    }
  }

  Future<ProjectResult> stagedDiff(int page, String path) async {
    _check();
    _require(!_consumed && !_reading && stagedFiles(page).contains(path));
    _reading = true;
    try {
      final offset = page * 200;
      final result = await reader.read(
        ProjectQuery(
          ProjectTool.diff,
          section: 'staged',
          offset: offset,
          version: _expected,
          path: path,
        ),
        stagedOrigin: ProjectQuery(
          ProjectTool.status,
          section: 'staged',
          offset: offset,
          version: _expected,
        ),
      );
      _check();
      _require(
        const [
          'diff',
          'binary',
          'submodule',
          'large',
        ].contains(result.data['kind']),
      );
      return result;
    } catch (_) {
      cancelled = true;
      rethrow;
    } finally {
      _reading = false;
    }
  }

  Future<String> execute(String input) async {
    _require(ready && action.validate(input) == null);
    _consumed = true;
    final w = reader.w, chat = reader.snapshot.chat;
    return w.projectMutation(() async {
      _check();
      _require(await ledger.pending() == null, '请先核对上次 Git 操作结果');
      final state = await _inspect(input: input);
      final member = await reader.verify();
      _check();
      final fresh = await w.api.recent(member);
      _check();
      _require(gitWritable(fresh) && fresh.binding == reader.snapshot.binding);
      final body = <String, dynamic>{
        'action': action.wire,
        'version': state.version,
        'limit': 200,
        if (action == GitAction.commit) 'message': input,
        if (action == GitAction.create) 'branch': input,
        if (action.branchTarget) ...{
          'branch': branch,
          'branchRevision': revision,
        },
        if (origin.query.tool == ProjectTool.diff) 'path': origin.query.path,
      };
      final marker = jsonEncode({
        'id': uuid.v4(),
        'title': title,
        'branch': state.branch,
        'version': state.version,
      });
      await w.io.save(ledger.key, marker);
      try {
        _check();
        _require(w.projectWriteCurrent);
        posted = true;
        final receipt = await w.io.request(
          chat.route('workspace/git-action'),
          body,
        );
        _require(reader.current && w.projectWriteCurrent);
        final result = obj(receipt['state']), outcome = receipt['outcome'];
        _require(
          result['available'] == true &&
              result['scope'] == state.scope &&
              _version.hasMatch(str(result['version'])),
        );
        final expected = switch (action) {
          GitAction.create => input,
          GitAction.switchTo => branch,
          _ => state.branch,
        };
        _require(result['branch'] == expected);
        final unfinished =
            action == GitAction.merge &&
            result['operation'] == 'merge' &&
            ['conflict', 'merge-pending'].contains(outcome);
        _require(
          unfinished ||
              outcome == 'success' &&
                  (action != GitAction.switchTo ||
                      result['commit'] == revision),
        );
        await w.io.save(ledger.key, null);
        return unfinished ? '合并尚未完成，请检查冲突和暂存内容' : '$title已完成';
      } catch (_) {
        if (!posted && await w.io.read(ledger.key) == marker) {
          await w.io.save(ledger.key, null);
        }
        rethrow;
      }
    });
  }
}
