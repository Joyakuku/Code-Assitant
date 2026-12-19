import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'offline_page.dart' show saveOffline;
import 'project.dart';
import 'project_page.dart';
import 'session_window.dart';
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

  @override
  Widget build(BuildContext context) {
    final w = target.w;
    final colors = Theme.of(context).colorScheme;
    final s = w.view;
    void close() => Scaffold.of(context).closeEndDrawer();
    return Drawer(
      semanticLabel: '会话工作区',
      child: SafeArea(
        child: !target.current || s == null
            ? Center(
                child: TextButton(
                  onPressed: close,
                  child: const Text('会话已切换，关闭工作区'),
                ),
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
                children: [
                  Row(
                    children: [
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          '工作区',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭工作区',
                        onPressed: close,
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  Container(
                    margin: const EdgeInsets.symmetric(vertical: 10),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.chat.project,
                          style: TextStyle(
                            color: colors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          s.chat.title,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          [
                            s.chat.entry.name,
                            str(s.meta['model']),
                            str(s.meta['effort']),
                            if (!s.writable) '只读',
                            if (s.active) '运行中',
                          ].where((v) => v.isNotEmpty).join(' · '),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  for (final tool in WorkspaceTool.values)
                    if (target.allows(tool))
                      ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        leading: Icon(tool.icon),
                        title: Text(target.label(tool)),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          close();
                          target.launch(context, tool);
                        },
                      ),
                  if (w.archiveAvailable && w.messages.isNotEmpty)
                    ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      leading: const Icon(Icons.offline_pin_outlined),
                      title: const Text('保存离线记录'),
                      onTap: () {
                        if (!target.current) return;
                        final scaffold = Scaffold.of(context);
                        scaffold.closeEndDrawer();
                        saveOffline(scaffold.context, w);
                      },
                    ),
                  const Divider(height: 24),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      '会话详情',
                      style: TextStyle(
                        color: colors.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  for (final item in fields().entries)
                    ListTile(
                      title: Text(item.key),
                      subtitle: Text(item.value),
                      trailing: IconButton(
                        tooltip: '复制${item.key}',
                        onPressed: () => copy(item.key, item.value),
                        icon: const Icon(Icons.copy_outlined, size: 19),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}
