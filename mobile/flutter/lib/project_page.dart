import 'ui_timing.dart';
import 'project_positions.dart';
import 'attachments.dart';
import 'project_directory.dart';
import 'document_reader.dart';
import 'picture_viewer.dart';
import 'file_controls.dart';
import 'dart:convert';
import 'git_action.dart';
import 'git_dialog.dart';
import 'dialogs.dart';
import 'transport.dart';
import 'package:flutter/material.dart';
import 'conversation.dart';
import 'project.dart';
import 'workbench.dart';

void openProject(
  BuildContext context,
  Workbench w, {
  ProjectTool tool = ProjectTool.files,
}) {
  if (w.view == null) return;
  final reader = ProjectReader(w);
  Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => ScaffoldMessenger(
        child: ProjectPage(reader, ProjectQuery(tool), root: true),
      ),
    ),
  );
}

Future<void> chooseProjectReference(BuildContext context, Workbench w) async {
  if (w.view == null || !canReferenceProject(w.view!)) return;
  final reader = ProjectReader(w);
  await Navigator.push<bool>(
    context,
    MaterialPageRoute<bool>(
      builder: (_) => ScaffoldMessenger(
        child: ProjectPage(
          reader,
          const ProjectQuery(ProjectTool.files),
          choosing: true,
        ),
      ),
    ),
  );
}

class ProjectPage extends StatefulWidget {
  const ProjectPage(
    this.reader,
    this.query, {
    super.key,
    this.root = false,
    this.choosing = false,
    this.linkDepth = 0,
  });
  final ProjectReader reader;
  final ProjectQuery query;
  final bool root, choosing;
  final int linkDepth;
  @override
  State<ProjectPage> createState() => _ProjectPageState();
}

const _tools = [
  ProjectTool.files,
  ProjectTool.status,
  ProjectTool.history,
  ProjectTool.branches,
];
const _icons = [
  Icons.folder_outlined,
  Icons.difference_outlined,
  Icons.history,
  Icons.account_tree_outlined,
];

class _ProjectPageState extends State<ProjectPage> {
  late ProjectQuery query = widget.query;
  final search = TextEditingController(),
      scroll = ScrollController(keepScrollOffset: false);
  final _positions = <ProjectTool, TabPosition>{};
  var _viewport = GlobalKey();
  int _touch = 0;
  final _rows = <int, GlobalKey>{};
  TabPosition? _restore;
  late ProjectTool _tab = widget.query.tool;
  final _trail = <ProjectHop>[];
  DocumentPosition? _document;
  int get _linkDepth =>
      widget.linkDepth + _trail.where((e) => e.link != null).length;
  bool get _nested => widget.root && _trail.isNotEmpty;

  void _saveTab() {
    if (data == null || failed != null || loading) return;
    _positions[_tab] = _remember().withTrail(_trail);
  }

  void _showTab(ProjectTool tool, {bool verified = false}) {
    _tab = tool;
    _trail.clear();
    final saved = _positions[tool];
    if (!verified && saved != null && saved.trail.isNotEmpty) {
      // A tab may have been inactive for a long time. Check identity before
      // showing its filter or requesting the saved path.
      ticket++;
      data = null;
      query = ProjectQuery(tool);
      search.clear();
      _reopen();
      return;
    }
    final first = saved?.trail.firstOrNull?.parent ?? saved;
    search.value = first?.search ?? TextEditingValue.empty;
    load(first?.request ?? ProjectQuery(tool), restore: saved);
  }

  void _up() {
    if (!_nested || !active) return;
    FocusScope.of(context).unfocus();
    final parent = _trail.removeLast().parent;
    search.value = parent.search;
    load(parent.request, restore: parent);
  }

  void _openChild(
    ProjectQuery target, {
    bool jump = false,
    String? link,
    String? branch,
  }) {
    if (!active || loading || data == null || failed != null) return;
    if (_trail.length >= 31) {
      // Keep the tool root, then the most recent directories. The first
      // retained directory becomes a validated project-relative jump.
      final dir = _trail[2].parent.request;
      if (dir.tool != ProjectTool.files) return;
      final root = _trail.first.parent;
      _trail.removeRange(0, 2);
      _trail.insert(0, ProjectHop(root, jump: true));
    }
    FocusScope.of(context).unfocus();
    _trail.add(ProjectHop(_remember(), jump: jump, link: link, branch: branch));
    search.clear();
    load(target);
  }

