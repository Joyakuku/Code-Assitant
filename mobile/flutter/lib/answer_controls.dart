import 'document_reader.dart';
import 'picture_viewer.dart';
import 'side_chat.dart';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'answers.dart';
import 'conversation.dart';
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
        IconButton(
          tooltip: '引用完整答复',
          onPressed: writable ? () => run('quote') : null,
          icon: const Icon(Icons.format_quote_rounded, size: 20),
        ),
        PopupMenuButton<String>(
          tooltip: '更多答复操作',
          enabled: available,
          onSelected: run,
          itemBuilder: (_) => [
            PopupMenuItem(
              value: 'quote',
              enabled: writable,
              child: const Text('引用完整答复'),
            ),
            const PopupMenuItem(value: 'select', child: Text('选择文字')),
          ],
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
  String selected = '';
  bool get current =>
      widget.ticket == widget.w.generation &&
      (widget.side == null || widget.side!.current && !widget.side!.invalid) &&
      (widget.side?.answers ?? widget.w.answers)[widget.answer.key]
              ?.signature ==
          widget.answer.signature;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.w,
    builder: (context, _) {
      final w = widget.w;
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
                          onSelectionChanged: (v, _) => setState(
                            () => selected = v.isValid
                                ? v.textInside(widget.text)
                                : '',
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: FilledButton.tonalIcon(
                        icon: const Icon(Icons.format_quote),
                        onPressed:
                            selected.trim().isEmpty ||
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
                                  if (side == null) {
                                    await quoteText(
                                      w,
                                      widget.ticket,
                                      selected,
                                      source: widget.answer.key,
                                    );
                                  } else {
                                    await side.quote(
                                      selected,
                                      answer: widget.answer,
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
        if (bytes.contains(0)) throw const FormatException();
        text = utf8.decode(bytes);
      }
    } on FormatException {
      error = previewOnly ? '此文件无法按文字显示' : '此文件无法按文字显示，可另存到本机';
    } catch (_) {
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
              ? const Center(child: Text('答复已更新，请返回重新打开'))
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
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(18),
                                child: Text(error),
                              ),
                            )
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
                          ? const Center(child: Text('空文件'))
                          : DocumentReader(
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
