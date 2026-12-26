import 'draft_cursor.dart';
import 'quote_reading.dart';
import 'quote_selection.dart';
import 'document_reader.dart';
import 'picture_viewer.dart';
import 'side_chat.dart';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'answers.dart';
import 'conversation.dart';
import 'body_reader.dart';
import 'reply_layout.dart';
import 'session_action.dart';
import 'session_menu.dart';
import 'dialogs.dart';
import 'documents.dart';
import 'history_image.dart';
import 'preferences.dart';
import 'project.dart';
import 'project_page.dart';
import 'reading.dart';
import 'reply_files.dart';
import 'transport.dart';
import 'workbench.dart';

void noticeAnswer(BuildContext context, String message) {
  if (context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

class LegacyReplyMenu extends StatelessWidget {
  const LegacyReplyMenu(this.source, this.text, {super.key});
  final ReadingQuote source;
  final String text;
  @override
  Widget build(BuildContext context) => PopupMenuButton<VoidCallback>(
    tooltip: '更多答复操作',
    onSelected: (action) => action(),
    itemBuilder: (_) {
      final owner = source.owner();
      return [
        PopupMenuItem(
          enabled: owner != null,
          value: () async {
            if (!context.mounted || source.owner() != owner) return;
            try {
              await source.save(QuoteSlice(text));
            } catch (e) {
              if (context.mounted) {
                noticeAnswer(context, e is StateError ? e.message : '无法核对原答复');
              }
            }
          },
          child: const Text('引用完整答复'),
        ),
      ];
    },
  );
}

class AnswerActions extends StatefulWidget {
  const AnswerActions(
    this.w,
    this.answer, {
    super.key,
    this.side,
    this.onQuoted,
    this.locked = false,
  });
  final SideReader? side;
  final VoidCallback? onQuoted;
  final bool locked;
  final Workbench w;
  final Answer answer;
  @override
  State<AnswerActions> createState() => _AnswerActionsState();
}

class _AnswerActionsState extends State<AnswerActions> {
  bool loading = false;
  int operation = 0;

  bool get ready {
    if (!widget.answer.paged) return true;
    final snapshot = widget.side == null
        ? widget.w.view
        : widget.side!.view?.snapshot;
    final bodies = widget.side?.bodies ?? widget.w.bodies;
    return snapshot != null &&
        widget.answer.parts.every(
          (row) => row['truncated'] != true || bodies.complete(snapshot, row),
        );
  }

  Future<void> run(String action) async {
    if (loading || !ready) return;
    final w = widget.w,
        ticket = w.generation,
        answer = widget.answer,
        side = widget.side,
        id = ++operation;
    bool stale() =>
        !mounted ||
        operation != id ||
        !ready ||
        w.generation != ticket ||
        side != widget.side ||
        side != null && (!side.current || side.invalid) ||
        (side?.answers ?? w.answers)[answer.key]?.signature != answer.signature;
    setState(() => loading = true);
    try {
      final text = await answer.resolve(
        w,
        ticket,
        cancelled: stale,
        side: side,
      );
      if (stale() || !mounted) return;
      if (action == 'copy') {
        await Clipboard.setData(ClipboardData(text: text));
        if (mounted && !stale()) noticeAnswer(context, '已复制完整答复');
      } else if (action == 'quote') {
        if (widget.locked ||
            w.onlineActionsPaused ||
            side?.actionsPaused == true ||
            w.suspended ||
            w.pickerPaused ||
            w.pending.isNotEmpty) {
          return;
        }
        if (side == null) {
          await quoteText(w, ticket, text, source: answer.key);
        } else {
          await side.quote(text, answer: answer);
          if (!stale()) widget.onQuoted?.call();
        }
      } else {
        await Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => AnswerSelection(
              w,
              answer,
              ticket,
              text,
              side: side,
              onQuoted: widget.onQuoted,
              locked: widget.locked,
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted && operation == id) {
        noticeAnswer(context, e is StateError ? e.message : '无法核对完整答复，请重试');
      }
    } finally {
      if (mounted && operation == id) setState(() => loading = false);
    }
  }

  List<PopupMenuEntry<VoidCallback>> options(bool writable) {
    final w = widget.w, answer = widget.answer, side = widget.side;
    final s = side == null ? w.view : side.view?.snapshot;
    if (s == null) return const [];
    final ticket = w.generation, link = w.connection;
    bool current() {
      if (!mounted ||
          !ready ||
          link != w.connection ||
          ticket != w.generation ||
          !w.connected ||
          w.suspended ||
          w.pickerPaused ||
          side != widget.side ||
          side != null && (!side.current || side.invalid) ||
          (side?.answers ?? w.answers)[answer.key]?.signature !=
              answer.signature) {
        return false;
      }
      final live = side == null ? w.view : side.view?.snapshot;
      return live != null &&
          live.binding == s.binding &&
          live.wire['sourceVersion'] == s.wire['sourceVersion'] &&
          live.meta['readable'] != false &&
          live.access['readable'] != false &&
          live.wire['readable'] != false;
    }

    PopupMenuItem<VoidCallback> option(
      String title,
      VoidCallback call, {
      bool enabled = true,
    }) => PopupMenuItem<VoidCallback>(
      enabled: enabled,
      value: () {
        if (current()) call();
      },
      child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
    );
    if (!current()) return const [];
    final point = answer.parts.last;
    final canFork =
        side == null &&
        writable &&
        s.idle &&
        SessionAction.fork.allowed(s.chat) &&
        (s.deep
            ? s.caps['fork'] == true && str(point['forkMessageId']).isNotEmpty
            : s.access['canEditMessages'] == true && point['forkable'] == true);
    final entries = <PopupMenuEntry<VoidCallback>>[
      option('引用完整答复', () => run('quote'), enabled: writable),
      option('复制完整答复', () => run('copy')),
      option('选择文字', () => run('select')),
      if (canFork)
        option(
          '从答复新建分支',
          () => sessionMenu(
            context,
            w,
            s.chat,
            direct: SessionAction.fork,
            forkPoint: point,
            sourceValid: current,
          ),
        ),
    ];
    for (final row in answer.parts) {
      final reading = side == null ? Reading(w, row) : Reading.side(side, row);
      final body = row['truncated'] == true
          ? reading.bodies.lookup(s, row)
          : null;
      if (row['truncated'] == true && body?.complete != true) continue;
      final text = body?.text ?? str(row['text']);
      final links = ReplyLinks(reading.replyFiles, row, text, body?.files);
      for (final file in links.buttons) {
        if (!reading.mainChat && file.localProject) continue;
        entries.add(
          option(
            '答复文件 · ${file.name}',
            () =>
                openReplyFile(context, reading, file, body: body?.files[file]),
          ),
        );
      }
    }
    return entries;
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w;
    final available = ready;
    if (!available) {
      final snapshot = widget.side == null
          ? widget.w.view
          : widget.side!.view?.snapshot;
      final bodies = widget.side?.bodies ?? widget.w.bodies;
      if (snapshot == null ||
          widget.answer.parts.any(
            (row) =>
                row['truncated'] == true &&
                bodies.display(snapshot, row) == null,
          )) {
        return const SizedBox.shrink();
      }
    }
    final writable =
        available &&
        !widget.locked &&
        !w.onlineActionsPaused &&
        widget.side?.actionsPaused != true &&
        (widget.side == null
            ? w.view?.writable == true
            : widget.side!.view?.editable == true) &&
        !w.busy &&
        !w.projectBusy &&
        w.pending.isEmpty;
    if (loading) {
      return TextButton.icon(
        onPressed: () => setState(() {
          operation++;
          loading = false;
        }),
        icon: const Icon(Icons.close),
        label: const Text('取消读取'),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: '复制完整答复',
          onPressed: available ? () => run('copy') : null,
          icon: const Icon(Icons.copy_rounded, size: 17),
        ),
        PopupMenuButton<VoidCallback>(
          tooltip: '更多答复操作',
          icon: const Icon(Icons.more_horiz, size: 20),
          enabled: available,
          onSelected: (action) => action(),
          itemBuilder: (_) => options(writable),
        ),
      ],
    );
  }
}

class AnswerSelection extends StatefulWidget {
  const AnswerSelection(
    this.w,
    this.answer,
    this.ticket,
    this.text, {
    this.side,
    this.onQuoted,
    this.locked = false,
    super.key,
  });
  final Workbench w;
  final Answer answer;
  final int ticket;
  final SideReader? side;
  final VoidCallback? onQuoted;
  final bool locked;
  final String text;
  @override
  State<AnswerSelection> createState() => _AnswerSelectionState();
}

class _AnswerSelectionState extends State<AnswerSelection> {
  TextSelection? selected;
  bool get current =>
      widget.ticket == widget.w.generation &&
      widget.w.connected &&
      !widget.w.suspended &&
      !widget.w.pickerPaused &&
      (widget.side == null || widget.side!.current && !widget.side!.invalid) &&
      (widget.side?.answers ?? widget.w.answers)[widget.answer.key]
              ?.signature ==
          widget.answer.signature;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.w,
    builder: (context, _) {
      final w = widget.w;
      final range = selected;
      final validRange =
          range != null &&
          DraftCursor.valid(widget.text, range) &&
          !range.isCollapsed &&
          range.textInside(widget.text).trim().isNotEmpty;
      return Scaffold(
        appBar: AppBar(title: const Text('选择文字')),
        body: SafeArea(
          child: !current
              ? const Center(child: Text('答复已变化，请重新打开'))
              : Column(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(18),
                        child: SelectableText(
                          widget.text,
                          style: TextStyle(
                            height: 1.55,
                            fontSize: w.preferences.fontSize.toDouble(),
                          ),
                          onSelectionChanged: (v, _) =>
                              setState(() => selected = v),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: FilledButton.tonalIcon(
                        icon: const Icon(Icons.format_quote),
                        onPressed:
                            !validRange ||
                                w.onlineActionsPaused ||
                                widget.side?.actionsPaused == true ||
                                widget.locked ||
                                (widget.side == null
                                    ? w.view?.writable != true
                                    : widget.side!.view?.editable != true) ||
                                w.busy ||
                                w.projectBusy ||
                                w.pending.isNotEmpty
                            ? null
                            : () async {
                                if (!current) return;
                                try {
                                  final side = widget.side;
                                  final original = await widget.answer.resolve(
                                    w,
                                    widget.ticket,
                                    side: side,
                                    cancelled: () =>
                                        !mounted ||
                                        !current ||
                                        selected != range,
                                  );
                                  if (!mounted ||
                                      !current ||
                                      selected != range ||
                                      widget.locked ||
                                      w.onlineActionsPaused) {
                                    return;
                                  }
                                  final text = QuoteSlice(
                                    widget.text,
                                    range,
                                  ).resolve(original);
                                  if (side == null) {
                                    await quoteText(
                                      w,
                                      widget.ticket,
                                      text,
                                      source: widget.answer.key,
                                    );
                                  } else {
                                    await side.quote(
                                      text,
                                      answer: widget.answer,
                                      selection: range,
                                    );
                                    if (mounted && current) {
                                      widget.onQuoted?.call();
                                    }
                                  }
                                  if (context.mounted) Navigator.pop(context);
                                } catch (e) {
                                  if (context.mounted) {
                                    noticeAnswer(
                                      context,
                                      e is StateError ? e.message : '无法核对原答复',
                                    );
                                  }
                                }
                              },
                        label: const Text('引用所选文字'),
                      ),
                    ),
                  ],
                ),
        ),
      );
    },
  );
}

