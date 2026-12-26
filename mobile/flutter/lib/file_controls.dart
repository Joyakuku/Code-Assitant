import 'dart:convert';
import 'package:flutter/material.dart';
import 'attachments.dart';
import 'input_choices.dart';
import 'dialogs.dart';
import 'documents.dart';
import 'project.dart';
import 'project_page.dart' show chooseProjectReference;
import 'project_transfer.dart';
import 'workbench.dart';

void _notice(BuildContext context, String text) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

String _error(Object e) => e is StateError ? e.message : '文件不可用，请检查权限、连接与文件大小';
String _bytes(int size) => size >= mib
    ? '${(size / mib).toStringAsFixed(1)} MiB'
    : size >= 1024
    ? '${(size / 1024).toStringAsFixed(1)} KiB'
    : '$size B';

const attachmentLimits = '每条消息最多 10 个附件，合计不超过 100 MiB。单个文件不超过 20 MiB。';

Future<void> chooseLocalAttachment(BuildContext context, Workbench w) async {
  final target = w.view, ticket = w.generation, permit = w.writePermit;
  if (target == null || !canUpload(target) || permit == null) return;
  final pending = w.files.where((file) => file.checking).toList();
  final selection = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => ActionSheet('添加附件', [
      sheetChoice(ctx, 'image', Icons.photo_outlined, '选择图片'),
      if (!target.deep)
        sheetChoice(ctx, 'file', Icons.description_outlined, '选择文件'),
      for (final (i, file) in pending.indexed)
        sheetChoice(
          ctx,
          'check:$i',
          Icons.sync_problem_rounded,
          '待核对附件',
          detail: file.name,
        ),
    ], note: attachmentLimits),
  );
  if (!context.mounted ||
      selection == null ||
      ticket != w.generation ||
      permit != w.writePermit ||
      w.view?.proof != target.proof ||
      w.view!.cards.any(w.questionForms.manual)) {
    return;
  }
  if (selection.startsWith('check:')) {
    final index = int.tryParse(selection.substring(6));
    if (index != null && index >= 0 && index < pending.length) {
      await inspectAttachment(context, w, pending[index]);
    }
    return;
  }
  await chooseAttachment(context, w, selection);
}

Future<String?> pendingAttachmentChoice(
  BuildContext context,
  DraftAttachment file,
) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => ActionSheet('核对待处理附件', [
      Row(
        children: [
          Expanded(
            child: FilledButton.tonal(
              onPressed: () => Navigator.pop(ctx, 'check'),
              child: const Text('核对结果'),
            ),
          ),
          Expanded(
            child: TextButton(
              onPressed: () => Navigator.pop(ctx, 'remove'),
              child: const Text('移除附件'),
            ),
          ),
        ],
      ),
    ], note: '${file.name}\n附件结果待核对，不会自动重传。'),
  );
}

Future<void> inspectAttachment(
  BuildContext context,
  Workbench w,
  DraftAttachment file,
) async {
  final ticket = w.generation, owner = w.view?.binding;
  bool current() =>
      context.mounted &&
      ticket == w.generation &&
      owner != null &&
      owner == w.view?.binding &&
      !w.projectBusy &&
      !w.busy &&
      !w.suspended &&
      !w.pickerPaused &&
      !w.onlineActionsPaused &&
      w.pending.isEmpty &&
      w.files.contains(file) &&
      file.checking;
  if (!current()) return;
  final op = await pendingAttachmentChoice(context, file);
  if (!context.mounted || !current()) return;
  try {
    if (op == 'remove' &&
        await confirm(
          context,
          '移除待核对附件？',
          '移除不会撤回已上传内容。请先在电脑上核对，避免重复上传。',
          '移除',
        ) &&
        current()) {
      await w.removeFile(file);
    } else if (op == 'check') {
      await w.checkAttachment(file);
    }
  } catch (e) {
    if (context.mounted && current()) _notice(context, _error(e));
  }
}

