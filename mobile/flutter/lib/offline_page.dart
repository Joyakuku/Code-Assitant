import 'session_window.dart' show showSessionWindow;
import 'search_controls.dart';
import 'search_mark.dart';
import 'message_paths.dart';
import 'reply_files.dart' show prepareReferences;
import 'message_header.dart';
import 'context_compaction.dart';
import 'reading.dart' show isContextCompaction, isReasoning;
import 'package:flutter/material.dart';
import 'app_theme.dart';
import 'activity_sections.dart';
import 'activity_copy.dart' show ActivityPart;
import 'agent_notice.dart';
import 'quote_selection.dart';
import 'conversation.dart' show markdown, copyButton, sourceMessage;
import 'dialogs.dart';
import 'draft_usage.dart';
import 'offline_selection.dart';
import 'offline.dart';
import 'offline_file_page.dart';
import 'offline_draft.dart';
import 'offline_capture.dart';
import 'offline_batch_page.dart';
import 'preferences.dart';
import 'reading_position.dart';
import 'message_search.dart';
import 'transport.dart';
import 'workbench.dart';

Future<void> saveOffline(
  BuildContext context,
  Workbench w, {
  bool prepareFiles = false,
}) async {
  if (!w.archiveAvailable || w.view == null || w.messages.isEmpty) return;
  final capture = OfflineCapture(w);
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _SaveDialog(capture, prepareFiles),
  );
}

class _SaveDialog extends StatefulWidget {
  const _SaveDialog(this.capture, this.prepareFiles);
  final bool prepareFiles;
  final OfflineCapture capture;
  @override
  State<_SaveDialog> createState() => _SaveDialogState();
}

class _SaveDialogState extends State<_SaveDialog> {
  bool loading = false, restart = false, processes = false;
  late bool attachments = widget.prepareFiles;
  String? result;
  int count = 0;
  Future<void> save(bool history) async {
    setState(() {
      loading = true;
      count = widget.capture.initial.length;
    });
    String text;
    try {
      final total = await widget.capture.capture(
        history: history,
        attachments: attachments,
        processes: processes,
        restart: restart,
        progress: (n) {
          if (mounted) setState(() => count = n);
        },
      );
      text = '已在本机加密保存 $total 条记录。';
      if (processes) text += '已保存 ${widget.capture.stepCount} 条执行详情。';
      if (attachments) {
        text += '已保存 ${widget.capture.savedFiles} 个附件。未匹配或超限的附件仅保留名称。';
      }
    } catch (e) {
      text = e is StateError ? e.message : '保存未确认，请检查本机存储后查看离线记录。';
    }
    if (mounted) {
      setState(() {
        result = text;
        loading = false;
      });
    }
  }

  @override
  void dispose() {
    widget.capture.cancelled = true;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !loading,
    child: AlertDialog(
      title: const Text('保存离线记录'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.capture.s.chat.title,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          if (loading) ...[
            const LinearProgressIndicator(),
            Text(
              widget.capture.status.isEmpty
                  ? '已读取 $count 条记录…'
                  : widget.capture.status,
            ),
          ] else if (result != null)
            Text(result!)
          else ...[
            const Text(
              '将替换本机副本，包含消息、执行摘要和附件名称。正文最多 16 MiB。选择「包含更早消息」还会尝试补全长正文。',
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('同时保存执行详情'),
              subtitle: const Text('可能包含命令、输出和思考摘要。未勾选时仅保留摘要。'),
              value: processes,
              onChanged: (v) => setState(() => processes = v == true),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('同时保存附件'),
              subtitle: Text(
                attachments
                    ? '单个最多 20 MiB，合计 100 MiB。中断后再次勾选可续传。'
                    : '未勾选时会移除旧副本的附件内容。',
              ),
              value: attachments,
              onChanged: (v) => setState(() {
                attachments = v == true;
                restart = false;
              }),
            ),
            if (attachments)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('重新准备附件'),
                subtitle: const Text('仅在已核对上次结果后使用，将重新申请清单。'),
                value: restart,
                onChanged: (v) => setState(() => restart = v == true),
              ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: loading && widget.capture.committing
              ? null
              : () {
                  if (loading && widget.capture.committing) return;
                  widget.capture.cancelled = true;
                  Navigator.pop(context);
                },
          child: Text(
            result != null
                ? '完成'
                : loading
                ? '停止读取'
                : '取消',
          ),
        ),
        if (result == null && !loading) ...[
          TextButton(onPressed: () => save(false), child: const Text('仅已加载内容')),
          FilledButton(
            onPressed: () => save(true),
            child: const Text('包含更早消息'),
          ),
        ],
      ],
    ),
  );
}

enum OfflineSection { records, cleanup, previous }

Future<void> offlinePage(
  BuildContext context,
  Workbench w,
  String host, {
  OfflineSection section = OfflineSection.records,
  VoidCallback? localCleanup,
}) async {
  final ticket = w.connection;
  final scope = w.connected ? w.scope : null;
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => OfflinePage(
        w,
        host,
        scope,
        ticket,
        section: section,
        localCleanup: localCleanup,
      ),
    ),
  );
}

class OfflinePage extends StatefulWidget {
  const OfflinePage(
    this.w,
    this.host,
    this.scope,
    this.ticket, {
    this.retained,
    this.section = OfflineSection.records,
    this.localCleanup,
    super.key,
  });
  final Workbench w;
  final String host;
  final String? scope;
  final OfflineShelf? retained;
  final OfflineSection section;
  final VoidCallback? localCleanup;
  final int ticket;
  @override
  State<OfflinePage> createState() => _OfflinePageState();
}

class _OfflinePageState extends State<OfflinePage> with WidgetsBindingObserver {
  int visit = 0;
  bool hidden = false;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    hidden = state != AppLifecycleState.resumed;
    if (hidden) visit++;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool get local =>
      current &&
      widget.scope == null &&
      !widget.w.connected &&
      widget.w.phase.isEmpty &&
      !widget.w.removingComputer &&
      !hidden;

