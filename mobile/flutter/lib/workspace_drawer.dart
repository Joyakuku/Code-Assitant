import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'offline_page.dart' show saveOffline;
import 'project.dart';
import 'project_page.dart';
import 'session_window.dart';
import 'session_menu.dart';
import 'composer.dart';
import 'queue_page.dart';
import 'reading.dart';
import 'approval_records.dart';
import 'turn_page.dart';
import 'turn_review.dart';
import 'side_chat.dart';
import 'side_page.dart';
import 'task_page.dart';
import 'tasks.dart';
import 'terminal.dart';
import 'terminal_page.dart';
import 'transport.dart';
import 'workbench.dart';

enum WorkspaceTool {
  files(Icons.folder_outlined, '项目文件'),
  git(Icons.difference_outlined, 'Git 变更'),
  terminal(Icons.terminal_outlined, '项目终端'),
  side(Icons.forum_outlined, '侧聊'),
  tasks(Icons.account_tree_outlined, '子智能体');

  const WorkspaceTool(this.icon, this.label);
  final IconData icon;
  final String label;
}

// Capture the original target when building a menu. A tap after an account
// change must never launch a tool against the next selected conversation.
class WorkspaceTarget {
  WorkspaceTarget(this.w) : ticket = w.generation, binding = w.draftKey;
  final Workbench w;
  final int ticket;
  final String binding;
  bool get current =>
      w.connected &&
      !w.suspended &&
      !w.pickerPaused &&
      w.generation == ticket &&
      w.view != null &&
      w.draftKey == binding &&
      w.view!.chat.key == w.selected?.key;
  String get cwd =>
      current ? str(w.view!.meta['cwd'] ?? w.selected?.row['cwd']) : '';
  bool allows(WorkspaceTool tool) {
    if (!current) return false;
    final s = w.view!;
    return switch (tool) {
      WorkspaceTool.files => cwd.isNotEmpty && s.caps['workspace'] != false,
      WorkspaceTool.git =>
        allows(WorkspaceTool.files) && s.caps['git'] != false,
      WorkspaceTool.side => s.canListSides,
      WorkspaceTool.terminal => w.recovery.compose && s.canTerminal,
      WorkspaceTool.tasks => s.canReadTasks,
    };
  }

  String label(WorkspaceTool tool) =>
      tool == WorkspaceTool.tasks && current ? w.view!.taskLabel : tool.label;
  void launch(BuildContext context, WorkspaceTool tool) {
    if (!context.mounted || !allows(tool)) return;
    if (tool == WorkspaceTool.files || tool == WorkspaceTool.git) {
      openProject(
        context,
        w,
        tool: tool == WorkspaceTool.git
            ? ProjectTool.status
            : ProjectTool.files,
      );
      return;
    }
    final page = switch (tool) {
      WorkspaceTool.side => SidePage(SideSpace(w)),
      WorkspaceTool.terminal => TerminalPage(w, binding),
      WorkspaceTool.tasks => TaskPage(TaskReader(w)),
      _ => throw StateError('未知工作区工具'),
    };
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }
}

class WorkspaceDrawer extends StatefulWidget {
  const WorkspaceDrawer(this.target, {super.key});
  final WorkspaceTarget target;
  @override
  State<WorkspaceDrawer> createState() => _WorkspaceDrawerState();
}

