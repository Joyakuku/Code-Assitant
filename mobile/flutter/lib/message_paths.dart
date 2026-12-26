import 'reply_layout.dart';
import 'reply_badge.dart';
import 'reference_inline.dart';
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
    final reader = widget.reading;
    if (reader != null &&
        (!reader.current ||
            reader.w.suspended ||
            reader.w.pickerPaused ||
            reader.w.removingComputer)) {
      return;
    }
    final file = links?.lookup(href);
    if (file != null) {
      openReplyFile(context, widget.reading!, file, body: widget.pages?[file]);
      return;
    }
    final path = displayReference(href);
    if (paths.contains(path)) show(path);
  }

  void show(String path) {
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
      builder: (_) => _PathSheet(w, path, valid, verify, stored != null),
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
    final layout = preview ?? online?.display(row) ?? ReplyLayout.none;
    Widget body = widget.stored != null
        ? widget.child
        : ReplyMedia(
            reading: preview == null ? r : null,
            layout: layout,
            links: online,
            pages: widget.pages,
            child: widget.child,
          );
    if (widget.stored == null && (paths.isNotEmpty || preview != null)) {
      var requested = false;
      body = InlineReferenceFrame((icon) {
        if (requested) return;
        requested = true;
        final id = (str(row['key']), str(row['version']), false, -1);
        final scale = MediaQuery.textScalerOf(context).scale(14);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!icon.mounted ||
              !mounted ||
              row['key'] != id.$1 ||
              row['version'] != id.$2) {
            return;
          }
          final box = icon.findRenderObject();
          if (box is RenderBox && box.attached && box.hasSize) {
            ReferencePainted(id, box, scale).dispatch(icon);
          }
        });
      }, child: body);
    }
    // Inline text owns all document links. Keep original media controls
    // only for image attachments which have independent preview actions.
    if (!layout.buttons.any((label) => label.image)) return body;
    final user = row['role'] == 'user';
    final align = user ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    final controls = Column(
      crossAxisAlignment: align,
      children: [
        for (final (i, label) in layout.buttons.indexed)
          if (label.image)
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
                      openReplyFile(
                        context,
                        r,
                        file,
                        body: widget.pages?[file],
                      );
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
  const _PathSheet(this.w, this.path, this.valid, this.verify, this.offline);
  final Workbench w;
  final String path;
  final bool Function() valid;
  final Future<bool> Function() verify;
  final bool offline;
  @override
  State<_PathSheet> createState() => _PathSheetState();
}

class _PathSheetState extends State<_PathSheet> with WidgetsBindingObserver {
  bool expired = false, busy = false;
  bool copied = false;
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
  Future<void> copy() async {
    if (busy || !current) return;
    setState(() {
      busy = true;
      copied = false;
      error = null;
    });
    try {
      if (!await widget.verify() || !current) {
        expired = true;
        return;
      }
      try {
        await Clipboard.setData(ClipboardData(text: widget.path));
        copied = true;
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
            : ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                children: [
                  Text('引用路径', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Text(
                    widget.offline
                        ? '离线副本仅保留路径，无法从这里预览文件。'
                        : '当前消息没有对应的文件授权，仅显示原文路径。',
                  ),
                  if (error != null) Text(error!),
                  const SizedBox(height: 10),
                  const Divider(),
                  Text(
                    widget.path,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: busy ? null : copy,
                      icon: Icon(
                        copied ? Icons.check_rounded : Icons.copy_rounded,
                        size: 18,
                      ),
                      label: Text(copied ? '已复制路径' : '复制路径'),
                    ),
                  ),
                ],
              ),
      ),
    ),
  );
}