  Future<void> restoreIndex(BuildContext context) async {
    final selected = shelf;
    if (!local || loading || selected == null || incomplete) return;
    final token = visit;
    bool live() =>
        local &&
        visit == token &&
        shelf == selected &&
        context.mounted &&
        ModalRoute.of(context)?.isCurrent == true;
    if (!await confirm(
          context,
          '查找旧版草稿？',
          '将检查此账号所有离线副本对应的本机草稿和待发内容，补齐目录中缺少的记录。不会修改原稿或发送消息。没有离线副本的旧草稿需联网后打开原会话。',
          '开始查找',
        ) ||
        !live() ||
        loading) {
      return;
    }
    setState(() => loading = true);
    String message;
    try {
      final result = await selected.restoreDraftIndex(disconnected: live);
      message = '已检查 ${result.scanned} 份副本，找回 ${result.restored} 个会话的草稿或待发记录';
      if (result.skipped > 0) message += '，跳过 ${result.skipped} 份无法核验的副本';
    } catch (_) {
      message = '查找中断，请刷新目录后重试。原稿未修改。';
    }
    if (!current) return;
    if (context.mounted && live()) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
    await load();
  }

  Future<void> cleanAccount(BuildContext context) async {
    final selected = shelf;
    if (!local || loading || selected == null || incomplete) return;
    final token = visit;
    bool live() =>
        local &&
        visit == token &&
        shelf == selected &&
        context.mounted &&
        ModalRoute.of(context)?.isCurrent == true;
    setState(() => loading = true);
    String message = '';
    try {
      final summary = await selected.prepareCleanup(disconnected: live);
      if (!context.mounted || !live()) return;
      setState(() => loading = false);
      final agreed = await confirm(
        context,
        '清除这个账号的离线内容？',
        '${summary.host} · 账号 ${summary.account}\n\n'
            '此目录全部主会话，含未匹配搜索的内容。将删除 ${summary.copies} 份副本及随附文件、'
            '${summary.drafts} 份草稿、${summary.edits} 份暂存和 ${summary.messages} 条本机待发。\n\n'
            '操作无法撤销。其他账号、侧聊、独立下载、电脑上的对话和登录信息都会保留。',
        '清除离线内容',
      );
      if (!agreed || !live()) return;
      setState(() => loading = true);
      await selected.clearAccount(summary, disconnected: live);
      message = '已清除此账号目录内的离线内容';
    } on OfflineCleanupBlocked catch (e) {
      message = e.message;
    } catch (_) {
      message = '清理未确认，可能已有部分内容移除。请重新核对目录。';
    } finally {
      if (current) {
        if (context.mounted && message.isNotEmpty && live()) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(message)));
        }
        await load();
      }
    }
  }

  bool loading = true;
  DisplayPreferences reading = DisplayPreferences.fallback;
  OfflineShelf? shelf;
  StagedStorage? staging;
  PreviewUsage? previews;
  String filter = '', error = '';
  // Authenticated headers include account, binding and a random revision.
  // Keep no message text and never reuse a position across replacements.
  final bookmarks = <String, ReadingPosition>{};
  List<OfflineEntry> entries = [];
  bool incomplete = false, locked = false;
  bool get current =>
      mounted &&
      widget.ticket == widget.w.connection &&
      (widget.retained?.unlocked ?? widget.w.computers.contains(widget.host));
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      incomplete = false;
      error = '';
    });
    try {
      final target =
          widget.retained ??
          await widget.w.library.shelf(widget.host, scope: widget.scope);
      final directory = await target?.directory();
      final list = directory?.entries ?? <OfflineEntry>[];
      StagedStorage? space;
      PreviewUsage? usage;
      if (target != null) {
        try {
          usage = await target.previewUsage();
        } catch (_) {
          // Image previews can be discarded independently of saved copies.
        }
        try {
          space = await target.staging();
        } catch (_) {
          // A failed size estimate must not block reading local conversations.
        }
      }
      final style =
          widget.scope != null &&
              widget.w.scope == widget.scope &&
              widget.w.connected
          ? widget.w.preferences
          : await target?.readingPreferences(list);
      if (!current) return;
      reading = style ?? DisplayPreferences.fallback;
      previews = usage;
      staging = space;
      shelf = target;
      locked = false;
      final live = list
          .where((e) => !e.damaged && !e.draftOnly)
          .map((e) => e.header)
          .toSet();
      bookmarks.removeWhere((header, _) => !live.contains(header));
      entries = list;
      incomplete = directory?.incomplete ?? false;
    } catch (failure) {
      reading = DisplayPreferences.fallback;
      previews = null;
      staging = null;
      shelf = null;
      bookmarks.clear();
      locked = failure is OfflineAccessDenied;
      error = failure is OfflineAccessDenied ? failure.message : '无法读取本机记录，请重试';
      entries = [];
    }
    if (current) setState(() => loading = false);
  }

  Future<void> open(OfflineEntry entry) async {
    if (loading || !current || entry.damaged) return;
    setState(() => loading = true);
    try {
      if (entry.draftOnly) {
        await Navigator.push(
          context,
          readingRoute<void>(
            reading,
            OfflineDraftPage(
              shelf!,
              entry,
              widget.w,
              widget.ticket,
              fontSize: reading.fontSize,
            ),
          ),
        );
        if (current) await load();
        return;
      }
      final saved = await shelf!.read(entry);
      if (!current) return;
      // Prepare only long messages with destinations, before their first
      // layout. No archive or file descriptors cross the isolate boundary.
      for (final row in saved.messages) {
        final text = str(row['text']);
        if (text.length < 32768 ||
            !['user', 'assistant'].contains(row['role'])) {
          continue;
        }
        await prepareReferences(row, text);
        if (!current) return;
      }
      final ticket = widget.ticket, w = widget.w;
      if (!mounted) return;
      await Navigator.push(
        context,
        readingRoute<void>(
          reading,
          _OfflineReader(
            saved,
            w,
            ticket,
            shelf!,
            reading,
            bookmarks[entry.header],
            (mark) {
              if (!current) return;
              if (mark == null) {
                bookmarks.remove(entry.header);
              } else {
                bookmarks[entry.header] = mark;
              }
            },
          ),
        ),
      );
      if (current) await load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('记录已变化或无法核验，请刷新')));
      }
    } finally {
      if (current) setState(() => loading = false);
    }
  }

  Future<void> clearImages(BuildContext context, PreviewUsage usage) async {
    final target = shelf;
    if (!current || target == null || loading) return;
    if (!await confirm(
          context,
          '清除图片缓存？',
          '将移除这台电脑的 ${usage.count} 张预览图（${sizeLabel(usage.bytes)}）。下次查看需重新下载。离线副本、附件、草稿和下载进度都会保留。',
          '清除缓存',
        ) ||
        !current ||
        loading ||
        !identical(previews, usage)) {
      return;
    }
    setState(() => loading = true);
    try {
      widget.w.previews.clear();
      await target.discardPreviews(usage);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('图片缓存已变化或无法清理，正在重新统计')));
      }
    }
    if (current) await load();
  }

  Future<void> discard(BuildContext context, StagedStorage snapshot) async {
    final target = shelf;
    if (!current || target == null || loading || widget.w.projectBusy) return;
    if (!await confirm(
          context,
          '清除未完成的下载？',
          '将删除 ${snapshot.count} 份本机进度（${sizeLabel(snapshot.bytes)}），下次需重新下载。已保存的离线副本、草稿和电脑上的文件都会保留。',
          '清除进度',
        ) ||
        !current ||
        loading ||
        widget.w.projectBusy ||
        !identical(snapshot, staging)) {
      return;
    }
    setState(() => loading = true);
    try {
      await target.discardStaging(snapshot);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('进度已变化或无法清理，正在重新统计')));
      }
    }
    if (current) await load();
  }

  Future<void> clean(BuildContext context, int days) async {
    final selection = olderThan(entries, Duration(days: days), DateTime.now());
    if (selection.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('没有符合条件的副本')));
      return;
    }
    await remove(context, selection, days: days);
  }

  Future<void> remove(
    BuildContext context,
    List<OfflineEntry> selected, {
    int? days,
  }) async {
    if (!current || loading || selected.isEmpty) return;
    final range = days == null ? '当前身份的全部' : '在 $days 天前保存的';
    final ok = await confirm(
      context,
      '删除本机副本？',
      '即将移除${selected.length == 1 ? '「${selected.single.title}」' : '这台电脑$range ${selected.length} 份离线记录'}。电脑上的对话、本机草稿和待核对回执都会保留。',
      '删除副本',
    );
    if (!ok || !current) return;
    setState(() => loading = true);
    try {
      await shelf!.remove(selected);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('清理未确认，正在重新读取')));
      }
    }
    if (current) await load();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.w,
    builder: (context, _) {
      if (!current) return _expired();
      return ReadingTheme(reading, Builder(builder: directory));
    },
  );

  Future<void> byAge(BuildContext context) async {
    final token = visit, source = entries;
    final choice = await showModalBottomSheet<int>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(title: Text('按保存时间清理')),
              for (final age in [7, 30, 90])
                ListTile(
                  title: Text('清理 $age 天前的副本'),
                  onTap: () => Navigator.pop(context, age),
                ),
            ],
          ),
        ),
      ),
    );
    if (choice != null &&
        context.mounted &&
        token == visit &&
        identical(source, entries) &&
        current &&
        !hidden &&
        !loading) {
      await clean(context, choice);
    }
  }

  Widget _storageSection(
    BuildContext context,
    List<OfflineEntry> copies,
    bool canClearAccount,
  ) {
    final archive = widget.section == OfflineSection.previous;
    final ready = !loading && !locked && !hidden && error.isEmpty && current;
    final images = previews, downloads = staging;
    Widget item(String label, String detail, VoidCallback? onTap) => ListTile(
      leading: const Icon(Icons.delete_outline),
      title: Text(label),
      subtitle: Text(detail),
      trailing: const Icon(Icons.chevron_right),
      enabled: onTap != null && ready,
      onTap: ready ? onTap : null,
    );
    return Scaffold(
      appBar: AppBar(title: Text(archive ? '查找旧版草稿' : '清理本机数据')),
      body: SafeArea(
        child: ListView(
          children: [
            if (loading) const LinearProgressIndicator(),
            if (error.isNotEmpty) ...[
              ListTile(title: Text(error)),
              if (!locked)
                TextButton(
                  onPressed: loading ? null : load,
                  child: const Text('重新读取'),
                ),
            ] else if (archive) ...[
              const ListTile(title: Text('仅核对原账号的本机副本，找回未列出的草稿和待发。不会发送或覆盖消息。')),
              if (incomplete) const ListTile(title: Text('本机目录不完整，请返回离线记录刷新。')),
              if (!loading && copies.isEmpty)
                const ListTile(title: Text('没有可核对的离线副本')),
              TextButton(
                onPressed: ready && local && copies.isNotEmpty && !incomplete
                    ? () => restoreIndex(context)
                    : null,
                child: const Text('开始查找'),
              ),
            ] else ...[
              item(
                '清除图片缓存',
                images == null ? '暂时无法统计' : sizeLabel(images.bytes),
                images == null || images.count == 0
                    ? null
                    : () => clearImages(context, images),
              ),
              item(
                '清除未完成的下载',
                downloads == null ? '暂时无法统计' : sizeLabel(downloads.bytes),
                downloads == null ||
                        downloads.count == 0 ||
                        widget.w.projectBusy
                    ? null
                    : () => discard(context, downloads),
              ),
              item(
                '按保存时间清理',
                '选择日期范围',
                copies.isEmpty ? null : () => byAge(context),
              ),
              item(
                '清除此账号的离线内容',
                widget.scope == null
                    ? (incomplete
                          ? '本机目录不完整，请先核对。'
                          : '${copies.length} 份副本及本机草稿和待发')
                    : '需要先断开当前电脑，清理前将核对范围。',
                canClearAccount
                    ? () => cleanAccount(context)
                    : widget.localCleanup,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget directory(BuildContext context) {
    final list = entries
        .where(
          (e) => '${e.title} ${e.project} ${e.application}'
              .toLowerCase()
              .contains(filter),
        )
        .toList();
    final copies = entries.where((e) => !e.draftOnly).toList();
    final notes = entries.where((e) => e.draftBits != 0).length;
    final canClearAccount =
        widget.scope == null &&
        !widget.w.connected &&
        widget.w.io is DraftDirectoryPort &&
        entries.isNotEmpty &&
        !incomplete &&
        shelf != null;
    if (widget.section != OfflineSection.records) {
      return _storageSection(context, copies, canClearAccount);
    }
    final bytes = copies.fold<int>(0, (n, e) => n + e.size);
    return Scaffold(
      appBar: AppBar(
        title: const Text('离线记录'),
        actions: [
          IconButton(
            tooltip: '刷新记录',
            onPressed: loading ? null : load,
            icon: const Icon(Icons.refresh),
          ),
          if (!locked)
            PopupMenuButton<int>(
              enabled: !loading && (copies.isNotEmpty || canClearAccount),
              tooltip: '按保存时间清理',
              icon: const Icon(Icons.history_outlined),
              onSelected: (days) => switch (days) {
                -2 => restoreIndex(context),
                -1 => cleanAccount(context),
                _ => clean(context, days),
              },
              itemBuilder: (_) => [
                if (canClearAccount && copies.isNotEmpty) ...[
                  const PopupMenuItem(value: -2, child: Text('查找旧版草稿')),
                  const PopupMenuDivider(),
                ],
                if (copies.isNotEmpty)
                  for (final days in [7, 30, 90])
                    PopupMenuItem(value: days, child: Text('清理 $days 天前的副本')),
                if (canClearAccount) ...[
                  if (copies.isNotEmpty) const PopupMenuDivider(),
                  PopupMenuItem(
                    value: -1,
                    child: Text(
                      '清除此账号的离线内容',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          if (!locked)
            IconButton(
              tooltip: '清空本机副本',
              onPressed: loading || copies.isEmpty
                  ? null
                  : () => remove(context, copies),
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
        ],
      ),
      body: SafeArea(
        child: ListView.builder(
          itemCount: 2 + list.length,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.lock_outline),
                    title: Text(widget.w.computerLabel(widget.host)),
                    subtitle: locked
                        ? const Text('离线记录已锁定，原内容仍保留在本机。')
                        : error.isNotEmpty || loading && shelf == null
                        ? null
                        : Text(
                            [
                              if (copies.isNotEmpty || notes == 0)
                                '${copies.length} 份 · ${sizeLabel(bytes)} · 本机加密副本',
                              if (notes > 0) '$notes 个会话有草稿或待发内容',
                            ].join('\n'),
                          ),
                  ),
                  if (error.isNotEmpty && !locked && !loading)
                    TextButton.icon(
                      onPressed: load,
                      icon: const Icon(Icons.refresh),
                      label: const Text('重新读取'),
                    ),
                  if (incomplete)
                    const ListTile(
                      leading: Icon(Icons.info_outline),
                      title: Text('部分草稿暂时无法列出，请刷新或联网后打开原会话。'),
                    ),
                  if (loading) const LinearProgressIndicator(),
                  if (!locked &&
                      widget.scope != null &&
                      widget.w.connected &&
                      widget.w.scope == widget.scope &&
                      widget.w.archiveAvailable &&
                      widget.w.entry != null &&
                      widget.w.chats.isNotEmpty)
                    ListTile(
                      leading: const Icon(Icons.playlist_add_rounded),
                      title: const Text('批量保存对话'),
                      subtitle: Text('从 ${widget.w.entry!.name} 已加载的目录选择'),
                      trailing: const Icon(Icons.chevron_right),
                      enabled: !loading,
                      onTap: () async {
                        final job = OfflineBatch(widget.w);
                        await Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => OfflineBatchPage(job),
                          ),
                        );
                        if (current) await load();
                      },
                    ),
                  if (!locked && shelf != null)
                    ListTile(
                      leading: const Icon(Icons.delete_outline),
                      title: const Text('清理本机数据'),
                      trailing: const Icon(Icons.chevron_right),
                      enabled: !loading,
                      onTap: loading
                          ? null
                          : () async {
                              await Navigator.push<void>(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => OfflinePage(
                                    widget.w,
                                    widget.host,
                                    widget.scope,
                                    widget.ticket,
                                    retained: widget.retained,
                                    section: OfflineSection.cleanup,
                                  ),
                                ),
                              );
                              if (current) await load();
                            },
                    ),
                  if (previews case final usage? when usage.count > 0)
                    ListTile(
                      leading: const Icon(Icons.image_outlined),
                      title: const Text('图片预览缓存'),
                      subtitle: Text(
                        '${usage.count} 张 · ${sizeLabel(usage.bytes)} · 仅在线复核后可用',
                      ),
                      trailing: IconButton(
                        tooltip: '清除图片缓存',
                        onPressed: loading
                            ? null
                            : () => clearImages(context, usage),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                  if (staging case final snapshot? when snapshot.count > 0)
                    ListTile(
                      leading: const Icon(Icons.downloading_outlined),
                      title: const Text('未完成的下载'),
                      subtitle: Text(
                        '${snapshot.count} 份 · ${sizeLabel(snapshot.bytes)} · 项目文件和未入库附件',
                      ),
                      trailing: IconButton(
                        tooltip: '清除下载进度',
                        onPressed: loading || widget.w.projectBusy
                            ? null
                            : () => discard(context, snapshot),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                  if (entries.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: TextField(
                        onChanged: (text) =>
                            setState(() => filter = text.trim().toLowerCase()),
                        decoration: const InputDecoration(
                          filled: true,
                          hintText: '搜索离线记录',
                          prefixIcon: Icon(Icons.search),
                          border: OutlineInputBorder(
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            }
            if (index == 1) {
              return Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  error.isNotEmpty
                      ? error
                      : entries.isEmpty
                      ? '点按对话标题，在工作区选择「保存离线记录」。'
                      : list.isEmpty
                      ? '没有匹配的记录'
                      : copies.isEmpty
                      ? '草稿和待发消息保存在本机，重连后不会自动发送。'
                      : widget.w.preferences.syncSaved
                      ? '前台空闲时尝试追加新消息。'
                      : '仅保留保存时的内容，不会自动更新。',
                ),
              );
            }
            final entry = list[index - 2];
            final date = DateTime.fromMillisecondsSinceEpoch(
              entry.updated,
            ).toString().substring(0, 16);
            final info = [
              entry.application,
              entry.project,
              if (!entry.draftOnly) '${entry.count} 条',
              if (entry.draftBits != 0) entry.draftLabel,
            ].join(' · ');
            final stamp = entry.draftOnly
                ? date
                : '$date · ${sizeLabel(entry.size)}';
            return ListTile(
              title: Text(
                entry.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(entry.damaged ? '无法核验，请重新保存' : '$info\n$stamp'),
              onTap: loading || entry.damaged ? null : () => open(entry),
              trailing: entry.draftOnly
                  ? Icon(
                      entry.hasMail
                          ? Icons.outbox_outlined
                          : Icons.edit_note_outlined,
                    )
                  : IconButton(
                      tooltip: '删除副本 · ${entry.title}',
                      onPressed: loading
                          ? null
                          : () => remove(context, [entry]),
                      icon: const Icon(Icons.delete_outline),
                    ),
            );
          },
        ),
      ),
    );
  }
}

Widget _expired() => Scaffold(
  appBar: AppBar(title: const Text('离线记录')),
  body: const Center(child: Text('电脑或登录身份已变化，请返回重新打开')),
);

class _OfflineReader extends StatefulWidget {
  const _OfflineReader(
    this.saved,
    this.w,
    this.ticket,
    this.shelf,
    this.reading,
    this.bookmark,
    this.remember,
  );
  final ReadingPosition? bookmark;
  final ValueChanged<ReadingPosition?> remember;
  final DisplayPreferences reading;
  final OfflineShelf shelf;
  final SavedChat saved;
  final Workbench w;
  final int ticket;
  @override
  State<_OfflineReader> createState() => _OfflineReaderState();
}

class _OfflineReaderState extends State<_OfflineReader>
    with WidgetsBindingObserver {
  int visit = 0;
  bool quoting = false;
  final reveal = SearchReveal();
  final viewport = GlobalKey();
  final keys = <Json, GlobalKey>{};
  late final ScrollController scroll;
  void remember() {
    if (!mounted ||
        !scroll.hasClients ||
        widget.w.connection != widget.ticket) {
      return;
    }
    final box = viewport.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    Json? first;
    double top = double.infinity;
    for (final entry in keys.entries) {
      final row = entry.value.currentContext?.findRenderObject();
      if (row is! RenderBox || !row.attached || !row.hasSize) continue;
      final y = row.localToGlobal(Offset.zero, ancestor: box).dy;
      if (y < top && y < box.size.height && y + row.size.height > 0) {
        first = entry.key;
        top = y;
      }
    }
    widget.remember(
      first == null || top > 0 ? null : ReadingPosition.at(first, -top),
    );
  }

  late final bool allowsQuotes =
      !widget.shelf.retained && widget.saved.entry.canQuote;
  bool get local =>
      mounted &&
      widget.w.connection == widget.ticket &&
      !widget.w.connected &&
      widget.w.phase.isEmpty &&
      !widget.w.removingComputer &&
      widget.w.computers.contains(widget.shelf.host);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final point = widget.bookmark;
    if (point != null) select(point);
    scroll = ScrollController(
      keepScrollOffset: false,
      initialScrollOffset: anchor == null ? 0 : point!.offset,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) visit++;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    scroll.dispose();
    super.dispose();
  }

  // The first layout can clamp a long final answer before the encrypted
  // draft has loaded. Correct it once, unless the user has already moved.
  bool initialLayout = true;
  void draftReady() {
    final point = widget.bookmark;
    if (!initialLayout || point == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !initialLayout ||
          navigation != 0 ||
          !local ||
          !scroll.hasClients ||
          ModalRoute.of(context)?.isCurrent != true ||
          anchor == null ||
          !point.matches(anchor!)) {
        return;
      }
      initialLayout = false;
      final pos = scroll.position;
      final correct = point.offset.clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      );
      if ((pos.pixels - correct).abs() >= 1) scroll.jumpTo(correct);
    });
  }

  final inlineDraft = GlobalKey<OfflineDraftState>();
  double draftHeight = 0;
  bool editingElsewhere = false;

  Future<bool> pauseDraft() async {
    if (editingElsewhere) return false;
    final editor = inlineDraft.currentState;
    if (editor != null && !await editor.releaseEditor()) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('本机草稿尚未暂存，请先核对正文。')));
      }
      return false;
    }
    if (!mounted ||
        editingElsewhere ||
        widget.ticket != widget.w.connection ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final box = inlineDraft.currentContext?.findRenderObject();
    draftHeight = box is RenderBox && box.attached && box.hasSize
        ? box.size.height
        : 0;
    setState(() => editingElsewhere = true);
    return true;
  }

  Future<void> openDraft() async {
    if (quoting || !await pauseDraft() || !mounted) return;
    try {
      await Navigator.push(
        context,
        readingRoute<void>(
          widget.reading,
          OfflineDraftPage(
            widget.shelf,
            widget.saved.entry,
            widget.w,
            widget.ticket,
            fontSize: widget.reading.fontSize,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => editingElsewhere = false);
    }
  }

  Future<void> quote(
    Json answer, {
    QuoteSlice? slice,
    Json? process,
    ActivityPart? part,
  }) async {
    if (!local || quoting || !allowsQuotes) return;
    final token = visit;
    final route = ModalRoute.of(context);
    bool live() => local && visit == token && route?.isCurrent == true;
    if (!await pauseDraft() || !mounted) return;
    setState(() => quoting = true);
    var message = '';
    try {
      final editor = await widget.shelf.beginEdit(
        widget.saved.entry,
        disconnected: live,
      );
      if (!mounted || !live()) return;
      if (editor.original.locked) {
        message = '有待核对的发送，暂时无法添加引用。';
        return;
      }
      if (editor.original.quotes.items.length >= 8) {
        message = '最多引用 8 段。请先在本机草稿中移除一段。';
        return;
      }
      if (process != null && part != null && slice != null) {
        await widget.shelf.quoteActivity(
          editor,
          process,
          answer,
          part,
          slice,
          disconnected: live,
        );
      } else {
        TextSelection? choice;
        if (slice == null) {
          choice = await Navigator.push(
            context,
            readingRoute<TextSelection>(
              widget.reading,
              OfflineSelection(
                str(answer['text']),
                widget.reading.fontSize,
                widget.w,
                widget.ticket,
              ),
            ),
          );
          if (choice == null || !live()) return;
        }
        await widget.shelf.quoteAnswer(
          editor,
          answer,
          selection: choice,
          slice: slice,
          disconnected: live,
        );
      }
      message = '已加入本机草稿';
    } catch (_) {
      message = '未能确认引用，请重新打开本机草稿核对。';
    } finally {
      if (mounted) {
        setState(() {
          quoting = false;
          editingElsewhere = false;
        });
      }
      if (mounted && live() && message.isNotEmpty) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  Json? anchor;
  ReadingPosition? searchHit;
  final expanded = <String>{};
  int navigation = 0;
  late final totalFiles = widget.saved.readerRows
      .expand((r) => rows(r['attachments']))
      .where((f) => f['digest'] != null)
      .length;
  late final List<Json> records = visibleAgentRows(
    widget.saved.messages,
    saved: true,
  );
  late List<Json> visible = records;
  final parents = Map<Json, Json>.identity();
  void project() {
    parents.clear();
    visible = [];
    for (final row in records) {
      visible.add(row);
      if (!expanded.contains(row['key'])) continue;
      for (final step in visibleAgentRows(rows(row['steps']), saved: true)) {
        parents[step] = row;
        visible.add(step);
      }
    }
  }

  void toggle(Json row) {
    setState(() {
      if (!expanded.add(row['key'])) {
        expanded.remove(row['key']);
        if (rows(row['steps']).contains(anchor)) {
          anchor = row;
          resetPosition();
        }
      }
      project();
    });
  }

  Json? origin;
  double originPixels = 0;
  Set<String> originExpanded = {};
  bool returnFromSearch() {
    reveal.cancel();
    setState(() {
      searchHit = null;
      anchor = origin;
      expanded
        ..clear()
        ..addAll(originExpanded);
      project();
      resetPosition(originPixels);
    });
    return true;
  }

  Future<void> search([String term = '']) async {
    final point = anchor;
    final offset = scroll.hasClients ? scroll.offset : 0.0;
    final groups = {...expanded};
    final hit = await Navigator.push<ReadingPosition>(
      context,
      readingRoute<ReadingPosition>(
        widget.reading,
        MessageSearch.offline(
          widget.w,
          widget.ticket,
          widget.saved,
          initialQuery: term,
        ),
      ),
    );
    if (!mounted || hit == null || widget.w.connection != widget.ticket) return;
    if (term.isEmpty) {
      origin = point;
      originPixels = offset;
      originExpanded = groups;
    }
    locate(hit);
  }

  void resetPosition([double offset = 0]) {
    final id = ++navigation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && navigation == id && scroll.hasClients) {
        final p = scroll.position;
        scroll.jumpTo(offset.clamp(p.minScrollExtent, p.maxScrollExtent));
      }
    });
  }

  bool select(ReadingPosition mark) {
    final target = widget.saved.readerRows.where(mark.matches).singleOrNull;
    if (target == null || savedAgentRowHidden(target)) return false;
    anchor = target;
    for (final row in records) {
      if (rows(row['steps']).contains(target)) {
        expanded.add(row['key']);
        project();
        break;
      }
    }
    return true;
  }

  void locate(ReadingPosition hit) {
    if (!mounted || widget.w.connection != widget.ticket || !select(hit)) {
      return;
    }
    setState(() {
      searchHit = hit;
      resetPosition();
    });
    final revision = visit;
    reveal.schedule(
      () =>
          mounted &&
          searchHit == hit &&
          revision == visit &&
          widget.w.connection == widget.ticket &&
          (!widget.shelf.retained || widget.shelf.unlocked),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.w,
    builder: (context, _) {
      if (widget.ticket != widget.w.connection) return _expired();
      final record = widget.saved.entry, rowsAll = widget.saved.readerRows;
      final w = widget.w;
      final target =
          w.connected &&
              !w.suspended &&
              !w.pickerPaused &&
              !w.recovering &&
              !widget.shelf.retained &&
              w.host == widget.shelf.host
          ? record.onlineTarget(w.scope)
          : null;
      final chat = target == null
          ? null
          : w.chats
                .where(
                  (chat) =>
                      chat.entry == w.entry &&
                      chat.key == target.key &&
                      chat.row['archived'] != true,
                )
                .singleOrNull;
      final ticket = w.generation;
      bool sameTarget() =>
          mounted &&
          target != null &&
          w.connected &&
          w.connection == widget.ticket &&
          w.generation == ticket &&
          !w.suspended &&
          !w.pickerPaused &&
          !w.recovering &&
          record.onlineTarget(w.scope) == target;
      final items = visible;
      keys.removeWhere((_, key) => key.currentContext == null);
      const center = ValueKey('offline-center');
      final start = anchor == null ? 0 : items.indexOf(anchor!);
      final size = widget.reading.fontSize.toDouble();
      Widget row(int index) {
        final item = items[index],
            text = str(item['text']),
            output = str(item['output']);
        if (isContextCompaction(item)) {
          return KeyedSubtree(
            key: keys.putIfAbsent(item, () => GlobalKey()),
            child: ContextCompaction(item, key: ValueKey(item['key'])),
          );
        }
        final steps = visibleAgentRows(rows(item['steps']), saved: true);
        final process = parents[item];
        final answer =
            item['role'] == 'assistant' &&
            process == null &&
            item['truncated'] != true &&
            text.trim().isNotEmpty &&
            widget.saved.messages.contains(item);
        Object? owner() =>
            !local ||
                quoting ||
                !allowsQuotes ||
                item['truncated'] == true ||
                !visible.contains(item) ||
                !answer && process == null
            ? null
            : (
                widget.ticket,
                widget.saved.entry,
                visit,
                process,
                item,
                item['version'],
              );
        final canQuote = allowsQuotes && local && answer;
        Widget withQuote(Widget child) => !canQuote
            ? child
            : QuoteRegion(
                source: text,
                owner: owner,
                whole: '引用完整答复',
                save: (slice) => quote(item, slice: slice),
                child: child,
              );
        final open = expanded.contains(item['key']);
        final label = switch (item['role']) {
          _ when isReasoning(item) => '思考摘要',
          'activity' when steps.isNotEmpty => '执行过程 · ${steps.length} 条',
          'activity' when item['kind'] == 'commandExecution' => '命令与输出',
          'assistant' when item['phase'] == 'commentary' => '进度',
          'user' => inputAuthor(item),
          'assistant' => '回复',
          _ => str(item['title']).isEmpty ? '执行记录' : str(item['title']),
        };
        return ColoredBox(
          key: keys.putIfAbsent(item, () => GlobalKey()),
          color: anchor == item
              ? Theme.of(context).colorScheme.surfaceContainerHigh
              : Colors.transparent,
          child: SearchMark.apply(
            searchHit,
            item,
            reveal: reveal,
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (item['role'] == 'user')
                    MessageHeader(item, showSender: false),
                  if (steps.isNotEmpty)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      onTap: () => toggle(item),
                      leading: const Icon(Icons.terminal_outlined),
                      title: Text(label),
                      subtitle: Text(
                        [
                          if (steps.any(
                            (r) => [
                              'pendingApproval',
                              'waitingForApproval',
                            ].contains(r['status']),
                          ))
                            '含审批记录',
                          open ? '收起执行详情' : '展开执行详情',
                        ].join(' · '),
                      ),
                      trailing: Icon(
                        open ? Icons.expand_less : Icons.expand_more,
                      ),
                    )
                  else
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (canQuote)
                          PopupMenuButton<VoidCallback>(
                            tooltip: '更多离线答复操作',
                            enabled: !quoting,
                            itemBuilder: (_) {
                              final before = owner();
                              void choose(bool whole) {
                                if (before == null || before != owner()) return;
                                quote(
                                  item,
                                  slice: whole ? QuoteSlice(text) : null,
                                );
                              }

                              return [
                                PopupMenuItem(
                                  value: () => choose(true),
                                  child: const Text('引用完整答复'),
                                ),
                                PopupMenuItem(
                                  value: () => choose(false),
                                  child: const Text('选择文字'),
                                ),
                              ];
                            },
                            onSelected: (invoke) => invoke(),
                          ),
                        if (text.isNotEmpty &&
                            item['role'] == 'assistant' &&
                            item['phase'] == 'final_answer' &&
                            !isReasoning(item) &&
                            item['truncated'] != true &&
                            widget.saved.messages.contains(item))
                          copyButton(context, text),
                      ],
                    ),
                  if (steps.isEmpty &&
                      ['failed', 'error', 'errored'].contains(item['status']))
                    Text(
                      '执行失败',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  if ([
                    'waitingForApproval',
                    'pendingApproval',
                  ].contains(item['status']))
                    const Text('审批记录 · 保存时状态'),
                  if (['user', 'assistant'].contains(item['role']) &&
                      text.isNotEmpty)
                    MessagePaths.offline(
                      (
                        w: widget.w,
                        ticket: widget.ticket,
                        shelf: widget.shelf,
                        entry: record,
                        row: item,
                      ),
                      text,
                      item['role'] == 'user'
                          ? Builder(
                              builder: (inner) =>
                                  sourceMessage(inner, item, text, size),
                            )
                          : withQuote(
                              Builder(
                                builder: (inner) => Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: markdown(
                                    inner,
                                    text,
                                    fontSize: size,
                                  ).toList(),
                                ),
                              ),
                            ),
                    )
                  else if (item['role'] == 'activity' &&
                      text.isNotEmpty &&
                      steps.isEmpty)
                    ActivitySections.offline(
                      record.id,
                      widget.reading,
                      item,
                      reveal: anchor == item,
                      localQuote:
                          !allowsQuotes ||
                              !local ||
                              process == null ||
                              item['truncated'] == true
                          ? null
                          : (part, field, child) => QuoteRegion(
                              source: field,
                              owner: owner,
                              whole: activityQuoteLabel(item, part),
                              save: (slice) => quote(
                                item,
                                process: process,
                                part: part,
                                slice: slice,
                              ),
                              child: child,
                            ),
                    )
                  else if (text.isNotEmpty)
                    SelectableText(
                      text,
                      style: TextStyle(fontSize: size, height: 1.55),
                    ),
                  if (output.isNotEmpty)
                    SelectableText(output, style: TextStyle(fontSize: size)),
                  for (final file in rows(item['attachments']))
                    if (file['digest'] == null)
                      Text('附件 · ${str(file['name'])}')
                    else
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          file['image'] == true
                              ? Icons.photo_outlined
                              : Icons.insert_drive_file_outlined,
                        ),
                        title: Text(str(file['name'])),
                        subtitle: Text(
                          '${file['thumb'] == true ? '缩略图' : '离线附件'} · ${sizeLabel(file['bytes'])}',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.push(
                          context,
                          readingRoute<void>(
                            widget.reading,
                            OfflineFilePage(
                              widget.shelf,
                              record,
                              file,
                              widget.w,
                              widget.ticket,
                              prepare:
                                  target != null &&
                                      target.binding == w.view?.binding &&
                                      w.archiveAvailable
                                  ? (context) {
                                      if (sameTarget() &&
                                          target.binding == w.view?.binding) {
                                        saveOffline(
                                          context,
                                          w,
                                          prepareFiles: true,
                                        );
                                      }
                                    }
                                  : null,
                              fontSize: widget.reading.fontSize,
                            ),
                          ),
                        ),
                      ),
                  if (item['truncated'] == true) const Text('仅有部分正文'),
                ],
              ),
            ),
          ),
        );
      }

      return Scaffold(
        bottomNavigationBar: searchHit is SearchCursor
            ? SafeArea(
                top: false,
                child: SearchControls(
                  searchHit,
                  messages: () =>
                      widget.w.connection == widget.ticket &&
                          (widget.shelf.retained
                              ? widget.shelf.unlocked
                              : widget.w.computers.contains(widget.shelf.host))
                      ? rowsAll
                      : null,
                  onMove: locate,
                  onSearch: search,
                  onReturn: returnFromSearch,
                  onClose: () => setState(() => searchHit = null),
                ),
              )
            : null,
        appBar: AppBar(
          title: Text(record.title),
          actions: [
            IconButton(
              tooltip: '本机草稿',
              icon: const Icon(Icons.edit_note_outlined),
              onPressed: editingElsewhere ? null : openDraft,
            ),
            IconButton(
              tooltip: '查找离线内容',
              onPressed: search,
              icon: const Icon(Icons.search),
            ),
            if (anchor != null)
              IconButton(
                tooltip: '回到副本开头',
                icon: const Icon(Icons.vertical_align_top),
                onPressed: () => setState(() {
                  anchor = null;
                  searchHit = null;
                  resetPosition();
                }),
              ),
          ],
        ),
        body: PopScope<void>(
          onPopInvokedWithResult: (popped, _) {
            if (popped) remember();
          },
          child: SafeArea(
            child: NotificationListener<ScrollNotification>(
              onNotification: (event) {
                if (event.depth == 0) {
                  if (event is ScrollStartNotification &&
                      event.dragDetails != null) {
                    initialLayout = false;
                    reveal.cancel();
                  } else if (event is ScrollEndNotification) {
                    keys.removeWhere((_, key) => key.currentContext == null);
                  }
                }
                return false;
              },
              child: SizedBox.expand(
                key: viewport,
                child: CustomScrollView(
                  controller: scroll,
                  key: ValueKey(navigation),
                  center: anchor == null ? null : center,
                  slivers: [
                    SliverToBoxAdapter(
                      child: Column(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.offline_pin_outlined),
                            title: const Text('本机副本 · 只读'),
                            subtitle: Text(
                              [
                                '${rowsAll.length} 条记录',
                                if (record.earlier) '仅保存已加载内容',
                                if (record.partial) '部分正文已截断',
                                if (totalFiles > 0)
                                  '$totalFiles 个离线附件'
                                else
                                  '附件仅含名称',
                              ].join(' · '),
                            ),
                          ),
                          if (target != null && chat != null ||
                              record.partial ||
                              record.earlier)
                            ListTile(
                              title: const Text('核对在线最近页'),
                              subtitle: chat == null
                                  ? const Text('请先连接原账号并载入原对话目录。')
                                  : const Text('在线只读快照 · 不替换本机副本'),
                              trailing: const Icon(Icons.chevron_right),
                              enabled: chat != null && target != null,
                              onTap: chat == null || target == null
                                  ? null
                                  : () {
                                      if (sameTarget() &&
                                          ModalRoute.of(context)?.isCurrent ==
                                              true) {
                                        showSessionWindow(
                                          context,
                                          w,
                                          chat,
                                          expectedBinding: target.binding,
                                        );
                                      }
                                    },
                            ),
                        ],
                      ),
                    ),
                    if (start > 0)
                      SliverList.builder(
                        itemCount: start,
                        itemBuilder: (_, i) => row(start - i - 1),
                      ),
                    SliverList.builder(
                      key: center,
                      itemCount: items.length - start,
                      itemBuilder: (_, i) => row(start + i),
                    ),
                    if (local)
                      SliverToBoxAdapter(
                        child: editingElsewhere
                            ? SizedBox(height: draftHeight)
                            : OfflineDraftPage(
                                widget.shelf,
                                record,
                                widget.w,
                                widget.ticket,
                                key: inlineDraft,
                                onReady: draftReady,
                                loadingHeight: draftHeight,
                                embedded: true,
                                fontSize: widget.reading.fontSize,
                              ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
