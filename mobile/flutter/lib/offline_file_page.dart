import 'conversation.dart' show copyButton;
import 'document_reader.dart';
import 'picture_viewer.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'documents.dart';
import 'history_image.dart';
import 'offline.dart';
import 'preferences.dart';
import 'transport.dart';
import 'workbench.dart';

class OfflineFilePage extends StatefulWidget {
  const OfflineFilePage(
    this.shelf,
    this.entry,
    this.file,
    this.w,
    this.ticket, {
    this.fontSize,
    this.prepare,
    super.key,
  });
  final OfflineShelf shelf;
  final OfflineEntry entry;
  final Json file;
  final Workbench w;
  final int? fontSize;
  final ValueChanged<BuildContext>? prepare;
  final int ticket;
  @override
  State<OfflineFilePage> createState() => _OfflineFileState();
}

class _OfflineFileState extends State<OfflineFilePage> {
  ui.Image? image;
  String? text;
  bool raw = false;
  bool loading = true, exporting = false, verified = false;
  bool get current =>
      mounted &&
      widget.w.connection == widget.ticket &&
      (widget.shelf.retained
          ? widget.shelf.unlocked
          : widget.w.computers.contains(widget.shelf.host));
  String get name => str(widget.file['name']);
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final bytes = await widget.shelf.attachment(widget.entry, widget.file);
      if (!current || !validFileName(name)) return;
      verified = true;
      if (widget.file['image'] == true) {
        final decoded = await decodePreview(bytes);
        if (!current) {
          decoded.dispose();
          return;
        }
        image = decoded;
      } else if (widget.file['image'] == false &&
          widget.file['thumb'] == false) {
        text = offlineText(bytes);
      }
    } catch (_) {
      // A verified image beyond the preview limit can still be exported.
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> export() async {
    if (!current || exporting || !verified) return;
    setState(() => exporting = true);
    var result = '另存未确认，请核对文件和原副本';
    try {
      final bytes = await widget.shelf.attachment(widget.entry, widget.file);
      if (!current) return;
      final dir = await AndroidDocument.staging();
      try {
        final file = await File('${dir.path}/verified').writeAsBytes(bytes);
        if (!current) return;
        Future<bool> pick() => AndroidDocument.export(file, name);
        final ok = widget.w.connected
            ? await widget.w.withPicker(pick)
            : await pick();
        result = ok ? '已另存到所选位置' : '已取消另存';
      } finally {
        await dir.delete(recursive: true);
      }
    } catch (_) {
      // No automatic retry of writes to an external document.
    } finally {
      if (current && mounted) {
        setState(() => exporting = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(result)));
      }
    }
  }

  @override
  void dispose() {
    image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.w,
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: Text(current ? name : '离线附件'),
        actions: [
          if (current && text?.isNotEmpty == true && markdownDocument(name))
            IconButton(
              tooltip: raw ? '预览文档' : '查看源码',
              onPressed: () => setState(() => raw = !raw),
              icon: Icon(raw ? Icons.article_outlined : Icons.code),
            ),
          if (current && text?.isNotEmpty == true)
            copyButton(context, text!, resolve: () => current ? text : null),
          IconButton(
            tooltip: '另存附件',
            onPressed: current && verified && !exporting && !loading
                ? export
                : null,
            icon: const Icon(Icons.download_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (exporting) const LinearProgressIndicator(),
            Expanded(
              child: Center(
                child: !current
                    ? const Text('身份已变化，请重新打开')
                    : loading
                    ? const CircularProgressIndicator()
                    : !verified
                    ? SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('离线附件校验失败'),
                            const Text('附件未通过校验，请重新保存副本'),
                            if (widget.prepare != null &&
                                widget.w.connected &&
                                !widget.w.recovering &&
                                !widget.w.suspended &&
                                widget.entry
                                        .onlineTarget(widget.w.scope)
                                        ?.binding ==
                                    widget.w.view?.binding)
                              FilledButton.tonal(
                                onPressed: () => widget.prepare!(context),
                                child: const Text('重新准备附件'),
                              )
                            else
                              const Text('请连接原账号并打开原对话后重新准备附件。'),
                            TextButton(
                              onPressed: () {
                                setState(() => loading = true);
                                load();
                              },
                              child: const Text('重新读取'),
                            ),
                          ],
                        ),
                      )
                    : image != null
                    ? PictureViewer(
                        key: ObjectKey(image),
                        child: Semantics(
                          image: true,
                          label: name,
                          child: RawImage(image: image, fit: BoxFit.contain),
                        ),
                      )
                    : text == null
                    ? const Text('暂不支持预览，可另存到本机查看')
                    : text!.isEmpty
                    ? const Text('空文件')
                    : DocumentReader(
                        text: text!,
                        source: raw || !markdownDocument(name),
                        fontSize:
                            (widget.fontSize ?? widget.w.preferences.fontSize)
                                .toDouble(),
                      ),
              ),
            ),
            if (current && verified)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  '本机副本 · ${widget.file['thumb'] == true ? '缩略图' : '原文件'} · ${sizeLabel(widget.file['bytes'])}',
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