  TabPosition _remember() {
    final tool = query.tool;
    final result = data;
    final input = search.value.copyWith(composing: TextRange.empty);
    final request = tool == ProjectTool.files
        ? ProjectQuery(
            tool,
            path: query.path,
            hidden: query.hidden,
            sort: query.sort,
            search: query.search,
          )
        : tool == ProjectTool.history
        ? ProjectQuery(
            tool,
            current: query.current,
            limit: result?.query.limit ?? query.limit,
          )
        : ProjectQuery(
            tool,
            path: query.path,
            revision: query.revision,
            section: query.section,
            line: query.line,
          );
    final box = _viewport.currentContext?.findRenderObject();
    final pixels = scroll.hasClients
        ? scroll.offset.clamp(0.0, double.infinity)
        : 0.0;
    if (result != null &&
        box is RenderBox &&
        box.attached &&
        box.hasSize &&
        pixels > 0) {
      double top = double.infinity;
      int? first;
      for (final entry in _rows.entries) {
        final row = entry.value.currentContext?.findRenderObject();
        if (row is! RenderBox ||
            !row.attached ||
            !row.hasSize ||
            entry.key >= result.items.length) {
          continue;
        }
        final y = row.localToGlobal(Offset.zero, ancestor: box).dy;
        if (y < top && y + row.size.height > 0 && y < box.size.height) {
          first = entry.key;
          top = y;
        }
      }
      if (first != null) {
        final item = result.items[first];
        return TabPosition(request, input, pixels, result.query.offset, (
          index: first,
          y: top,
          name: item.name,
          section: item.target?.section,
          revision: item.target?.revision,
        ));
      }
    }
    return TabPosition(
      request,
      input,
      0,
      result?.query.offset ?? 0,
      null,
      document: _document,
    );
  }

  void _switch(ProjectTool next) {
    if (_tab == next || !active) return;
    FocusScope.of(context).unfocus();
    _saveTab();
    _showTab(next);
  }

