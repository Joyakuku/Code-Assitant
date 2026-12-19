import 'reply_layout.dart';
import 'reply_badge.dart';
export 'reply_layout.dart' show messagePaths;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'answer_controls.dart';
import 'body_reader.dart';
import 'offline.dart';
import 'reading.dart';
import 'reply_files.dart';
import 'reply_thumbnail.dart';
import 'transport.dart';
import 'workbench.dart';

class MessagePaths extends StatefulWidget {
  const MessagePaths.online(
    Reading source,
    this.text,
    this.child, {
    this.pages,
    this.preview,
    super.key,
  }) : reading = source,
       stored = null,
       local = null;
  const MessagePaths.local(
    this.local,
    this.text,
    this.child,
    this.preview, {
    super.key,
  }) : reading = null,
       stored = null,
       pages = null;
  final Json? local;
  final ReplyLayout? preview;
  const MessagePaths.offline(
    OfflineOrigin origin,
    this.text,
    this.child, {
    super.key,
  }) : stored = origin,
       reading = null,
       pages = null,
       local = null,
       preview = null;

  final OfflineOrigin? stored;
  final Reading? reading;
  final Map<ReplyFile, Json>? pages;
  final String text;
  final Widget child;
  static void open(BuildContext context, String href) {
    if (context.mounted) {
      context.findAncestorStateOfType<_PathsState>()?.open(href);
    }
  }

  @override
  State<MessagePaths> createState() => _PathsState();
}

typedef OfflineOrigin = ({
  Workbench w,
  int ticket,
  OfflineShelf shelf,
  OfflineEntry entry,
  Json row,
});

class _PathsState extends State<MessagePaths> {
  ReplyLinks? links;
  Set<String> paths = const {};
  Json get row => widget.local ?? widget.reading?.root ?? widget.stored!.row;
  void open(String href) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (widget.preview != null || widget.local != null) return;
    final file = links?.lookup(href);
    if (file != null) {
      openReplyFile(context, widget.reading!, file, body: widget.pages?[file]);
      return;
    }
    final path = displayReference(href);
    if (paths.contains(path)) show([path]);
  }

  void show(List<String> values) {
    if (!mounted ||
        widget.local != null ||
        widget.preview != null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final source = widget.reading, stored = widget.stored;
    final w = source?.w ?? stored!.w;
    final original = row;
    final key = original['key'],
        version = original['version'],
        role = original['role'];
    final text = widget.text;
    bool valid() {
      if (!mounted ||
          widget.text != text ||
          !identical(row, original) ||
          row['key'] != key ||
          row['version'] != version ||
          row['role'] != role ||
          w.suspended ||
          w.pickerPaused ||
          w.removingComputer) {
        return false;
      }
      if (stored != null) {
        return stored.ticket == w.connection &&
            (stored.shelf.retained
                ? stored.shelf.unlocked
                : w.computers.contains(stored.shelf.host));
      }
      final live = source!.liveSnapshot;
      return source.current &&
          source.messages.contains(original) &&
          live?.meta['readable'] != false &&
          live?.access['readable'] != false &&
          live?.wire['readable'] != false &&
          live?.wire['sourceVersion'] ==
              source.snapshot.wire['sourceVersion'] &&
          (row['text'] == text ||
              source.bodies.lookup(source.snapshot, row)?.text == text);
    }

    Future<bool> verify() async {
      if (!valid()) return false;
      if (stored == null) return true;
      final saved = await stored.shelf.read(stored.entry);
      final match = saved.messages.where((m) => m['key'] == key).singleOrNull;
      return valid() &&
          match != null &&
          match['version'] == version &&
          match['role'] == role &&
          match['text'] == text;
    }

    if (!valid()) return;
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _PathSheet(w, values, valid, verify, stored != null),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.reading;
    final preview = widget.preview;
    paths = preview == null ? rowPaths(row, widget.text) : const {};
    final online = links = r == null || preview != null
        ? null
        : ReplyLinks(r.replyFiles, row, widget.text, widget.pages);
    final missing = online?.missing ?? paths.toList();
    final layout =
        preview ?? online?.display(row) ?? ReplyLayout([], missing.length, {});
    final body = widget.stored != null
        ? widget.child
        : ReplyMedia(
            reading: preview == null ? r : null,
            layout: layout,
            links: online,
            pages: widget.pages,
            child: widget.child,
          );
    final count = layout.missing;
    final user = row['role'] == 'user';
    final align = user ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    final controls = Column(
      crossAxisAlignment: align,
      children: [
        if (count > 0)
          TextButton.icon(
            style: TextButton.styleFrom(
              disabledForegroundColor: Theme.of(context).colorScheme.primary,
            ),
            onPressed: preview != null ? null : () => show(missing),
            icon: const Icon(Icons.link_rounded, size: 19),
            label: Text(count == 1 ? '查看引用路径' : '查看 $count 条引用路径'),
          ),
        for (final (i, label) in layout.buttons.indexed)
          ReplyBadge(
            row,
            i,
            label,
            key: ValueKey(('reply', i)),
            onTap: online == null || r == null
                ? null
                : () {
                    if (!mounted ||
                        !identical(online, links) ||
                        !r.current ||
                        r.w.suspended ||
                        r.w.pickerPaused ||
                        ModalRoute.of(context)?.isCurrent != true) {
                      return;
                    }
                    final file = online.buttons[i];
                    openReplyFile(context, r, file, body: widget.pages?[file]);
                  },
          ),
      ],
    );
    return Column(
      crossAxisAlignment: align,
      children: [
        body,
        if (MediaQuery.disableAnimationsOf(context))
          controls
        else
          AnimatedSize(
            alignment: user ? Alignment.topRight : Alignment.topLeft,
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            child: controls,
          ),
      ],
    );
  }
}