Future<bool> _attachmentIssue(
  BuildContext context,
  String title,
  String detail, {
  bool reselect = false,
}) async =>
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => ActionSheet(title, [
        Row(
          children: [
            Expanded(
              child: FilledButton.tonal(
                onPressed: () => Navigator.pop(ctx, reselect),
                child: Text(reselect ? '重新选择' : '检查附件'),
              ),
            ),
            Expanded(
              child: TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('返回'),
              ),
            ),
          ],
        ),
      ], note: detail),
    ) ==
    true;

// The sheet only chooses an action. Revalidate the captured target before
// opening a native picker, and again before attaching the selected file.
Future<void> chooseAttachment(
  BuildContext context,
  Workbench w,
  String selection,
) async {
  final s = w.view, ticket = w.generation;
  if (s == null ||
      w.busy ||
      w.projectBusy ||
      w.pending.isNotEmpty ||
      s.cards.any(w.questionForms.manual) ||
      w.suspended ||
      w.pickerPaused ||
      w.onlineActionsPaused ||
      !w.connected ||
      !const {'image', 'file', 'project'}.contains(selection) ||
      s.deep && selection == 'file') {
    return;
  }
  if (w.files.length >= 10) {
    await _attachmentIssue(context, '附件超过限制', attachmentLimits);
    return;
  }
  if (selection == 'project') {
    if (canReferenceProject(w.view!)) await chooseProjectReference(context, w);
    return;
  }
  if (!canUpload(w.view!)) return;
  final image = selection == 'image';
  AndroidDocument? file;
  bool again = false;
  try {
    file = await w.withPicker(() => AndroidDocument.pick(image: image));
    if (file == null || !context.mounted || ticket != w.generation) return;
    if (file.size > maxAttachment ||
        w.files.fold<int>(0, (total, f) => total + f.size) + file.size >
            100 * mib) {
      throw StateError(attachmentLimits);
    }
    if (!validFileName(file.name) || file.size <= 0) {
      throw StateError('请选择文件名有效的非空文件');
    }
    if (!await confirm(
      context,
      '添加到当前对话？',
      '${file.name} · ${_bytes(file.size)}\n将上传至“${s.chat.title}”，发送消息前可以从草稿中移除。',
      '上传',
    )) {
      return;
    }
    if (ticket != w.generation || !context.mounted) return;
    await w.uploadAttachment(s, file);
  } catch (e) {
    if (!context.mounted ||
        ticket != w.generation ||
        w.view?.binding != s.binding) {
      return;
    }
    final message = _error(e);
    if (message == attachmentLimits || message.contains('最多 10 个附件')) {
      await _attachmentIssue(context, '附件超过限制', attachmentLimits);
    } else if (message.startsWith('请选择 PNG') || message.startsWith('请选择文件名')) {
      again = await _attachmentIssue(
        context,
        '文件类型错误',
        message,
        reselect: true,
      );
    } else {
      _notice(context, message);
    }
  } finally {
    await file?.close();
  }
  if (again &&
      context.mounted &&
      ticket == w.generation &&
      s.proof == w.view?.proof) {
    await chooseAttachment(context, w, selection);
  }
}

class AttachmentBar extends StatelessWidget {
  const AttachmentBar(this.w, {super.key});
  final Workbench w;
  @override
  Widget build(BuildContext context) {
    final locked =
        w.busy ||
        w.projectBusy ||
        w.pending.isNotEmpty ||
        w.onlineActionsPaused;
    Future<void> remove(DraftAttachment file) async {
      final ticket = w.generation;
      try {
        if (file.checking &&
            !await confirm(
              context,
              '移除待核对附件？',
              '移除不会撤回已上传内容。请先在电脑上核对，避免重复上传。',
              '移除',
            )) {
          return;
        }
        if (context.mounted &&
            ticket == w.generation &&
            w.files.contains(file)) {
          await w.removeFile(file);
        }
      } catch (e) {
        if (context.mounted && ticket == w.generation) {
          _notice(context, _error(e));
        }
      }
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final file in w.files)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: InputChip(
                avatar: Icon(
                  file.checking
                      ? Icons.sync_problem
                      : file.reference != null
                      ? Icons.link
                      : file.row['image'] != null
                      ? Icons.photo_outlined
                      : Icons.description_outlined,
                  size: 18,
                ),
                label: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 185),
                  child: Text(
                    '${file.checking ? '点按核对 · ' : ''}${file.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                tooltip:
                    '${file.label} · ${file.path.isNotEmpty ? file.path : _bytes(file.size)}',
                onPressed: locked || !file.checking
                    ? null
                    : () => inspectAttachment(context, w, file),
                onDeleted: locked ? null : () => remove(file),
                deleteButtonTooltipMessage: '移除 ${file.name}',
              ),
            ),
        ],
      ),
    );
  }
}

