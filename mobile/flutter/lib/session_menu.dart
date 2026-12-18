import 'dart:convert';
import 'package:flutter/material.dart';
import 'dialogs.dart';
import 'package:flutter/services.dart';
import 'session_window.dart';
import 'gateway.dart';
import 'session_action.dart';
import 'transport.dart';
import 'workbench.dart';

// Ignore timestamps and progress updates while the menu is open. Changes
// to the selected row, its disclosure fields or available actions end it.
String sessionMenuIdentity(Chat chat) => jsonEncode([
  chat.key,
  chat.title,
  chat.project,
  for (final key in [
    'host',
    'cwd',
    'origin',
    'backend',
    'owner',
    'provider',
    'auth',
    'modelProvider',
    'draftAccountIdentity',
    'projectId',
    'projectKey',
    'bridgePinned',
    'archived',
    'readOnly',
    'readable',
    'available',
    'temporary',
  ])
    chat.row[key],
  obj(chat.row['access'])['readable'],
  obj(chat.row['access'])['readOnly'],
  for (final action in SessionAction.values) action.allowed(chat),
]);

const icons = {
  SessionAction.resume: Icons.play_circle_outline,
  SessionAction.pin: Icons.push_pin_outlined,
  SessionAction.rename: Icons.edit_outlined,
  SessionAction.project: Icons.drive_file_move_outlined,
  SessionAction.fork: Icons.fork_right_outlined,
  SessionAction.archive: Icons.archive_outlined,
  SessionAction.delete: Icons.delete_outline,
};