class _WorkspaceDrawerState extends State<WorkspaceDrawer> {
  late final target = widget.target;
  Future<void> copy(String key, String value) async {
    if (!target.current || fields()[key] != value) return;
    String result;
    try {
      await Clipboard.setData(ClipboardData(text: value));
      result = '已复制$key';
    } catch (_) {
      result = '无法访问剪贴板';
    }
    if (!mounted || !target.current) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(result)));
  }

  Map<String, String> fields() {
    final s = target.w.view!;
    final values = copyChoices(s.chat);
    values.remove('工作目录');
    return {if (target.cwd.isNotEmpty) '工作目录': target.cwd, ...values};
  }

  LocalHistoryEntry? _history;
  bool _detail = false;

  void _openInfo(bool detail) {
    final route = ModalRoute.of(context);
    if (route == null || !target.current || _history != null) return;
    // Keep the reader and the pinned rail on their current route. Covering
    // the whole route would restart the rail's subscription on every return.
    final entry = LocalHistoryEntry(
      onRemove: () {
        if (mounted && _history != null) setState(() => _history = null);
      },
    );
    route.addLocalHistoryEntry(entry);
    setState(() {
      _history = entry;
      _detail = detail;
    });
  }

  @override
  void dispose() {
    final entry = _history;
    _history = null;
    if (entry != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => entry.remove());
    }
    super.dispose();
  }

  Widget _info() => Column(
    children: [
      Row(
        children: [
          BackButton(onPressed: () => _history?.remove()),
          Expanded(
            child: Text(
              _detail ? '会话详情' : '本轮记录',
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
        ],
      ),
      Expanded(
        child: _detail
            ? ListView(
                children: [
                  for (final item in fields().entries)
                    ListTile(
                      title: Text(item.key),
                      subtitle: SelectableText(item.value),
                      trailing: IconButton(
                        tooltip: '复制${item.key}',
                        onPressed: () => copy(item.key, item.value),
                        icon: const Icon(Icons.copy_outlined, size: 19),
                      ),
                    ),
                ],
              )
            : _TurnRecords(target),
      ),
    ],
  );

  void _openMenu() {
    final w = target.w;
    final current = w.selected;
    if (!target.current ||
        current == null ||
        w.busy ||
        w.projectBusy ||
        w.onlineActionsPaused) {
      return;
    }
    final row = w.chats.where((item) => item.key == current.key).singleOrNull;
    if (row == null || w.entry != row.entry) return;
    final owner = sessionMenuIdentity(row);
    final unread = w.preferences.unread.contains(row.key);
    final scaffold = Scaffold.of(context);
    scaffold.closeEndDrawer();
    sessionMenu(
      scaffold.context,
      w,
      row,
      sourceValid: () {
        if (!target.current ||
            w.onlineActionsPaused ||
            w.preferences.unread.contains(row.key) != unread) {
          return false;
        }
        final live = w.chats.where((item) => item.key == row.key).singleOrNull;
        return live != null && sessionMenuIdentity(live) == owner;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = target.w;
    final colors = Theme.of(context).colorScheme;
    final s = w.view;
    void close() => Scaffold.of(context).closeEndDrawer();
    Widget item(IconData icon, String text, VoidCallback? action) => ListTile(
      minTileHeight: 50,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      minLeadingWidth: 20,
      leading: Icon(icon, size: 20),
      title: Text(text),
      trailing: const Icon(Icons.chevron_right, size: 18),
      onTap: action,
      enabled: action != null,
    );
    final ready = !w.busy && !w.projectBusy && !w.onlineActionsPaused;
    return Drawer(
      semanticLabel: '会话工作区',
      width: (MediaQuery.sizeOf(context).width * .88).clamp(0, 450).toDouble(),
      backgroundColor: colors.surfaceContainerLow,
      child: SafeArea(
        child: !target.current || s == null
            ? Center(
                child: TextButton(
                  onPressed: close,
                  child: const Text('会话已切换，关闭工作区'),
                ),
              )
            : _history != null
            ? _info()
            : ListView(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                children: [
                  Row(
                    children: [
                      IconButton(
                        tooltip: '关闭工作区',
                        onPressed: close,
                        icon: const Icon(Icons.close, size: 20),
                      ),
                      Expanded(
                        child: Text(
                          '工作区',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                    ],
                  ),
                  Container(
                    margin: const EdgeInsets.symmetric(vertical: 10),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.chat.project,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          s.chat.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          [
                            s.chat.entry.name,
                            str(s.meta['model']),
                            str(s.meta['effort']),
                            if (!s.writable) '只读',
                            if (s.active) '运行中',
                          ].where((v) => v.isNotEmpty).join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  for (final tool in WorkspaceTool.values)
                    if (target.allows(tool))
                      item(
                        tool.icon,
                        target.label(tool),
                        w.onlineActionsPaused
                            ? null
                            : () {
                                if (!target.current ||
                                    !target.allows(tool) ||
                                    w.onlineActionsPaused) {
                                  return;
                                }
                                final scaffold = Scaffold.of(context);
                                close();
                                target.launch(scaffold.context, tool);
                              },
                      ),
                  if (w.archiveAvailable && w.messages.isNotEmpty)
                    item(
                      Icons.offline_pin_outlined,
                      '保存离线记录',
                      ready
                          ? () {
                              if (!target.current ||
                                  !w.archiveAvailable ||
                                  w.onlineActionsPaused ||
                                  w.busy ||
                                  w.projectBusy) {
                                return;
                              }
                              final scaffold = Scaffold.of(context);
                              close();
                              saveOffline(scaffold.context, w);
                            }
                          : null,
                    ),
                  if (s.rootWriter)
                    item(
                      Icons.inbox_outlined,
                      '消息管理',
                      ready
                          ? () {
                              if (!target.current ||
                                  w.view?.rootWriter != true ||
                                  w.busy ||
                                  w.projectBusy ||
                                  w.onlineActionsPaused) {
                                return;
                              }
                              close();
                              showMessageManager(
                                context,
                                w,
                                w.view!,
                                target.ticket,
                              );
                            }
                          : null,
                    ),
                  if (w.messages.isNotEmpty)
                    item(
                      Icons.fact_check_outlined,
                      '本轮记录',
                      () => _openInfo(false),
                    ),
                  if (w.entry == s.chat.entry &&
                      w.chats.any((c) => c.key == s.chat.key))
                    item(Icons.more_horiz, '会话操作', ready ? _openMenu : null),
                  item(Icons.article_outlined, '会话详情', () => _openInfo(true)),
                ],
              ),
      ),
    );
  }
}

/// Only inspect the current loaded turn on this explicit, read-only route.
class _TurnRecords extends StatelessWidget {
  const _TurnRecords(this.target);
  final WorkspaceTarget target;

  @override
  Widget build(BuildContext context) {
    final w = target.w;
    final last = str(w.messages.lastOrNull?['turnId']);
    if (!target.current ||
        last.isEmpty ||
        last == 'history' ||
        w.view!.wire['hasNewer'] == true ||
        (w.view!.active && w.view!.turn.isNotEmpty && last != w.view!.turn)) {
      return const Center(child: Text('暂无可核对的本轮记录'));
    }
    final turn = w.messages.reversed.takeWhile((row) => row['turnId'] == last);
    final plan = turn.where(planSource).firstOrNull;
    final changes = turn.where(
      (row) => row['role'] == 'fileChanges' && TurnChanges.parse(row) != null,
    );
    final reviews = turn.where(approvalRecord);
    final todo = plan == null ? <PlanStep>[] : planSteps(plan);
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      children: [
        if (todo.isEmpty && changes.isEmpty && reviews.isEmpty)
          const ListTile(title: Text('暂无可核对的本轮记录')),
        if (todo.isNotEmpty) PlanList(plan!),
        if (plan?['role'] == 'assistant')
          for (final step in todo)
            ListTile(
              leading: Icon(
                step.status == 'completed'
                    ? Icons.check_circle_outline
                    : Icons.circle_outlined,
              ),
              title: Text(step.text),
            ),
        for (final row in changes) ChangeTile(Reading(w, row)),
        if (reviews.isNotEmpty)
          ApprovalRecords([for (final row in reviews) Reading(w, row)]),
      ],
    );
  }
}
