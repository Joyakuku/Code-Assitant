import 'dart:convert';
import 'dart:typed_data';
import 'documents.dart' show mib;
import 'gateway.dart';
import 'image_digest.dart';
import 'transport.dart';
import 'workbench.dart';

enum ProjectTool {
  files('', '项目文件'),
  preview('/preview', '文件预览'),
  status('/git-status', '变更'),
  history('/git-history', '提交历史'),
  branches('/git-branches', '分支'),
  commit('/git-commit', '提交详情'),
  diff('/git-diff', '工作区差异'),
  historical('/git-history-diff', '提交差异');

  const ProjectTool(this.suffix, this.label);
  final String suffix, label;
}

bool projectPath(String value) =>
    value.isNotEmpty &&
    value.length <= 4096 &&
    !RegExp(r'[\x00-\x1f\x7f\\:\u202a-\u202e\u2066-\u2069]').hasMatch(value) &&
    value
        .split('/')
        .every(
          (part) =>
              !['', '.', '..'].contains(part) &&
              !RegExp(
                r'^\.git[. ]*$|^\.bridge-upload-',
                caseSensitive: false,
              ).hasMatch(part),
        );

void _check(bool ok) {
  if (!ok) throw StateError('项目内容已变化，请刷新');
}

final _version = RegExp(r'^[a-f0-9]{64}$');
final _sha = RegExp(r'^(?:[a-f0-9]{40}|[a-f0-9]{64})$');
const fileOrders = {
  'name-asc': '名称升序',
  'name-desc': '名称降序',
  'modified-desc': '最近修改',
  'modified-asc': '最早修改',
  'size-desc': '从大到小',
  'size-asc': '从小到大',
};

class ProjectQuery {
  const ProjectQuery(
    this.tool, {
    this.path = '',
    this.offset = 0,
    this.line = 0,
    this.search = '',
    this.hidden = false,
    this.sort = 'name-asc',
    this.version = '',
    this.section = '',
    this.revision = '',
    this.limit = 40,
    this.current = false,
  });
  final ProjectTool tool;
  final String path, search, sort, version, section, revision;
  final int offset, limit, line;
  final bool hidden, current;

  ProjectQuery directory(String relative) {
    _check(
      tool == ProjectTool.files && (relative.isEmpty || projectPath(relative)),
    );
    return ProjectQuery(
      ProjectTool.files,
      path: relative,
      sort: sort,
      hidden: hidden,
    );
  }

  String route(Chat chat) {
    _check(
      (path.isEmpty || projectPath(path)) && offset >= 0 && offset % 200 == 0,
    );
    final endpoint = chat.route('workspace${tool.suffix}');
    final location = '&path=${encode(path)}';
    switch (tool) {
      case ProjectTool.files:
        _check(fileOrders.containsKey(sort) && search.length <= 200);
        return '$endpoint$location&offset=$offset&hidden=$hidden&sort=$sort&search=${encode(search)}';
      case ProjectTool.preview:
        _check(path.isNotEmpty);
        return '$endpoint$location';
      case ProjectTool.status:
        _check((version.isEmpty && offset == 0) || _version.hasMatch(version));
        _check(section.isEmpty || section == 'staged' && version.isNotEmpty);
        return '$endpoint&limit=200&offset=$offset${version.isEmpty ? '' : '&version=$version'}${section.isEmpty ? '' : '&section=staged'}';
      case ProjectTool.history:
        _check(limit >= 1 && limit <= 1000);
        return '$endpoint&limit=$limit&ref=${current ? 'current' : 'all'}';
      case ProjectTool.branches:
        return endpoint;
      case ProjectTool.commit:
        _check(_sha.hasMatch(revision));
        return '$endpoint&revision=$revision';
      case ProjectTool.historical:
        _check(path.isNotEmpty && _sha.hasMatch(revision));
        return '$endpoint$location&revision=$revision';
      case ProjectTool.diff:
        _check(
          path.isNotEmpty &&
              _version.hasMatch(version) &&
              sections.containsKey(section),
        );
        return '$endpoint$location&section=$section';
    }
  }
}

const sections = {
  'staged': '已暂存',
  'unstaged': '未暂存',
  'untracked': '未跟踪',
  'conflict': '冲突',
};

class ProjectItem {
  const ProjectItem(this.name, this.note, [this.target]);
  final String name, note;
  final ProjectQuery? target;
}