  void _returnToRow(TabPosition saved, int generation, ProjectResult fresh) {
    final anchor = saved.anchor;
    if (anchor == null || anchor.index >= fresh.items.length) return;
    final item = fresh.items[anchor.index];
    if (item.name != anchor.name ||
        item.target?.section != anchor.section ||
        item.target?.revision != anchor.revision) {
      return;
    }
    final touch = _touch;
    void place(int attempt) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            ticket != generation ||
            !active ||
            data != fresh ||
            touch != _touch ||
            !scroll.hasClients ||
            scroll.position.isScrollingNotifier.value) {
          return;
        }
        final row = _rows[anchor.index]?.currentContext?.findRenderObject();
        final box = _viewport.currentContext?.findRenderObject();
        var target = saved.pixels;
        if (row is RenderBox &&
            row.attached &&
            row.hasSize &&
            box is RenderBox &&
            box.attached) {
          final y = row.localToGlobal(Offset.zero, ancestor: box).dy;
          target = scroll.offset + y - anchor.y;
        }
        final position = target.clamp(0.0, scroll.position.maxScrollExtent);
        if ((scroll.offset - position).abs() < 0.25) return;
        scroll.jumpTo(position);
        // A lazy sliver may revise its extent after measuring the target page.
        if (attempt < 3) place(attempt + 1);
      });
    }

    place(0);
  }

  void _prepend(ProjectResult old, ProjectResult result) {
    final prior = old.items.map((r) => (r.name, r.target?.section)).toSet();
    if (result.items.any((r) => prior.contains((r.name, r.target?.section)))) {
      throw StateError('目录已变化');
    }
    result.items.insertAll(0, old.items);
  }

  ProjectResult? data;
  ProjectQuery? failed;
  bool loading = false, showSource = false;
  int ticket = 0;
  late GitLedger ledger = GitLedger(_reader);
  String? marker;
  bool get writable =>
      gitWritable(_reader.w.view) &&
      !_reader.w.projectBusy &&
      !_reader.w.busy &&
      _reader.w.pending.isEmpty &&
      !loading &&
      failed == null &&
      marker == null;

  late ProjectReader _reader = widget.reader;
  late final String _originalKey;
  void _resumeRoute() {
    final w = _reader.w;
    if (w.suspended) {
      ticket++;
      _touch++;
      return;
    }
    if (_reader.ticket == w.generation || !w.resumedTarget(_originalKey)) {
      return;
    }
    final next = ProjectReader(w);
    if (!next.current ||
        next.snapshot.chat.row['readOnly'] !=
            _reader.snapshot.chat.row['readOnly']) {
      return;
    }
    _reader = next;
    ledger = GitLedger(next);
    if (loading || checking) {
      loading = checking = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && next.current && !closed) load(query);
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _originalKey = _reader.w.draftKey;
    _reader.w.addListener(_resumeRoute);
    showSource = widget.query.line > 0;
    final reader = _reader;
    if (widget.root && !widget.choosing && reader.current) {
      final w = reader.w;
      _positions.addAll(w.projectPositions.read(w.scope, w.view!));
    }
    if (_positions.isEmpty) {
      load(widget.query);
    } else {
      _reopen();
    }
  }

  bool checking = false, verificationFailed = false, closed = false;

  Future<void> _reopen() async {
    final reader = _reader, w = reader.w;
    setState(() {
      checking = true;
      verificationFailed = false;
    });
    try {
      // Recheck account, owner and permissions before displaying a previous
      // filter or sending it back to the selected project.
      final fresh = await w.verifyTarget(
        reader.snapshot,
        reader.ticket,
        writable: false,
      );
      if (!mounted || closed || !reader.current) return;
      if (fresh.caps['workspace'] == false ||
          fresh.access['canReadWorkspace'] == false ||
          fresh.chat.row['readOnly'] != reader.snapshot.chat.row['readOnly'] ||
          fresh.caps['git'] == false && query.tool != ProjectTool.files) {
        throw StateError('项目权限已变化');
      }
      if (fresh.caps['git'] == false || w.view!.caps['git'] == false) {
        _positions.removeWhere((tool, _) => tool != ProjectTool.files);
      }
      checking = false;
      _showTab(_tab, verified: true);
    } catch (_) {
      if (!mounted || closed || reader != _reader) return;
      setState(() {
        checking = false;
        verificationFailed = true;
      });
    }
  }

  void _rememberOnExit(bool popped, Object? _) {
    final reader = _reader;
    if (!popped) {
      if (mounted && !reader.current && !closed) {
        Navigator.pop(context);
      } else {
        _up();
      }
      return;
    }
    closed = true;
    if (!widget.root ||
        widget.choosing ||
        checking ||
        verificationFailed ||
        !reader.current) {
      return;
    }
    _saveTab();
    final w = reader.w;
    w.projectPositions.save(w.scope, w.view!, _positions);
  }

  @override
  void dispose() {
    _reader.w.removeListener(_resumeRoute);
    search.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> load(
    ProjectQuery request, {
    bool append = false,
    TabPosition? restore,
  }) async {
    final visit = append
        ? null
        : _reader.w.timing.ui.start(
            request.tool == ProjectTool.files ||
                    request.tool == ProjectTool.preview
                ? Surface.project
                : Surface.git,
            waiting: true,
          );
    _restore = restore;
    if (!append && restore == null && !_nested) _positions.remove(request.tool);
    if (restore != null && restore.trail.isNotEmpty) _trail.clear();
    final t = ++ticket;
    final old = data;
    setState(() {
      query = request;
      loading = true;
      failed = null;
      if (!append) {
        data = null;
        _document = null;
        showSource = request.line > 0;
        _rows.clear();
        _viewport = GlobalKey();
        if (scroll.hasClients) scroll.jumpTo(0);
      }
    });
    try {
      bool current() => mounted && !closed && ticket == t && _reader.current;
      final path = restore?.trail ?? const <ProjectHop>[];
      var next = request;
      var position = path.firstOrNull?.parent ?? restore;
      final resolved = <ProjectHop>[];
      late ProjectResult result;
      for (var i = 0; ; i++) {
        result = await _reader.read(next);
        if (!current()) return;
        if (append && old != null && next.offset > 0) _prepend(old, result);
        // Follow only freshly issued cursors, through the former child page
        // when restoring a path, otherwise just through the visible rows.
        while (position != null &&
            result.query.offset < position.lastPage &&
            (i < path.length ||
                position.anchor != null &&
                    result.items.length <= position.anchor!.index + 12) &&
            result.next != null &&
            result.next!.offset > result.query.offset) {
          final more = await _reader.read(result.next!);
          if (!current()) return;
          _prepend(result, more);
          result = more;
        }
        if (i == path.length) break;
        final hop = path[i];
        final child = i + 1 < path.length ? path[i + 1].parent : restore!;
        final target = hop.resolve(result, child.request);
        if (target == null) break;
        resolved.add(hop);
        position = child;
        next = target;
      }
      final currentMarker = await ledger.pending();
      if (!current()) return;
      marker = currentMarker;
      if (path.isNotEmpty) {
        _trail.addAll(resolved);
        search.value = position!.search;
        if (mounted && resolved.length != path.length && active) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('原位置已变化，已返回可核对的上一级')));
        }
      }
      query = result.query;
      data = result;
      visit?.content();
      if (result.source.isNotEmpty && widget.root) {
        final digest = documentDigest(result.source);
        final saved = position?.document;
        _document = saved?.digest == digest
            ? saved
            : (
                digest: digest,
                source: query.line > 0,
                filter: '',
                rendered: 0.0,
                plain: 0.0,
                filtered: 0.0,
              );
        showSource = _document!.source;
      }
      if (position != null) _returnToRow(position, t, result);
      _restore = null;
    } catch (_) {
      if (mounted && ticket == t) failed = request;
    } finally {
      if (mounted && ticket == t) setState(() => loading = false);
    }
  }

  bool get active =>
      mounted &&
      !closed &&
      _reader.current &&
      ModalRoute.of(context)?.isCurrent == true;
  bool get selectable {
    final w = _reader.w;
    return _reader.current &&
        canReferenceProject(w.view!) &&
        !loading &&
        failed == null &&
        data != null &&
        !w.busy &&
        !w.projectBusy &&
        w.files.length < 10 &&
        w.pending.isEmpty;
  }

  Future<void> choose(ProjectQuery target) async {
    if (!active || !selectable || target.path.isEmpty) return;
    final visible = data;
    bool current() => active && data == visible && !loading && failed == null;
    try {
      await _reader.w.attachReference(
        _reader.snapshot,
        target.path,
        target.tool == ProjectTool.files,
        active: current,
      );
      if (mounted && current()) Navigator.pop(context, true);
    } catch (error) {
      if (!mounted || !current()) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error is StateError ? error.message : '无法引用，请重新核对文件和权限',
          ),
        ),
      );
    }
  }

  Future<void> jump() async {
    final source = query;
    final path = await showDialog<String>(
      context: context,
      builder: (_) => DirectoryDialog(source.path, _reader),
    );
    if (path == null || !active || query != source) return;
    if (path == source.path) {
      search.clear();
      listFiles();
    } else {
      await navigate(source.directory(path), jump: true);
    }
  }

  Future<void> navigate(
    ProjectQuery target, {
    bool jump = false,
    String? branch,
  }) async {
    if (widget.root) {
      _openChild(target, jump: jump, branch: branch);
      return;
    }
    if (!active) return;
    if (widget.choosing && target.tool == ProjectTool.preview) {
      await choose(target);
      return;
    }
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
        builder: (_) => ProjectPage(_reader, target, choosing: widget.choosing),
      ),
    );
    if (!mounted || !active || changed != true) return;
    if (widget.choosing) {
      Navigator.pop(context, true);
    } else {
      reload();
    }
  }

  Future<void> review() async {
    final value = marker;
    if (value == null) return;
    try {
      final info = obj(jsonDecode(value));
      final ok = await confirm(
        context,
        '已核对上次 Git 操作？',
        '${str(info['title'])} · ${str(info['branch'])}\n请先检查变更、分支和提交历史。解除锁定不会重新执行操作。',
        '已核对',
      );
      if (!mounted || !ok || !_reader.current) return;
      await ledger.acknowledge(value);
      if (mounted && _reader.current) reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法确认项目状态，请重新打开工作台')));
      }
    }
  }

  Future<void> act(GitAction action, {ProjectItem? item}) async {
    if (!writable || data == null || !_reader.current) return;
    final GitIntent intent;
    try {
      intent = GitIntent(
        _reader,
        action,
        data!,
        branch: item?.name ?? '',
        revision: item?.target?.revision ?? '',
      );
    } catch (_) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('此操作不可用，请刷新项目')));
      return;
    }
    final message = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => GitDialog(intent),
    );
    if (!mounted || message == null || !_reader.current) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
    if (query.tool == ProjectTool.diff) {
      if (_nested) {
        _up();
      } else {
        Navigator.pop(context, true);
      }
    } else if (action == GitAction.merge) {
      _tab = ProjectTool.status;
      load(const ProjectQuery(ProjectTool.status));
    } else {
      reload();
    }
  }

  Widget actionMenu(List<GitAction> actions, {ProjectItem? item}) {
    if (actions.isEmpty) return const SizedBox.shrink();
    return PopupMenuButton<GitAction>(
      tooltip: item == null ? 'Git 操作' : '分支操作 · ${item.name}',
      enabled: writable,
      onSelected: (action) => act(action, item: item),
      itemBuilder: (_) => [
        for (final action in actions)
          PopupMenuItem(
            value: action,
            child: Text(
              action.title,
              style: action == GitAction.abort
                  ? TextStyle(color: Theme.of(context).colorScheme.error)
                  : null,
            ),
          ),
      ],
    );
  }

  void listFiles({String? sort, bool? hidden}) {
    load(
      ProjectQuery(
        ProjectTool.files,
        path: query.path,
        search: search.text.trim(),
        sort: sort ?? query.sort,
        hidden: hidden ?? query.hidden,
      ),
    );
  }

  void reload() {
    if (failed != null && _restore != null) {
      if (_restore!.trail.isNotEmpty) {
        _showTab(_tab);
        return;
      }
      load(failed!, restore: _restore);
      return;
    }
    if (_nested && data != null && !loading && failed == null) {
      _saveTab();
      _showTab(_tab);
      return;
    }
    if (_tools.contains(query.tool) &&
        data != null &&
        !loading &&
        failed == null) {
      final saved = _remember();
      load(saved.request, restore: saved);
      return;
    }
    switch (query.tool) {
      case ProjectTool.files:
        listFiles();
      case ProjectTool.status:
        load(const ProjectQuery(ProjectTool.status));
      default:
        load(query);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: !_nested || !_reader.current,
    onPopInvokedWithResult: _rememberOnExit,
    child: ListenableBuilder(
      listenable: _reader.w,
      builder: (context, _) {
        final valid =
            _reader.current &&
            (query.tool == ProjectTool.files ||
                query.tool == ProjectTool.preview ||
                _reader.w.view!.caps['git'] != false) &&
            (!widget.choosing || canReferenceProject(_reader.w.view!));
        final tool = query.tool, result = data;
        final md =
            tool == ProjectTool.preview &&
            RegExp(
              r'\.(md|markdown)$',
              caseSensitive: false,
            ).hasMatch(query.path);
        final title = query.path.isEmpty
            ? widget.choosing
                  ? '引用项目文件'
                  : tool.label
            : query.path.split('/').last;
        if ((checking || verificationFailed) && valid) {
          return Scaffold(
            appBar: AppBar(title: Text(title)),
            body: Center(
              child: checking
                  ? const CircularProgressIndicator()
                  : TextButton(
                      onPressed: _reopen,
                      child: const Text('无法核对原项目，点按重试'),
                    ),
            ),
          );
        }
        return Scaffold(
          appBar: AppBar(
            title: Text(
              valid ? title : '项目工作台',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              if (_nested)
                IconButton(
                  tooltip: '返回聊天',
                  onPressed: _reader.w.projectBusy
                      ? null
                      : () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              if (valid && tool == ProjectTool.files)
                IconButton(
                  tooltip: '前往目录',
                  icon: const Icon(Icons.drive_file_move_outline),
                  onPressed: _reader.w.projectBusy ? null : jump,
                ),
              if (valid &&
                  !widget.choosing &&
                  !loading &&
                  failed == null &&
                  result != null &&
                  tool == ProjectTool.files &&
                  _reader.w.view?.writable == true &&
                  _reader.w.view?.access['canWriteWorkspace'] != false)
                IconButton(
                  tooltip: '上传到项目',
                  icon: const Icon(Icons.upload_file_outlined),
                  onPressed: loading || _reader.w.projectBusy || _reader.w.busy
                      ? null
                      : () async {
                          final original = query;
                          await projectUpload(context, _reader, query.path);
                          if (mounted && _reader.current && query == original) {
                            reload();
                          }
                        },
                ),
              if (valid && result != null && gitWritable(_reader.w.view)) ...[
                if (tool == ProjectTool.status)
                  actionMenu(GitState.available(result.data)),
                if (tool == ProjectTool.branches)
                  IconButton(
                    tooltip: '创建并切换分支',
                    onPressed: writable ? () => act(GitAction.create) : null,
                    icon: const Icon(Icons.add),
                  ),
                if (tool == ProjectTool.diff)
                  IconButton(
                    tooltip: query.section == 'staged' ? '取消暂存' : '暂存文件',
                    onPressed: writable
                        ? () => act(
                            query.section == 'staged'
                                ? GitAction.unstage
                                : GitAction.stage,
                          )
                        : null,
                    icon: Icon(
                      query.section == 'staged'
                          ? Icons.remove_circle_outline
                          : Icons.add_circle_outline,
                    ),
                  ),
              ],
              if (valid && result != null && result.source.isNotEmpty) ...[
                if (md)
                  IconButton(
                    tooltip: showSource ? '预览文档' : '查看源码',
                    onPressed: () => setState(() {
                      showSource = !showSource;
                      _updateDocument(result, source: showSource);
                    }),
                    icon: Icon(
                      showSource ? Icons.article_outlined : Icons.code,
                    ),
                  ),
                copyButton(
                  context,
                  result.source,
                  resolve: () => mounted && _reader.current && data == result
                      ? result.source
                      : null,
                ),
              ],
              if (valid)
                IconButton(
                  tooltip: '刷新项目内容',
                  onPressed: loading ? null : reload,
                  icon: const Icon(Icons.refresh_rounded),
                ),
            ],
          ),
          bottomNavigationBar:
              widget.root &&
                  (valid && _reader.w.view?.caps['git'] != false ||
                      _reader.w.recovering &&
                          _reader.snapshot.caps['git'] != false)
              ? NavigationBar(
                  selectedIndex: _tools.indexOf(_tab),
                  onDestinationSelected: (index) {
                    if (valid) _switch(_tools[index]);
                  },
                  destinations: [
                    for (var i = 0; i < _tools.length; i++)
                      NavigationDestination(
                        icon: Icon(_icons[i]),
                        label: ['文件', '变更', '历史', '分支'][i],
                      ),
                  ],
                )
              : null,
          body: SafeArea(
            child: Visibility(
              visible: valid || !_reader.w.recovering,
              maintainState: true,
              child: !valid && !_reader.w.recovering
                  ? const Center(child: Text('已离开原会话，请返回聊天'))
                  : Column(
                      children: [
                        if (marker != null &&
                            [
                              ProjectTool.status,
                              ProjectTool.branches,
                              ProjectTool.history,
                            ].contains(tool))
                          TextButton.icon(
                            onPressed: loading || _reader.w.projectBusy
                                ? null
                                : review,
                            icon: const Icon(Icons.info_outline),
                            label: const Text('Git 操作结果待核对 · 不会自动重试'),
                          ),
                        if (tool == ProjectTool.files)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: search,
                                    maxLength: 200,
                                    textInputAction: TextInputAction.search,
                                    onSubmitted: (_) => listFiles(),
                                    decoration: InputDecoration(
                                      counterText: '',
                                      hintText: '在此目录搜索',
                                      filled: true,
                                      prefixIcon: IconButton(
                                        tooltip: '搜索文件',
                                        onPressed: listFiles,
                                        icon: const Icon(Icons.search),
                                      ),
                                      suffixIcon: query.search.isEmpty
                                          ? null
                                          : IconButton(
                                              tooltip: '清除筛选',
                                              icon: const Icon(Icons.close),
                                              onPressed: () {
                                                search.clear();
                                                listFiles();
                                              },
                                            ),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(20),
                                        borderSide: BorderSide.none,
                                      ),
                                    ),
                                  ),
                                ),
                                PopupMenuButton<String>(
                                  tooltip: '排序与隐藏文件',
                                  icon: const Icon(Icons.sort),
                                  onSelected: (key) => key == 'hidden'
                                      ? listFiles(hidden: !query.hidden)
                                      : listFiles(sort: key),
                                  itemBuilder: (_) => [
                                    CheckedPopupMenuItem(
                                      value: 'hidden',
                                      checked: query.hidden,
                                      child: const Text('显示隐藏文件'),
                                    ),
                                    const PopupMenuDivider(),
                                    for (final item in fileOrders.entries)
                                      CheckedPopupMenuItem(
                                        value: item.key,
                                        checked: item.key == query.sort,
                                        child: Text(item.value),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        if (tool == ProjectTool.history)
                          SwitchListTile(
                            title: const Text('仅当前分支'),
                            value: query.current,
                            onChanged: (v) =>
                                load(ProjectQuery(tool, current: v)),
                          ),
                        if (widget.choosing &&
                            query.path.isNotEmpty &&
                            result != null)
                          TextButton.icon(
                            onPressed: selectable ? () => choose(query) : null,
                            icon: const Icon(Icons.folder_open_outlined),
                            label: const Text('引用此文件夹'),
                          ),
                        if (loading || widget.choosing && _reader.w.projectBusy)
                          const LinearProgressIndicator(),
                        if (failed != null &&
                            _restore?.trail.isNotEmpty == true)
                          TextButton(
                            onPressed: () {
                              _positions.remove(_tab);
                              _showTab(_tab);
                            },
                            child: const Text('放弃恢复，返回列表'),
                          ),
                        if (failed != null)
                          Padding(
                            padding: const EdgeInsets.all(14),
                            child: TextButton.icon(
                              onPressed: _restore?.trail.isNotEmpty == true
                                  ? () => _showTab(_tab)
                                  : () => load(
                                      failed!,
                                      append: data != null,
                                      restore: _restore,
                                    ),
                              icon: const Icon(Icons.refresh),
                              label: const Text('内容已变化或暂时无法访问，点此重试'),
                            ),
                          ),
                        if (result != null)
                          Expanded(
                            child: Listener(
                              onPointerDown: (_) => _touch++,
                              onPointerSignal: (_) => _touch++,
                              child: content(result, md),
                            ),
                          ),
                      ],
                    ),
            ),
          ),
        );
      },
    ),
  );

  void _updateDocument(
    ProjectResult result, {
    bool? source,
    String? filter,
    double? rendered,
    double? plain,
    double? filtered,
  }) {
    final prior = _document;
    if (prior == null || data != result || closed) return;
    _document = (
      digest: prior.digest,
      source: source ?? prior.source,
      filter: filter ?? prior.filter,
      rendered: rendered ?? prior.rendered,
      plain: plain ?? prior.plain,
      filtered: filtered ?? prior.filtered,
    );
  }

  bool toolIsFile(ProjectQuery? target) =>
      target?.tool == ProjectTool.files || target?.tool == ProjectTool.preview;
  Widget content(ProjectResult result, bool md) {
    final image = result.image;
    if (image != null) {
      return Center(
        child: PictureViewer(
          key: ObjectKey(image),
          child: Image.memory(
            image,
            cacheWidth: 1600,
            fit: BoxFit.contain,
            semanticLabel: query.path,
            errorBuilder: (_, _, _) => const Text('无法解码图片'),
          ),
        ),
      );
    }
    if (result.source.isNotEmpty) {
      return DocumentReader(
        key: ObjectKey(result),
        text: result.source,
        initialFilter: _document?.filter ?? '',
        initialRendered: _document?.rendered ?? 0,
        initialPlain: _document?.plain ?? 0,
        initialFiltered: _document?.filtered ?? 0,
        onPosition: _document == null
            ? null
            : (mode, offset, filter) {
                switch (mode) {
                  case DocumentMode.rendered:
                    _updateDocument(result, rendered: offset);
                  case DocumentMode.plain:
                    _updateDocument(result, plain: offset, filter: '');
                  case DocumentMode.filtered:
                    _updateDocument(result, filter: filter, filtered: offset);
                }
              },
        line: query.line,
        source: !md || showSource,
        diff: query.tool != ProjectTool.preview,
        fontSize: _reader.w.preferences.fontSize.toDouble(),
        onLink: (href) {
          if (!_reader.current ||
              data != result ||
              ModalRoute.of(context)?.isCurrent != true) {
            return;
          }
          final next = projectLink(query.path, href);
          if (next == null || _linkDepth >= maxDocumentDepth) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  next == null ? '仅支持项目内的相对文件链接和行号' : '已打开 12 层链接，请先返回上一级',
                ),
              ),
            );
            return;
          }
          if (widget.root) {
            _openChild(next, link: href);
            return;
          }
          Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) =>
                  ProjectPage(_reader, next, linkDepth: widget.linkDepth + 1),
            ),
          );
        },
      );
    }
    return ListView.builder(
      key: _viewport,
      controller: scroll,
      padding: const EdgeInsets.only(bottom: 16),
      itemCount: result.items.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          final text = [
            if (query.tool == ProjectTool.files)
              query.path.isEmpty ? _reader.snapshot.chat.project : query.path,
            result.note,
          ].where((s) => s.isNotEmpty).join(' · ');
          if (query.tool == ProjectTool.files &&
              query.path.isNotEmpty &&
              !widget.choosing) {
            return Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
                    child: SelectableText(
                      text,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ),
                if (!loading && failed == null)
                  FileActions(_reader, query, currentFolder: true),
              ],
            );
          }
          return text.isEmpty
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: SelectableText(
                    text,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                );
        }
        if (index > result.items.length) {
          final next = result.next;
          return next == null || failed != null
              ? const SizedBox.shrink()
              : TextButton(
                  onPressed: loading ? null : () => load(next, append: true),
                  child: const Text('加载更多'),
                );
        }
        final item = result.items[index - 1], target = item.target;
        final icon = switch (target?.tool) {
          null => Icons.lock_outline,
          ProjectTool.files => Icons.folder_outlined,
          ProjectTool.preview => Icons.description_outlined,
          ProjectTool.commit => Icons.commit,
          _ => Icons.difference_outlined,
        };
        return ListTile(
          key: _rows.putIfAbsent(index - 1, () => GlobalKey()),
          leading: Icon(
            icon,
            color: target == null
                ? null
                : Theme.of(context).colorScheme.primary,
          ),
          title: Text(item.name, maxLines: 3, overflow: TextOverflow.ellipsis),
          subtitle: Text(item.note),
          trailing: widget.choosing
              ? (target == null
                    ? null
                    : Icon(
                        target.tool == ProjectTool.files
                            ? Icons.chevron_right
                            : Icons.add_circle_outline,
                      ))
              : toolIsFile(target)
              ? FileActions(_reader, target!)
              : query.tool == ProjectTool.branches &&
                    gitWritable(_reader.w.view) &&
                    rows(result.data['branches']).any(
                      (r) => r['name'] == item.name && r['current'] == false,
                    )
              ? actionMenu([GitAction.switchTo, GitAction.merge], item: item)
              : null,
          enabled: target != null && (!widget.choosing || selectable),
          onTap: target == null || widget.choosing && !selectable
              ? null
              : () => navigate(
                  target,
                  branch: query.tool == ProjectTool.branches ? item.name : null,
                ),
        );
      },
    );
  }
}