Future<String?> _destination(
  BuildContext context,
  Document file,
  String folder,
) async {
  var name = file.name;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, change) => AlertDialog(
        title: const Text('上传到项目'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${folder.isEmpty ? '项目根目录' : folder} · ${_bytes(file.size)}'),
            const SizedBox(height: 16),
            TextFormField(
              initialValue: name,
              onChanged: (v) => change(() => name = v),
              decoration: const InputDecoration(
                labelText: '文件名',
                border: OutlineInputBorder(),
                helperText: '不会覆盖已有文件',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: validFileName(name) && projectPath(name)
                ? () => Navigator.pop(ctx, name)
                : null,
            child: const Text('上传'),
          ),
        ],
      ),
    ),
  );
}

class TransferDialog extends StatefulWidget {
  const TransferDialog(
    this.reader, {
    this.source,
    this.resumeMarker,
    this.folder = '',
    this.destination = '',
    this.download,
    super.key,
  });
  final ProjectReader reader;
  final Document? source;
  final String folder, destination;
  final DownloadInfo? download;
  final String? resumeMarker;
  @override
  State<TransferDialog> createState() => _TransferDialogState();
}

class _TransferDialogState extends State<TransferDialog> {
  late final job = ProjectTransfer(
    widget.reader,
    progress: (n, total) {
      if (mounted) {
        setState(() {
          bytes = n;
          length = total;
        });
      }
    },
  );
  int bytes = 0, length = 0;
  bool saving = false, stopping = false;
  @override
  void initState() {
    super.initState();
    run();
  }

  @override
  void dispose() {
    job.cancel();
    super.dispose();
  }

  Future<void> run() async {
    String message;
    try {
      if (widget.source != null) {
        final existing = await job.upload(
          widget.source!,
          widget.folder,
          widget.destination,
          resumeMarker: widget.resumeMarker,
        );
        message = existing ? '目标已有相同文件' : '已上传到项目';
      } else {
        final exported = await job.download(widget.download!, (
          file,
          name,
        ) async {
          if (!mounted) return false;
          setState(() => saving = true);
          return widget.reader.w.withPicker(
            () => AndroidDocument.export(file, name),
          );
        });
        message = exported ? '已保存到所选位置' : '已取消保存';
      }
    } catch (e) {
      message = stopping ? '已取消传输' : _error(e);
    }
    if (mounted) Navigator.pop(context, message);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: AlertDialog(
      title: Text(
        saving
            ? '选择保存位置'
            : widget.source == null
            ? '正在下载'
            : '正在上传',
      ),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.download?.name ?? widget.destination),
          const SizedBox(height: 14),
          LinearProgressIndicator(value: length == 0 ? null : bytes / length),
          const SizedBox(height: 10),
          Text(
            length == 0 ? '正在核对文件…' : '${_bytes(bytes)} / ${_bytes(length)}',
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed:
              stopping ||
                  saving ||
                  job.publishing ||
                  bytes > 0 && bytes == length
              ? null
              : () {
                  job.cancel();
                  setState(() => stopping = true);
                },
          child: Text(stopping ? '正在取消…' : '取消传输'),
        ),
      ],
    ),
  );
}