class ProjectResult {
  ProjectResult._picture(this.query, this.image)
    : data = {
        'kind': 'image',
        'path': query.path,
        'name': query.path.split('/').last,
      };

  ProjectResult(this.query, this.data) {
    final q = query, path = q.path;
    final entries = rows(data['entries']);
    void page() {
      final end = q.offset + entries.length, total = data['total'];
      _check(
        data['entries'] is List &&
            entries.length <= 200 &&
            total is int &&
            total >= end &&
            (q.offset == 0 || entries.isNotEmpty) &&
            (end == total
                ? data['nextOffset'] == null
                : entries.length == 200 && data['nextOffset'] == end),
      );
      if (total > 0) note = '${q.offset + 1}–$end / $total';
      if (end < total) {
        next = ProjectQuery(
          q.tool,
          path: path,
          offset: end,
          version: str(data['version']),
          section: q.section,
          hidden: q.hidden,
          sort: q.sort,
          search: q.search,
        );
      }
    }

    switch (q.tool) {
      case ProjectTool.files:
        _check(data['path'] == path && data['sort'] == q.sort);
        page();
        final seen = <String>{};
        for (final e in entries) {
          final name = str(e['name']), child = str(e['path']), kind = e['kind'];
          _check(
            name.isNotEmpty &&
                !name.contains('/') &&
                seen.add(name) &&
                child == (path.isEmpty ? name : '$path/$name') &&
                ['file', 'directory', 'blocked'].contains(kind),
          );
          if (kind == 'blocked' || !projectPath(child)) {
            items.add(ProjectItem(name, '受限路径或特殊文件'));
          } else if (kind == 'directory') {
            items.add(
              ProjectItem(
                name,
                '文件夹',
                ProjectQuery(
                  ProjectTool.files,
                  path: child,
                  hidden: q.hidden,
                  sort: q.sort,
                ),
              ),
            );
          } else {
            final size = e['size'];
            _check(size is int && size >= 0);
            items.add(
              ProjectItem(
                name,
                size < 1024
                    ? '$size B'
                    : '${(size / 1024).toStringAsFixed(1)} KB',
                ProjectQuery(ProjectTool.preview, path: child),
              ),
            );
          }
        }
        if (entries.isEmpty) note = q.search.isEmpty ? '此目录为空' : '本目录没有匹配项';
      case ProjectTool.status:
        if (data['available'] == false) {
          note = '项目没有可用的 Git 仓库';
          break;
        }
        final version = str(data['version']);
        _check(
          data['available'] == true &&
              _version.hasMatch(version) &&
              (q.version.isEmpty || q.version == version) &&
              data['offset'] == q.offset,
        );
        page();
        note = [
          str(data['branch']),
          entries.isEmpty ? '工作区干净' : note,
        ].where((s) => s.isNotEmpty).join(' · ');
        for (final e in entries) {
          final child = str(e['path']);
          final kinds = <String>[
            if (e['conflict'] == true)
              'conflict'
            else if (e['untracked'] == true)
              'untracked'
            else ...[
              if (str(e['index']).isNotEmpty && e['index'] != '.') 'staged',
              if (str(e['worktree']).isNotEmpty && e['worktree'] != '.')
                'unstaged',
            ],
          ];
          _check(kinds.isNotEmpty);
          for (final section in kinds) {
            items.add(
              ProjectItem(
                child,
                sections[section]!,
                !projectPath(child)
                    ? null
                    : ProjectQuery(
                        ProjectTool.diff,
                        path: child,
                        section: section,
                        offset: q.offset,
                        version: version,
                      ),
              ),
            );
          }
        }
      case ProjectTool.branches:
      case ProjectTool.history:
        final branch = q.tool == ProjectTool.branches;
        final values = data[branch ? 'branches' : 'commits'];
        _check(values is List && (branch || values.length <= q.limit));
        for (final e in rows(values)) {
          final sha = str(e['id']);
          _check(_sha.hasMatch(sha));
          final title = branch ? str(e['name']) : str(e['subject']);
          final labels = [
            if (branch && e['current'] == true) '当前分支',
            sha.substring(0, 8),
            if (branch)
              str(e['upstream'])
            else ...[
              str(e['author']),
              str(e['date']).split('T').first,
              str(e['refs']),
            ],
          ];
          items.add(
            ProjectItem(
              title.isEmpty ? '无标题提交' : title,
              labels.where((s) => s.isNotEmpty).join(' · '),
              ProjectQuery(ProjectTool.commit, revision: sha),
            ),
          );
        }
        if (items.isEmpty) note = branch ? '没有本地分支' : '暂无提交';
        if (!branch && data['hasMore'] == true) {
          if (q.limit < 1000) {
            next = ProjectQuery(
              q.tool,
              limit: (q.limit + 40).clamp(1, 1000),
              current: q.current,
            );
          } else {
            note = '已显示最近 1000 条提交';
          }
        }
      case ProjectTool.commit:
        _check(data['id'] == q.revision && data['entries'] is List);
        note =
            '${str(data['author'])} · ${q.revision.substring(0, 12)}\n${str(data['message'])}';
        for (final e in entries) {
          final child = str(e['path']);
          items.add(
            ProjectItem(
              child,
              [
                str(e['change']),
                str(e['oldPath']),
              ].where((s) => s.isNotEmpty).join(' · '),
              projectPath(child)
                  ? ProjectQuery(
                      ProjectTool.historical,
                      path: child,
                      revision: q.revision,
                    )
                  : null,
            ),
          );
        }
      case ProjectTool.preview:
      case ProjectTool.diff:
      case ProjectTool.historical:
        final file = q.tool == ProjectTool.preview, kind = data['kind'];
        _check(
          data['path'] == path &&
              (!file || data['name'] == path.split('/').last) &&
              (q.tool != ProjectTool.diff || data['section'] == q.section),
        );
        if (file && kind == 'image') {
          final size = data['size'], encoded = str(data['data']);
          if (![
                'image/png',
                'image/jpeg',
                'image/webp',
              ].contains(data['mime']) ||
              size is! int ||
              size <= 0 ||
              size > 1536 * 1024) {
            note = '图片格式或大小超出预览范围';
            break;
          }
          _check(encoded.length == (size + 2) ~/ 3 * 4);
          image = base64Decode(encoded);
          _check(image!.length == size);
        } else if (['binary', 'large', 'submodule'].contains(kind)) {
          note = kind == 'large' ? '差异过大，请在电脑上查看' : '此内容不支持文本预览';
        } else {
          _check(
            (file ? kind == 'text' : ['diff', 'conflict'].contains(kind)) &&
                data['text'] is String,
          );
          source = str(data['text']);
          if (source.isEmpty) note = file ? '空文件' : '没有文本差异';
          if (kind == 'conflict') note = '冲突文件 · 当前工作区内容';
        }
    }
  }
  final Json data;
  final ProjectQuery query;
  final items = <ProjectItem>[];
  String note = '', source = '';
  Uint8List? image;
  ProjectQuery? next;
}

