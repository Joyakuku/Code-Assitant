import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;

import 'answer_controls.dart';
import 'body_reader.dart';
import 'offline.dart';
import 'reading.dart';
import 'reply_files.dart';
import 'reply_thumbnail.dart';
import 'transport.dart';
import 'workbench.dart';

// Keep raw citation escapes until the attributes have been checked. This
// syntax is only used for display and never creates a file grant.
class _Citation extends md.InlineSyntax {
  _Citation() : super(r':codex-file-citation\{([^{}\r\n]{1,8192})\}');
  static final field = RegExp(
    r'(path|artifact_kind|purpose)="((?:[^"\\]|\\.)*)"(?=\s|$)',
  );
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final attrs = match[1]!.trim();
    final keys = <String>{};
    String? path;
    int offset = 0;
    while (offset < attrs.length) {
      final token = field.matchAsPrefix(attrs, offset);
      if (token == null || !keys.add(token[1]!)) return true;
      if (token[1] == 'path') {
        path = token[2]!.replaceAllMapped(RegExp(r'\\(["\\])'), (m) => m[1]!);
      }
      offset = token.end;
      while (offset < attrs.length && attrs[offset].trim().isEmpty) {
        offset++;
      }
    }
    if (path != null && path.trim() == path) {
      parser.addNode(md.Element.empty('citation')..attributes['path'] = path);
    }
    return true;
  }
}

/// Parse complete messages, excluding examples and destinations which the
/// Markdown renderer might otherwise silently repair or reinterpret.
Set<String> messagePaths(String text) {
  if (text.length > 262144 ||
      !(text.contains('](') ||
          text.contains(']:') ||
          text.contains(':codex-file-citation{'))) {
    return const {};
  }
  final result = <String>{};
  void visit(md.Node node) {
    if (node is! md.Element || node.tag == 'code' || node.tag == 'pre') return;
    final value = switch (node.tag) {
      'a' => node.attributes['href'],
      'img' => node.attributes['src'],
      'citation' => node.attributes['path'],
      _ => null,
    };
    if (value != null) {
      final path = displayReference(value);
      if (path.isNotEmpty) result.add(path);
    }
    node.children?.forEach(visit);
  }

  try {
    final doc = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
      inlineSyntaxes: [_Citation()],
    );
    final blocks = doc.parseLines(
      const LineSplitter().convert(
        text.replaceAll(RegExp(r'%(?![0-9a-fA-F]{2})'), '%00'),
      ),
    );
    final html = RegExp(r'<!--|</?[a-zA-Z][\w-]*(?:\s[^<>]*)?/?>');
    for (final block in blocks) {
      if (!html.hasMatch(block.textContent)) visit(block);
    }
  } catch (_) {
    return const {};
  }
  return result;
}

class MessagePaths extends StatefulWidget {
  const MessagePaths.online(
    Reading source,
    this.text,
    this.child, {
    this.pages,
    super.key,
  }) : reading = source,
       stored = null;
  const MessagePaths.offline(
    OfflineOrigin origin,
    this.text,
    this.child, {
    super.key,
  }) : stored = origin,
       reading = null,
       pages = null;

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
  String? parsed;
  Set<String> paths = const {};
  Json get row => widget.reading?.root ?? widget.stored!.row;
  ReplyFile? grant(String href) {
    final pages = widget.pages;
    return pages == null || pages.isEmpty
        ? widget.reading?.replyFiles.lookup(row, href)
        : pageReference(pages.keys, href);
  }

  void open(String href) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final file = grant(href);
    if (file != null) {
      openReplyFile(context, widget.reading!, file, body: widget.pages?[file]);
      return;
    }
    final path = displayReference(href);
    if (paths.contains(path)) show([path]);
  }

  void show(List<String> values) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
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
    final body = r == null
        ? widget.child
        : ReplyMedia(reading: r, pages: widget.pages, child: widget.child);
    if (!['user', 'assistant'].contains(row['role']) ||
        row['interaction'] == 'response') {
      paths = const {};
      parsed = null;
      return body;
    }
    if (parsed != widget.text) {
      parsed = widget.text;
      paths = messagePaths(widget.text);
    }
    final missing = paths
        .where((p) => grant(Uri.encodeFull(p)) == null)
        .toList();
    return Column(
      crossAxisAlignment: row['role'] == 'user'
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        body,
        if (missing.isNotEmpty)
          TextButton.icon(
            onPressed: () => show(missing),
            icon: const Icon(Icons.link_rounded, size: 19),
            label: Text(
              missing.length == 1 ? '查看引用路径' : '查看 ${missing.length} 条引用路径',
            ),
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