Future<bool> sessionMenu(
  BuildContext context,
  Workbench w,
  Chat chat, {
  SessionAction? direct,
  bool Function()? sourceValid,
  Future<void> Function()? onApplied,
}) async {
  final generation = w.generation;
  final actions = SessionAction.values.where((a) => a.allowed(chat)).toList();
  bool current() =>
      context.mounted &&
      generation == w.generation &&
      sourceValid?.call() != false &&
      w.entry == chat.entry &&
      w.connected &&
      !w.suspended &&
      !w.pickerPaused;
  void notify(String message) {
    if (!current()) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  if (!current()) return false;
  final archived = chat.row['archived'] == true;
  final unread = w.preferences.unread.contains(chat.key);
  if (direct != null && !actions.contains(direct)) return false;
  final choices = copyChoices(chat);
  var copying = false;
  final action =
      direct ??
      await showModalBottomSheet<Object>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, change) => ListenableBuilder(
            listenable: w,
            builder: (ctx, _) {
              if (!current()) {
                return const SafeArea(
                  child: ListTile(title: Text('会话已变化，请重新打开菜单')),
                );
              }
              void choose(Object result) {
                if (current() &&
                    ctx.mounted &&
                    ModalRoute.isCurrentOf(ctx) == true) {
                  Navigator.pop(ctx, result);
                }
              }

              return PopScope<Object>(
                canPop: !copying,
                onPopInvokedWithResult: (popped, _) {
                  if (!popped && copying) change(() => copying = false);
                },
                child: SafeArea(
                  child: IndexedStack(
                    index: copying ? 1 : 0,
                    children: [
                      ListView(
                        shrinkWrap: true,
                        children: [
                          ListTile(
                            title: Text(
                              chat.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(chat.project),
                          ),
                          const Divider(),
                          if (!archived)
                            ListTile(
                              leading: Icon(
                                unread
                                    ? Icons.mark_email_read_outlined
                                    : Icons.mark_email_unread_outlined,
                              ),
                              title: Text(unread ? '标为已读' : '标为未读'),
                              subtitle: const Text('仅此设备'),
                              enabled:
                                  !w.savingPreferences && !w.preferencesInvalid,
                              onTap: () => choose('unread'),
                            ),
                          if (!archived)
                            ListTile(
                              leading: const Icon(Icons.open_in_new),
                              title: const Text('在只读窗口中打开'),
                              onTap: () => choose('window'),
                            ),
                          ListTile(
                            leading: const Icon(Icons.copy_outlined),
                            title: const Text('复制会话信息'),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () {
                              if (current() && ctx.mounted) {
                                change(() => copying = true);
                              }
                            },
                          ),
                          for (final a in actions)
                            ListTile(
                              textColor: a == SessionAction.delete
                                  ? Theme.of(ctx).colorScheme.error
                                  : null,
                              iconColor: a == SessionAction.delete
                                  ? Theme.of(ctx).colorScheme.error
                                  : null,
                              leading: Icon(
                                archived ? Icons.unarchive_outlined : icons[a],
                              ),
                              title: Text(sessionLabel(a, chat)),
                              onTap: () => choose(a),
                            ),
                        ],
                      ),
                      ListView(
                        shrinkWrap: true,
                        children: [
                          ListTile(
                            leading: BackButton(
                              onPressed: () => change(() => copying = false),
                            ),
                            title: const Text('复制会话信息'),
                            subtitle: Text(
                              chat.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          for (final item in choices.entries)
                            ListTile(
                              title: Text(item.key),
                              subtitle: Text(
                                item.value,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () {
                                if (copying) choose((copy: item.key));
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
  if (action == null || !current()) return false;
  if (!context.mounted) return false;
  if (action == 'window') {
    await showSessionWindow(context, w, chat);
    return false;
  }
  if (action case (copy: final String field)) {
    if (!choices.containsKey(field) || !current()) return false;
    try {
      await Clipboard.setData(ClipboardData(text: choices[field]!));
      notify('已复制$field');
    } catch (_) {
      notify('无法访问剪贴板');
    }
    return false;
  }
  if (action == 'unread') {
    try {
      await w.markUnread(chat, !unread);
    } catch (_) {
      notify('本机标记未确认，请在设置中核对');
    }
    return false;
  }
  if (action is! SessionAction) return false;
  final intent = SessionIntent(
    w,
    chat,
    action,
    sourceValid: sourceValid,
    source: direct == null ? null : w.view,
  );
  final label = sessionLabel(action, chat);
  try {
    final pending = await intent.pending();
    if (!context.mounted || !current()) return false;
    if (pending != null) {
      final previous = str(obj(jsonDecode(pending))['action']);
      if (await confirm(
        context,
        '已核对上次操作？',
        '“${chat.title}”的$previous结果未知。请先在电脑端核对，解除锁定不会重新提交。',
        '已核对',
      )) {
        await intent.acknowledge(pending);
        if (current()) await w.refresh();
      }
      return false;
    }
    await intent.prepare();
    if (!context.mounted || !current()) return false;
    String input = '';
    Json? point;
    final data = intent.preview;
    switch (action) {
      case SessionAction.rename:
        final title = await showDialog<String>(
          context: context,
          builder: (ctx) => _Rename(chat.title, chat.entry.deep),
        );
        if (title == null || title == chat.title) return false;
        input = title;
      case SessionAction.project:
      case SessionAction.fork:
        final project = action == SessionAction.project;
        final items = project
            ? <Json>[
                {'id': '', 'name': '移出当前项目'},
                ...rows(data['projects']),
              ]
            : intent.points;
        final selected = await showModalBottomSheet<Json>(
          context: context,
          showDragHandle: true,
          builder: (ctx) => SafeArea(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: items.length + 1,
              itemBuilder: (_, i) {
                if (i == 0) {
                  return ListTile(
                    title: Text(label),
                    subtitle: Text(chat.title),
                  );
                }
                final item = items[i - 1];
                final text = str(project ? item['name'] : item['text']).trim();
                final same = project && item['id'] == (data['projectId'] ?? '');
                return ListTile(
                  enabled: !same,
                  title: Text(
                    text.isEmpty ? '附件答复' : text,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: same ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(ctx, item),
                );
              },
            ),
          ),
        );
        if (selected == null || !context.mounted || !current()) return false;
        if (project) {
          input = selected['id'];
        } else {
          point = selected;
        }
        if (!await confirm(
          context,
          label,
          project
              ? '将“${chat.title}”${input.isEmpty ? '移出当前项目' : '移动到“${selected['name']}”'}，保留原工作目录。'
              : '从选中的答复创建独立对话，原对话将保留。',
          '确认',
        )) {
          return false;
        }
      case SessionAction.delete:
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('永久删除对话？'),
            scrollable: true,
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '将永久删除以下 ${rows(data['sessions']).length} 条对话及 ${data['subagentCount']} 个子任务。此操作无法撤销。',
                ),
                for (final row in rows(data['sessions']))
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      '• ${row['title'] ?? row['id']}${row['archived'] == true ? '（已归档）' : ''}',
                    ),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(ctx).colorScheme.error,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('永久删除'),
              ),
            ],
          ),
        );
        if (ok != true) return false;
      case SessionAction.resume:
        if (!await confirm(
          context,
          '接续原会话？',
          '将在电脑上重新连接“${chat.title}”的原生运行环境，不会发送消息。',
          '接续',
        )) {
          return false;
        }
      case SessionAction.archive:
        if (!await confirm(
          context,
          archived ? '恢复对话？' : '归档对话？',
          archived
              ? '将“${chat.title}”放回对话列表，不会接续任务。'
              : '“${chat.title}”将从当前列表移除，历史记录保留。',
          archived ? '恢复' : '归档',
        )) {
          return false;
        }
      case SessionAction.pin:
        break;
    }
    if (!current()) return false;
    final result = await intent.execute(input: input, point: point);
    if (!current()) return false;
    notify('$label已完成');
    await onApplied?.call();
    if (!context.mounted ||
        generation != w.generation ||
        w.entry != chat.entry ||
        !w.connected) {
      return true;
    }
    if (action == SessionAction.fork) {
      if (intent.branch != null) {
        await w.open(intent.branch!);
        if (w.selected?.key == intent.branch!.key) await w.refresh();
      } else {
        await w.chooseExact(
          chat.entry,
          jsonEncode([chat.entry.id, chat.entry.host, result['id']]),
        );
      }
    } else if ([SessionAction.archive, SessionAction.delete].contains(action) &&
        chat.key == w.selected?.key) {
      await w.showDirectory(chat.entry);
    } else {
      await w.refresh();
    }
    return true;
  } catch (e) {
    notify(
      intent.posted
          ? '操作结果待核对，请检查电脑端。不会自动重试。'
          : e is StateError
          ? e.message
          : '暂时无法核对会话，请刷新后重试',
    );
    return false;
  }
}

class _Rename extends StatefulWidget {
  const _Rename(this.title, this.deep);
  final bool deep;
  final String title;
  @override
  State<_Rename> createState() => _RenameState();
}

class _RenameState extends State<_Rename> {
  late String value = widget.title;
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('重命名对话'),
    scrollable: true,
    content: TextFormField(
      initialValue: widget.title,
      autofocus: true,
      maxLength: 120,
      onChanged: (v) => setState(() => value = v),
      decoration: InputDecoration(
        border: const OutlineInputBorder(),
        errorText: validTitle(value, deep: widget.deep) ? null : '请输入有效标题',
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed:
            validTitle(value, deep: widget.deep) && value.trim() != widget.title
            ? () => Navigator.pop(context, value.trim())
            : null,
        child: const Text('保存'),
      ),
    ],
  );
}

Future<void> showArchived(BuildContext context, Workbench w) async {
  final entry = w.entry, ticket = w.generation;
  if (entry == null || !entry.deep) return;
  bool current() => w.connected && ticket == w.generation && w.entry == entry;
  Future<List<Chat>> read() async {
    if (!current()) return [];
    final page = await w.api.directory(entry, archived: true);
    return current() ? page.chats : [];
  }

  var listing = read();
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => SafeArea(
        child: ListenableBuilder(
          listenable: w,
          builder: (_, _) => FutureBuilder<List<Chat>>(
            future: listing,
            builder: (_, snap) {
              final items = snap.data ?? [];
              return ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    title: const Text('已归档对话'),
                    subtitle: Text(entry.name),
                    trailing: IconButton(
                      tooltip: '刷新归档',
                      icon: const Icon(Icons.refresh),
                      onPressed: current()
                          ? () => update(() {
                              listing = read();
                            })
                          : null,
                    ),
                  ),
                  if (!current())
                    const ListTile(title: Text('接入已变化，请重新打开'))
                  else if (snap.connectionState != ConnectionState.done)
                    const LinearProgressIndicator()
                  else if (snap.hasError)
                    const ListTile(title: Text('读取失败，请刷新归档'))
                  else if (items.isEmpty)
                    const ListTile(title: Text('暂无已归档对话'))
                  else
                    for (final chat in items)
                      ListTile(
                        title: Text(
                          chat.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(chat.project),
                        trailing: const Icon(Icons.unarchive_outlined),
                        enabled:
                            !w.projectBusy &&
                            !w.busy &&
                            SessionAction.archive.allowed(chat),
                        onTap: () async {
                          final changed = await sessionMenu(ctx, w, chat);
                          if (changed && ctx.mounted && current()) {
                            update(() {
                              listing = read();
                            });
                          }
                        },
                      ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}