class ProjectReader {
  ProjectReader(this.w) : snapshot = w.view!, ticket = w.generation;
  final Workbench w;
  final Snapshot snapshot;
  final int ticket;
  bool get current =>
      w.connected &&
      ticket == w.generation &&
      w.view?.binding == snapshot.binding &&
      w.view!.caps['workspace'] != false &&
      w.view!.access['canReadWorkspace'] != false;
  Future<Chat> verify() async {
    final chat = snapshot.chat,
        cwd = str(snapshot.meta['cwd'] ?? chat.row['cwd']);
    _check(current && cwd.isNotEmpty);
    final enabled = await w.api.authenticate();
    _check(current && enabled.contains(chat.entry.id));
    final member = await w.api.member(
      chat.entry,
      chat.id,
      offset: w.directoryOffset,
    );
    _check(
      current &&
          member != null &&
          member.row['cwd'] == cwd &&
          member.readOnly == chat.readOnly,
    );
    return member!;
  }

  // Only coalesce overlapping GETs *after* each caller has verified its
  // own access. No completed responses or mutable ProjectResults are shared.
  final _reads = <String, Future<Json>>{};
  Future<Json> _readOnce(String path) => _reads.putIfAbsent(
    path,
    () => w.io.request(path).whenComplete(() {
      _reads.remove(path);
    }),
  );