Future<void> projectUpload(
  BuildContext context,
  ProjectReader reader,
  String folder,
) async {
  AndroidDocument? file;
  try {
    final job = ProjectTransfer(reader);
    final marker = await job.pending();
    if (marker != null) {
      var matches = false;
      try {
        matches = await job.verifyUpload(marker);
      } catch (_) {}
      if (!context.mounted || !reader.current) return;
      final path = jsonDecode(marker)['path'];
      if (await confirm(
        context,
        '核对上传结果',
        '$path\n${matches ? '当前目标内容与上传文件一致。' : '无法确认内容一致，请先在电脑上检查。'}\n解除锁定不会重传文件。',
        '已核对',
      )) {
        await job.acknowledge(marker);
      }
      return;
    }
    if (!reader.current || !context.mounted) return;
    file = await reader.w.withPicker(AndroidDocument.pick);
    if (file == null || !reader.current || !context.mounted) return;
    final name = await _destination(context, file, folder);
    if (name == null || !reader.current || !context.mounted) return;
    final path = folder.isEmpty ? name : '$folder/$name';
    final stage = await job.staged(path);
    if (!context.mounted || !reader.current) return;
    if (stage != null) {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('继续上次上传？'),
          scrollable: true,
          content: Text(
            '$path\n请确认已选择同一份文件。将核对暂存位置和文件内容，匹配后继续。清除暂存只会删除电脑上未发布的分块。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'drop'),
              child: const Text('清除暂存'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'resume'),
              child: const Text('核对并继续'),
            ),
          ],
        ),
      );
      if (!context.mounted || !reader.current || choice == null) return;
      if (choice == 'drop') {
        await job.discard(path, stage);
        if (context.mounted && reader.current) _notice(context, '已清除未发布的分块');
        return;
      }
    }
    final message = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => TransferDialog(
        reader,
        source: file,
        resumeMarker: stage,
        folder: folder,
        destination: name,
      ),
    );
    if (message != null && context.mounted && reader.current) {
      _notice(context, message);
    }
  } catch (e) {
    if (context.mounted && reader.current) _notice(context, _error(e));
  } finally {
    await file?.close();
  }
}

class FileActions extends StatelessWidget {
  const FileActions(
    this.reader,
    this.target, {
    super.key,
    this.currentFolder = false,
  });
  final bool currentFolder;
  final ProjectReader reader;
  final ProjectQuery target;
  @override
  Widget build(BuildContext context) {
    final dir = target.tool == ProjectTool.files, w = reader.w;
    return PopupMenuButton<String>(
      tooltip: currentFolder ? '当前文件夹操作' : '文件操作 · ${target.path}',
      enabled: !w.projectBusy && !w.busy,
      itemBuilder: (_) => [
        if (reader.current &&
            canReferenceProject(w.view!) &&
            w.pending.isEmpty &&
            w.files.length < 10)
          PopupMenuItem(
            value: 'reference',
            child: Text(currentFolder ? '引用此文件夹' : '引用到对话'),
          ),
        PopupMenuItem(
          value: 'download',
          child: Text(
            currentFolder
                ? '下载当前文件夹 ZIP'
                : dir
                ? '下载文件夹 ZIP'
                : '下载文件',
          ),
        ),
      ],
      onSelected: (action) async {
        try {
          if (!reader.current) return;
          if (action == 'reference') {
            await w.attachReference(
              reader.snapshot,
              target.path,
              dir,
              active: () =>
                  context.mounted &&
                  reader.current &&
                  ModalRoute.of(context)?.isCurrent == true,
            );
            if (context.mounted && reader.current) {
              _notice(context, '已加入当前对话草稿');
            }
            return;
          }
          final info = await ProjectTransfer(reader).info(target.path, dir);
          if (!context.mounted || !reader.current) return;
          if (!await confirm(
            context,
            dir ? '下载文件夹？' : '下载文件？',
            '${info.path}\n${dir ? '将打包为 ZIP，大小取决于目录内容。' : _bytes(info.size!)}${!dir && info.explicit ? '\n文件超出普通下载限制，将请求大文件下载。' : ''}${!dir && info.size! > 4 * mib && w.archiveAvailable ? '\n中断后可在 24 小时内重新选择此文件，核对版本后继续下载。' : ''}',
            '下载',
          )) {
            return;
          }
          if (!context.mounted || !reader.current) return;
          final message = await showDialog<String>(
            context: context,
            barrierDismissible: false,
            builder: (_) => TransferDialog(reader, download: info),
          );
          if (context.mounted && message != null && reader.current) {
            _notice(context, message);
          }
        } catch (e) {
          if (context.mounted && reader.current) _notice(context, _error(e));
        }
      },
    );
  }
}