class _PathSheet extends StatefulWidget {
  const _PathSheet(this.w, this.paths, this.valid, this.verify, this.offline);
  final Workbench w;
  final List<String> paths;
  final bool Function() valid;
  final Future<bool> Function() verify;
  final bool offline;
  @override
  State<_PathSheet> createState() => _PathSheetState();
}

class _PathSheetState extends State<_PathSheet> with WidgetsBindingObserver {
  bool expired = false, busy = false;
  String? copied;
  String? error;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted) {
      setState(() => expired = true);
    }
  }

  bool get current =>
      mounted &&
      !expired &&
      ModalRoute.of(context)?.isCurrent == true &&
      widget.valid();
  Future<void> copy(String path) async {
    if (busy || !current) return;
    setState(() {
      busy = true;
      copied = error = null;
    });
    try {
      if (!await widget.verify() || !current) {
        expired = true;
        return;
      }
      try {
        await Clipboard.setData(ClipboardData(text: path));
        copied = path;
      } catch (_) {
        error = '无法访问剪贴板';
      }
    } catch (_) {
      expired = true;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.w,
    builder: (context, _) => SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .7,
        ),
        child: expired || !widget.valid()
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Text('原消息已失效，请返回重新查看。'),
              )
            : ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                itemCount: widget.paths.length + 1,
                itemBuilder: (context, i) {
                  if (i == 0) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '引用路径',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          widget.offline
                              ? '离线副本仅保留路径，无法从这里预览文件。'
                              : '当前消息没有对应的文件授权，仅显示原文路径。',
                        ),
                        if (error != null) Text(error!),
                        const SizedBox(height: 10),
                      ],
                    );
                  }
                  final path = widget.paths[i - 1];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Divider(),
                      Text(
                        path,
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(fontFamily: 'monospace'),
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: busy ? null : () => copy(path),
                          icon: Icon(
                            copied == path
                                ? Icons.check_rounded
                                : Icons.copy_rounded,
                            size: 18,
                          ),
                          label: Text(copied == path ? '已复制路径' : '复制路径'),
                        ),
                      ),
                    ],
                  );
                },
              ),
      ),
    ),
  );
}