  Future<ProjectResult> read(
    ProjectQuery query, {
    ProjectQuery? stagedOrigin,
  }) async {
    if (stagedOrigin != null) {
      _check(
        query.tool == ProjectTool.diff &&
            query.section == 'staged' &&
            stagedOrigin.tool == ProjectTool.status &&
            stagedOrigin.section == 'staged' &&
            stagedOrigin.version == query.version &&
            stagedOrigin.offset == query.offset &&
            _version.hasMatch(query.version),
      );
    }
    final chat = snapshot.chat, path = query.route(chat);
    bool allowed() =>
        current &&
        (query.tool == ProjectTool.files ||
            query.tool == ProjectTool.preview ||
            w.view!.caps['git'] != false);
    _check(allowed());
    await verify();
    _check(allowed());
    final io = w.io;
    if (query.tool == ProjectTool.preview &&
        RegExp(
          r'\.(png|jpe?g|webp)$',
          caseSensitive: false,
        ).hasMatch(query.path) &&
        io is BinaryTransport) {
      final route =
          "${chat.route('workspace/download')}&path=${encode(query.path)}&preview=1";
      final reply = await (io as BinaryTransport).download(route);
      if (!allowed() ||
          reply.status != 200 ||
          reply.length < 1 ||
          reply.length > 20 * mib ||
          reply.contentRange.isNotEmpty ||
          !RegExp(r'^"sha256-[a-f0-9]{64}"$').hasMatch(reply.etag)) {
        await reply.data.listen(null).cancel();
        throw StateError(
          reply.status == 413 || reply.length > 20 * mib
              ? '图片超过打开限制，请检查图片大小与电脑端传输设置'
              : '项目图片不可用，请刷新后重试',
        );
      }
      final bytes = Uint8List(reply.length);
      var offset = 0;
      await for (final chunk in reply.data) {
        _check(allowed() && offset + chunk.length <= bytes.length);
        bytes.setRange(offset, offset + chunk.length, chunk);
        offset += chunk.length;
      }
      _check(
        offset == bytes.length &&
            reply.etag == '"sha256-${await imageDigest(bytes)}"' &&
            allowed(),
      );
      return ProjectResult._picture(query, bytes);
    }
    final response = await _readOnce(path);
    _check(allowed());
    if (query.tool == ProjectTool.diff) {
      // A filtered staged page and the all-changes list have independent
      // offsets. Confirm membership in exactly the index the user inspected.
      final status =
          stagedOrigin ??
          ProjectQuery(
            ProjectTool.status,
            offset: query.offset,
            version: query.version,
          );
      final verified = ProjectResult(
        status,
        await w.io.request(status.route(chat)),
      );
      _check(
        allowed() &&
            (stagedOrigin == null || verified.data['section'] == 'staged') &&
            verified.items.any(
              (r) =>
                  r.target?.path == query.path &&
                  r.target?.section == query.section,
            ),
      );
    }
    return ProjectResult(query, response);
  }
}

/// Resolve each component before constructing the workspace query. Uri.parse
/// would normalize away some leading '..' segments before we can reject them.
ProjectQuery? projectLink(String source, String href) {
  if (!projectPath(source) ||
      href.isEmpty ||
      href.length > 4096 ||
      href.startsWith('/') ||
      href.contains('?') ||
      href.contains('\\')) {
    return null;
  }
  // Decode only once. Encoded separators, traversal and nested escapes
  // must not acquire another meaning on the next request.
  if (RegExp(r'%(?:2e|2f|5c|25|23|3f)', caseSensitive: false).hasMatch(href)) {
    return null;
  }
  final suffix = RegExp(
    r':([1-9][0-9]{0,7})(?:-([1-9][0-9]{0,7}))?$',
  ).firstMatch(href);
  if (suffix != null && suffix.start > 0 && !href.contains('#')) {
    href = '${href.substring(0, suffix.start)}#L${suffix[1]}';
  }
  final parts = href.split('#');
  if (parts.length > 2) return null;
  final line = parts.length == 1
      ? 0
      : int.tryParse(
              RegExp(
                    r'^L([1-9]\d{0,7})(?:-L?[1-9]\d{0,7})?$',
                  ).firstMatch(parts.last)?[1] ??
                  '',
            ) ??
            -1;
  if (line < 0) return null;
  final segments = source.split('/');
  if (parts.first.isNotEmpty) {
    segments.removeLast();
    for (final raw in parts.first.split('/')) {
      if (raw == '.') continue;
      if (raw == '..') {
        if (segments.isEmpty) return null;
        segments.removeLast();
        continue;
      }
      String name;
      try {
        name = Uri.decodeComponent(raw);
      } on FormatException {
        return null;
      } on ArgumentError {
        return null;
      }
      if (name.contains('/') || !projectPath(name)) return null;
      segments.add(name);
    }
  }
  final path = segments.join('/');
  if (!projectPath(path)) return null;
  return ProjectQuery(ProjectTool.preview, path: path, line: line);
}
