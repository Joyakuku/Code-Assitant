import 'dart:math';
import 'package:flutter/material.dart';
import 'tasks.dart';
import 'task_position.dart';
import 'deepseek.dart';
import 'dialogs.dart' show confirm;
import 'conversation.dart' show copyButton;

class TaskPage extends StatefulWidget {
  const TaskPage(
    this.reader, {
    super.key,
    this.row,
    this.agentId,
    this.selection,
    this.canReturn = false,
  });
  final TaskSelection? selection;
  final bool canReturn;
  final TaskReader reader;
  final TaskRow? row;
  final String? agentId;
  @override
  State<TaskPage> createState() => _TaskPageState();
}

class _TaskPageState extends State<TaskPage> with WidgetsBindingObserver {
  bool foreground = true;
  int visibility = 0;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (!foreground) visibility++;
  }

  TaskList? list;
  TaskDetail? detail;
  final scroll = ScrollController(keepScrollOffset: false);
  final expanded = <int>{};
  bool loading = false;
  String notice = '';
  double get pixels => scroll.hasClients ? scroll.offset : 0.0;

  bool get current =>
      mounted &&
      foreground &&
      _reader.current &&
      ModalRoute.of(context)?.isCurrent == true;

  void leave([TaskSelection? child]) {
    if (!current || loading || !Navigator.canPop(context)) return;
    final reader = _reader;
    if (widget.row != null) {
      if (detail != null && widget.canReturn) {
        Navigator.pop(
          context,
          TaskSelection(widget.row!, detail!, pixels, expanded),
        );
      }
    } else if (list != null) {
      reader.w.taskReturns.save(
        reader.w.scope,
        reader.snapshot,
        TaskReturn(list!, pixels, child),
      );
      Navigator.pop(context);
    }
  }

  Future<void> openDetail(TaskRow row, [TaskSelection? position]) async {
    if (!current || loading || list?.items.contains(row) != true) return;
    final result = await Navigator.push<TaskSelection>(
      context,
      MaterialPageRoute<TaskSelection>(
        builder: (_) =>
            TaskPage(_reader, row: row, selection: position, canReturn: true),
      ),
    );
    if (!mounted || !current) return;
    if (result != null && Navigator.canPop(context)) {
      leave(result);
    } else {
      await load();
    }
  }

  @override
  void dispose() {
    _reader.w.removeListener(_resumeRoute);
    WidgetsBinding.instance.removeObserver(this);
    scroll.dispose();
    super.dispose();
  }

  late TaskReader _reader = widget.reader;
  late final String _originalKey;
  void _resumeRoute() {
    final w = _reader.w;
    if (w.suspended) {
      visibility++;
      return;
    }
    if (_reader.ticket == w.generation || !w.resumedTarget(_originalKey)) {
      return;
    }
    final next = TaskReader(w);
    if (!next.current ||
        next.snapshot.chat.readOnly != _reader.snapshot.chat.readOnly) {
      return;
    }
    _reader = next;
    if (loading) {
      loading = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && next.current) load();
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _originalKey = _reader.w.draftKey;
    _reader.w.addListener(_resumeRoute);
    WidgetsBinding.instance.addObserver(this);
    load(first: true);
  }

  Future<void> load({bool first = false}) async {
    if (loading || !_reader.current) return;
    final ticket = visibility;
    final oldList = list, oldDetail = detail;
    final reader = _reader;
    final resume = first && widget.row == null && widget.agentId == null
        ? reader.w.taskReturns.take(reader.w.scope, reader.snapshot)
        : null;
    final selected = first ? widget.selection : null;
    var offset = pixels;
    notice = '';
    setState(() {
      loading = true;
      list = null;
      detail = null;
    });
    final row = widget.row;
    try {
      if (row == null) {
        final result = await reader.list();
        if (reader != _reader || !reader.current) return;
        list = result;
      } else {
        final result = await reader.detail(row);
        if (reader != _reader || !reader.current) return;
        detail = result;
      }
    } catch (_) {
      // No record from a previous read is displayed after validation fails.
    }
    if (!mounted || reader != _reader || !reader.current) return;
    // A row number alone is not an identity. The gateway may replace the
    // entire recent-turn window or rotate a background log between reads.
    final before = oldDetail?.blocks, after = detail?.blocks;
    final previous = oldList?.items, next = list?.items;
    final sameDetail =
        before != null &&
        after != null &&
        before.length <= after.length &&
        before.indexed.every((e) => after[e.$1] == e.$2);
    final sameList =
        previous != null &&
        next != null &&
        previous.length <= next.length &&
        previous.indexed.every((e) {
          final a = e.$2, b = next[e.$1];
          return a.sameRecord(b) &&
              a.subtitle == b.subtitle &&
              a.expandable == b.expandable;
        });
    if (!sameDetail) expanded.clear();
    if (!sameDetail && !sameList) offset = 0;
    if (selected != null && detail != null && selected.matches(row!, detail!)) {
      expanded.addAll(selected.expanded);
      offset = selected.pixels;
    }
    // Resolve a notice against this verified list once. A lost or changed
    // task falls back to the list, never an unscoped detail endpoint.
    if (first &&
        ticket == visibility &&
        widget.agentId?.isNotEmpty == true &&
        list != null &&
        !_reader.snapshot.deep &&
        resume == null) {
      final requested = list!.items
          .where(
            (row) =>
                row.expandable &&
                row.id.toLowerCase() == widget.agentId!.toLowerCase(),
          )
          .singleOrNull;
      if (requested == null) {
        notice = '任务已变化，请从当前列表中选择';
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (current && ticket == visibility) openDetail(requested);
        });
      }
    }
    if (resume != null && list != null) {
      offset = resume.offset(list!);
      final target = resume.resolve(list!);
      if (target != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (current && ticket == visibility) {
            openDetail(target, resume.child);
          }
        });
      } else if (resume.child != null) {
        notice = '上次的任务已变化，请重新选择';
      }
    }
    setState(() => loading = false);
    if (offset > 0) {
      final result = detail ?? list;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_reader.current ||
            loading ||
            result != (detail ?? list) ||
            !scroll.hasClients ||
            scroll.position.isScrollingNotifier.value ||
            scroll.offset != 0) {
          return;
        }
        scroll.jumpTo(min(offset, scroll.position.maxScrollExtent));
      });
    }
  }

  Future<void> stop(TaskRow row) async {
    final reader = _reader, w = reader.w;
    final s = w.view!;
    if (!await confirm(
          context,
          '停止后台任务？',
          '将停止「${row.title}」。已执行的改动会保留。',
          '停止任务',
        ) ||
        !mounted ||
        !reader.current ||
        w.view?.proof != s.proof) {
      return;
    }
    final done = await w.act(s, 'stop-task', {'task': row});
    if (!mounted || !reader.current) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          done
              ? '已提交停止请求'
              : w.pending.isNotEmpty
              ? '结果待核对，请检查原任务。不会重发'
              : '任务已变化，未提交停止请求',
        ),
      ),
    );
    await load();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _reader.w,
      builder: (context, _) {
        final reader = _reader;
        final valid = reader.current,
            items = list?.items,
            blocks = detail?.blocks;
        final colors = Theme.of(context).colorScheme;
        return Scaffold(
          appBar: AppBar(
            title: Text(
              valid && detail != null
                  ? widget.row!.title
                  : valid && widget.row == null
                  ? reader.snapshot.taskLabel
                  : '任务记录',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              if (valid &&
                  (list != null || widget.canReturn && detail != null) &&
                  Navigator.canPop(context))
                IconButton(
                  tooltip: '返回主聊',
                  onPressed: () => leave(),
                  icon: const Icon(Icons.forum_outlined),
                ),
              IconButton(
                tooltip: '刷新记录',
                onPressed: valid && !loading ? load : null,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: SafeArea(
            child: Visibility(
              visible: valid || !reader.w.recovering,
              maintainState: true,
              child: !valid && !reader.w.recovering
                  ? const Center(child: Text('会话已变化，请返回聊天'))
                  : loading
                  ? const Center(child: CircularProgressIndicator())
                  : items == null && blocks == null
                  ? Center(
                      child: TextButton(
                        onPressed: load,
                        child: const Text('无法核对任务，点按重试'),
                      ),
                    )
                  : ListView.builder(
                      key: ObjectKey(list ?? detail),
                      controller: scroll,
                      padding: const EdgeInsets.only(bottom: 32),
                      itemCount: 1 + max(1, items?.length ?? blocks!.length),
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
                            child: Text(
                              notice.isNotEmpty
                                  ? notice
                                  : list?.note ?? detail!.note,
                              style: Theme.of(context).textTheme.labelLarge
                                  ?.copyWith(color: colors.onSurfaceVariant),
                            ),
                          );
                        }
                        if (items != null) {
                          if (items.isEmpty) {
                            return const ListTile(title: Text('此会话暂无任务记录'));
                          }
                          final row = items[index - 1];
                          return Padding(
                            padding: EdgeInsets.only(
                              left: min(4, row.depth) * 14.0,
                            ),
                            child: ListTile(
                              leading: Icon(
                                row.depth == 0
                                    ? Icons.account_tree_outlined
                                    : Icons.subdirectory_arrow_right,
                              ),
                              title: Text(row.title),
                              subtitle: Text(row.subtitle),
                              trailing:
                                  row.stoppable && reader.w.view!.deepControl
                                  ? IconButton(
                                      onPressed:
                                          reader.w.busy ||
                                              reader.w.projectBusy ||
                                              reader.w.pending.isNotEmpty
                                          ? null
                                          : () => stop(row),
                                      tooltip: '停止后台任务 · ${row.title}',
                                      icon: const Icon(
                                        Icons.stop_circle_outlined,
                                      ),
                                    )
                                  : row.expandable
                                  ? const Icon(Icons.chevron_right)
                                  : null,
                              onTap: row.expandable
                                  ? () => openDetail(row)
                                  : null,
                            ),
                          );
                        }
                        if (blocks!.isEmpty) {
                          return const ListTile(title: Text('暂无正文'));
                        }
                        final block = blocks[index - 1];
                        final open = expanded.contains(index);
                        final visible = !block.output || open;
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(20, 4, 16, 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: block.output
                                        ? Align(
                                            alignment: Alignment.centerLeft,
                                            child: Semantics(
                                              expanded: open,
                                              child: TextButton.icon(
                                                icon: Icon(
                                                  open
                                                      ? Icons.expand_less
                                                      : Icons.expand_more,
                                                ),
                                                label: Text(
                                                  '${open ? '收起' : '展开'} ${block.label}',
                                                ),
                                                onPressed: () => setState(() {
                                                  if (!expanded.remove(index)) {
                                                    expanded.add(index);
                                                  }
                                                }),
                                              ),
                                            ),
                                          )
                                        : Text(
                                            block.label,
                                            style: TextStyle(
                                              fontWeight: FontWeight.w600,
                                              color: colors.primary,
                                            ),
                                          ),
                                  ),
                                  if (visible)
                                    copyButton(
                                      context,
                                      block.body,
                                      resolve: () =>
                                          reader.current &&
                                              detail?.blocks == blocks &&
                                              (!block.output ||
                                                  expanded.contains(index))
                                          ? block.body
                                          : null,
                                    ),
                                ],
                              ),
                              if (visible)
                                SelectableText(
                                  block.body,
                                  style: TextStyle(
                                    height: 1.55,
                                    fontSize: block.output ? 14 : 16,
                                    fontFamily: block.output
                                        ? 'monospace'
                                        : null,
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
        );
      },
    );
  }
}