Future<void> openReplyFile(
  BuildContext context,
  Reading reading,
  ReplyFile? file, {
  Json? body,
}) async {
  if (file == null ||
      !reading.current ||
      !reading.mainChat && file.localProject) {
    noticeAnswer(context, '此链接没有可核验的会话文件');
    return;
  }
  final source = ReplySource(reading, file, body: body);
  if (!source.current) return;
  await Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => ReplyFilePage(source)),
  );
}

class ReplyFilePage extends StatefulWidget {
  const ReplyFilePage(this.source, {super.key});
  final ReplySource source;
  @override
  State<ReplyFilePage> createState() => _ReplyFileState();
}

class _ReplyFileState extends State<ReplyFilePage> {
  ReplySource get source => widget.source;
  ReplyFile get file => source.file;
  bool get previewOnly => source.reading.auxiliary != null;
  ReplyInfo? info;
  ui.Image? image;
  String? text;
  String error = '';
  bool loading = true, saving = false, raw = false;
  double? progress;
  @override
  void initState() {
    super.initState();
    raw = file.line > 0;
    load();
  }

  @override
  void dispose() {
    source.cancelled = true;
    image?.dispose();
    super.dispose();
  }

  // A retry can re-bind only the same file explicitly granted by the live
  // answer. Never reuse an expired page grant or follow a matching filename.
  ReplySource? replacement() {
    final old = source.reading;
    final live = old.liveSnapshot;
    if (live == null ||
        old.ticket != old.w.generation ||
        old.w.suspended ||
        old.w.pickerPaused ||
        !old.w.connected ||
        live.binding != old.snapshot.binding ||
        old.side != null && (!old.side!.current || old.side!.invalid) ||
        old.auxiliary != null && !old.auxiliary!.current) {
      return null;
    }
    final row = old.messages
        .where(
          (m) =>
              m['key'] == old.root['key'] &&
              m['turnId'] == old.root['turnId'] &&
              m['role'] == old.root['role'],
        )
        .singleOrNull;
    if (row == null) return null;
    final reading = old.side != null
        ? Reading.side(old.side!, row)
        : old.auxiliary != null
        ? Reading.window(old.auxiliary!, row)
        : Reading(old.w, row);
    final body = row['truncated'] == true
        ? reading.bodies.lookup(live, row)
        : null;
    if (row['truncated'] == true && body?.complete != true) return null;
    final links = ReplyLinks(
      reading.replyFiles,
      row,
      body?.text ?? str(row['text']),
      body?.files,
    );
    final grant = links.lookup(file.reference);
    if (grant == null || !file.same(grant)) return null;
    final next = ReplySource(reading, grant, body: body?.files[grant]);
    return next.current ? next : null;
  }

  Future<void> retry() async {
    if (loading ||
        saving ||
        source.w.suspended ||
        source.w.pickerPaused ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (!source.current) {
      final next = replacement();
      if (next == null) {
        noticeAnswer(context, '原文件授权已变化，请从最新答复重新打开');
        return;
      }
      await Navigator.pushReplacement(
        context,
        MaterialPageRoute<void>(builder: (_) => ReplyFilePage(next)),
      );
      return;
    }
    image?.dispose();
    setState(() {
      image = null;
      info = null;
      text = null;
      error = '';
      loading = true;
    });
    await load();
  }

  Widget issue(String message) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message, textAlign: TextAlign.center),
          TextButton(
            onPressed:
                loading || saving || source.w.suspended || source.w.pickerPaused
                ? null
                : retry,
            child: const Text('重新读取'),
          ),
        ],
      ),
    ),
  );

  Future<void> load() async {
    try {
      if (file.localProject) {
        await source.verify();
        if (!mounted || !source.current) return;
        await Navigator.pushReplacement(
          context,
          MaterialPageRoute<void>(
            builder: (_) => ProjectPage(
              ProjectReader(source.w),
              ProjectQuery(
                ProjectTool.preview,
                path: file.project,
                line: file.line,
              ),
            ),
          ),
        );
        return;
      }
      final data = await source.info();
      if (!mounted || !source.current) return;
      info = data;
      if (data.size > (file.image ? 20 * mib : 2 * mib)) {
        error = previewOnly ? '文件超过预览限制' : '文件超过预览限制，可另存到本机';
        return;
      }
      final bytes = await source.preview(data);
      if (!mounted || !source.current) return;
      if (file.image) {
        final decoded = await decodePreview(bytes);
        if (!mounted || !source.current) {
          decoded.dispose();
          return;
        }
        image = decoded;
      } else {
        try {
          if (bytes.contains(0)) throw const FormatException();
          text = utf8.decode(bytes);
        } on FormatException {
          error = previewOnly ? '此文件无法按文字显示' : '此文件无法按文字显示，可另存到本机';
        }
      }
    } catch (_) {
      info = null;
      error = '文件不可用或校验失败，请返回刷新后重试';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> save() async {
    final data = info!;
    if (!await confirm(
          context,
          '另存答复文件？',
          '${file.name} · ${sizeLabel(data.size)}\n核验文件后选择保存位置。',
          '继续',
        ) ||
        !mounted ||
        !source.current) {
      return;
    }
    setState(() => saving = true);
    try {
      final ok = await source.read(
        data,
        (f) => source.w.withPicker(() => AndroidDocument.export(f, file.name)),
        progress: (done, total) {
          if (mounted) setState(() => progress = total == 0 ? 1 : done / total);
        },
      );
      if (mounted) noticeAnswer(context, ok ? '已保存到所选位置' : '已取消保存');
    } catch (_) {
      if (mounted) noticeAnswer(context, '文件未保存，请核对来源与存储权限');
    } finally {
      if (mounted) {
        setState(() {
          saving = false;
          progress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: source.w,
    builder: (context, _) {
      final current = source.current;
      final md =
          markdownDocument(file.name) && text != null && text!.isNotEmpty;
      return Scaffold(
        appBar: AppBar(
          title: Text(
            current ? file.name : '答复文件',
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (current && md)
              IconButton(
                tooltip: raw ? '预览文档' : '查看源码',
                onPressed: () => setState(() => raw = !raw),
                icon: Icon(raw ? Icons.article_outlined : Icons.code),
              ),
            if (current && text?.isNotEmpty == true)
              copyButton(
                context,
                text!,
                resolve: () => mounted && source.current ? text : null,
              ),
            if (current && info != null && !previewOnly)
              IconButton(
                tooltip: '另存答复文件',
                onPressed: loading || saving ? null : save,
                icon: const Icon(Icons.download_outlined),
              ),
          ],
        ),
        body: SafeArea(
          child: !current
              ? issue('答复已更新，请返回重新打开')
              : Column(
                  children: [
                    if (loading || saving)
                      LinearProgressIndicator(value: progress),
                    if (info != null)
                      ListTile(
                        leading: const Icon(Icons.verified_user_outlined),
                        title: Text(
                          '${source.s.chat.project} · ${sizeLabel(info!.size)}',
                        ),
                        subtitle: Tooltip(
                          message: file.reference,
                          child: Text(
                            file.reference,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        trailing: copyButton(
                          context,
                          file.reference,
                          tooltip: '复制路径',
                          resolve: () =>
                              mounted &&
                                  source.current &&
                                  ModalRoute.of(context)?.isCurrent == true
                              ? file.reference
                              : null,
                        ),
                      ),
                    Expanded(
                      child: loading
                          ? const Center(child: Text('正在核对答复文件…'))
                          : error.isNotEmpty
                          ? issue(error)
                          : image != null
                          ? Center(
                              child: PictureViewer(
                                key: ObjectKey(image),
                                child: Semantics(
                                  label: file.name,
                                  image: true,
                                  child: RawImage(
                                    image: image,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                              ),
                            )
                          : text == null || text!.isEmpty
                          ? issue('空文件')
                          : DocumentReader(
                              onReload: retry,
                              text: text!,
                              line: file.line,
                              source: !md || raw,
                              fontSize: source.w.preferences.fontSize
                                  .toDouble(),
                              onLink: (href) {
                                if (ModalRoute.of(context)?.isCurrent != true) {
                                  return;
                                }
                                final next = projectLink(info!.project, href);
                                if (!source.reading.mainChat) {
                                  noticeAnswer(
                                    context,
                                    previewOnly
                                        ? '只读窗口仅支持当前答复中已核验的文件'
                                        : '请从原侧聊打开已授权的答复文件',
                                  );
                                  return;
                                }
                                if (next == null || !source.current) {
                                  noticeAnswer(context, '只支持已核验项目内的相对链接');
                                  return;
                                }
                                Navigator.push(
                                  context,
                                  MaterialPageRoute<void>(
                                    builder: (_) => ProjectPage(
                                      ProjectReader(source.w),
                                      next,
                                      linkDepth: 1,
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
        ),
      );
    },
  );
}
