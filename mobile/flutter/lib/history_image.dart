import 'picture_viewer.dart';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'image_digest.dart';
import 'package:flutter/material.dart';
import 'documents.dart';
import 'reading.dart';
import 'reply_layout.dart';
import 'transport.dart';

/// Resolve only gateway-issued identifiers from a specific conversation row.
/// Names, filesystem paths and links in the message never select the endpoint.
class HistoryImage {
  HistoryImage(this.reading, this.index, {this.step, this.body})
    : version = str(reading.snapshot.wire['sourceVersion']),
      row = Map.unmodifiable(
        rows((body ?? step?.row ?? reading.root)['attachments'])[index],
      ) {
    path = route(row);
  }
  final Reading reading;
  final ProcessStepSource? step;
  final Json? body;
  final int index;
  final String version;
  final Json row;
  late final String path;
  String get name => validFileName(str(row['name'])) ? row['name'] : '图片';
  String route(Json value) {
    final chat = reading.snapshot.chat;
    if (step != null && (!step!.valid || step!.reading != reading) ||
        body != null && step == null ||
        value['type'] == 'toolImage' && value['uploadId'] != null ||
        !RegExp(r'^[a-f0-9]{24}$').hasMatch(version) ||
        reading.root['interaction'] == 'response' ||
        str(reading.root['turnId']).isEmpty ||
        !['image', 'localImage', 'toolImage', 'file'].contains(value['type'])) {
      return '';
    }
    final upload = str(value['uploadId']), desktop = str(value['desktopId']);
    if (upload.isNotEmpty == desktop.isNotEmpty) return '';
    if (reading.side?.thread.temporary == true && desktop.isNotEmpty) return '';
    if (chat.entry.deep) {
      return value['type'] == 'image' &&
              RegExp(r'^[a-f0-9]{64}$').hasMatch(desktop)
          ? "${chat.route('images/$desktop')}&download=1"
          : '';
    }
    if (value['type'] != 'file' &&
        RegExp(
          r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$',
        ).hasMatch(upload)) {
      return "${chat.route('uploads/$upload/preview')}&download=1";
    }
    return RegExp(r'^[a-f0-9]{64}$').hasMatch(desktop)
        ? "${chat.route('desktop-images/$desktop')}&download=1"
        : '';
  }

  bool get current {
    if (path.isEmpty ||
        !reading.current ||
        reading.liveSnapshot?.wire['sourceVersion'] != version) {
      return false;
    }
    if (step != null) return step!.current && step!.valid;
    final source = reading.messages.firstWhere(
      (v) => v['key'] == reading.root['key'],
    );
    final attachments = rows(source['attachments']);
    return source['turnId'] == reading.root['turnId'] &&
        source['interaction'] != 'response' &&
        index < attachments.length &&
        route(attachments[index]) == path &&
        attachments[index]['name'] == row['name'];
  }

  Future<void> verify() async {
    if (!current) throw StateError('图片来源已变化');
    final fresh = await reading.verifySource();
    if (step != null) {
      final latest = await step!.verify(body: body);
      final files = rows(latest['attachments']);
      if (index >= files.length ||
          route(files[index]) != path ||
          ![
            'type',
            'name',
            'desktopId',
            'uploadId',
            'mime',
          ].every((k) => row[k] == files[index][k])) {
        throw StateError('过程图片已变化');
      }
    }
    if (!current || fresh.wire['sourceVersion'] != version) {
      throw StateError('会话版本已变化');
    }
  }

  Future<Uint8List> load() async {
    await verify();
    if (reading.reusablePreview) {
      final inline = path.substring(0, path.length - '&download=1'.length);
      final preview = str(row['uploadId']).isNotEmpty
          ? '$inline&variant=original'
          : inline;
      return reading.w.previews.read(
        reading.w.io as PreviewTransport,
        reading.previewScope,
        preview,
        store: reading.previewStore,
        digest: row['type'] == 'toolImage' ? str(row['desktopId']) : null,
        current: () =>
            current && !reading.w.suspended && !reading.w.pickerPaused,
        verify: verifyVersion,
      );
    }
    final response = await (reading.w.io as BinaryTransport).download(path);
    if (!current ||
        response.status != 200 ||
        response.length < 1 ||
        response.length > 20 * mib ||
        !RegExp(r'^"[a-f0-9]{64}"$').hasMatch(response.etag)) {
      await response.data.listen(null).cancel();
      throw StateError('图片超过限制或版本无效');
    }
    final output = BytesBuilder(copy: false);
    await for (final chunk in response.data) {
      if (!current || output.length + chunk.length > response.length) {
        throw StateError('图片长度已变化');
      }
      output.add(chunk);
    }
    final data = output.takeBytes();
    final digest = await imageDigest(data);
    if (!current ||
        data.length != response.length ||
        row['type'] == 'toolImage' && row['desktopId'] != digest ||
        response.etag != '"$digest"') {
      throw StateError('图片校验失败');
    }
    await verifyVersion();
    return data;
  }

  Future<void> verifyVersion() async {
    final stamp = await reading.w.api.page(
      reading.snapshot.chat,
      'mode=watch&waitMs=0',
    );
    if (!current || stamp['version'] != version) throw StateError('图片来源已变化');
    await verify();
  }

  Future<bool> export(Uint8List bytes) async {
    if (reading.auxiliary != null) throw StateError('只读窗口不支持另存');
    final temp = await AndroidDocument.staging();
    try {
      final file = await File('${temp.path}/verified').writeAsBytes(bytes);
      await verify();
      return await reading.w.withPicker(
        () => AndroidDocument.export(file, name),
      );
    } finally {
      await temp.delete(recursive: true);
    }
  }
}

Future<ui.Image> decodePreview(Uint8List data, {int longestEdge = 2048}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(data);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width * descriptor.height > 40000000 ||
          descriptor.width > 16384 ||
          descriptor.height > 16384) {
        throw StateError('图片尺寸过大');
      }
      final scale =
          longestEdge /
          (descriptor.width > descriptor.height
              ? descriptor.width
              : descriptor.height);
      final codec = await descriptor.instantiateCodec(
        targetWidth: scale < 1 ? (descriptor.width * scale).ceil() : null,
        targetHeight: scale < 1 ? (descriptor.height * scale).ceil() : null,
      );
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

class HistoryImagePage extends StatefulWidget {
  const HistoryImagePage(this.source, {super.key});
  final HistoryImage source;
  @override
  State<HistoryImagePage> createState() => _HistoryImagePageState();
}

class _HistoryImagePageState extends State<HistoryImagePage> {
  ui.Image? photo;
  Uint8List? bytes;
  String? failure;
  bool saving = false;
  HistoryImage get source => widget.source;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    var reason = '原图获取或校验失败，请检查连接和文件后重试';
    try {
      final data = await source.load();
      if (!mounted || !source.current) return;
      reason = '已收到原图，但无法解码或图片尺寸过大';
      final decoded = await decodePreview(data);
      if (!mounted || !source.current) {
        decoded.dispose();
        return;
      }
      setState(() {
        photo = decoded;
        bytes = data;
      });
    } catch (_) {
      if (mounted) setState(() => failure = reason);
    }
  }

  Future<void> save() async {
    setState(() => saving = true);
    String message;
    try {
      message = await source.export(bytes!) ? '图片已保存' : '已取消保存';
    } catch (_) {
      message = '保存失败，请检查原会话和文件权限';
    }
    if (!mounted) return;
    setState(() => saving = false);
    if (source.current) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  void dispose() {
    photo?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: source.reading.w,
    builder: (context, _) {
      final valid = source.current;
      return Scaffold(
        appBar: AppBar(
          title: Text(
            valid ? source.name : '图片',
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (source.reading.auxiliary == null)
              IconButton(
                tooltip: '另存图片',
                onPressed: !valid || saving || photo == null ? null : save,
                icon: const Icon(Icons.download_outlined),
              ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: !valid
                ? const Text('会话已变化，请返回重新打开')
                : failure != null
                ? Text(failure!)
                : photo == null
                ? const CircularProgressIndicator()
                : PictureViewer(
                    key: ObjectKey(photo),
                    child: Semantics(
                      image: true,
                      label: source.name,
                      child: RawImage(image: photo, fit: BoxFit.contain),
                    ),
                  ),
          ),
        ),
      );
    },
  );
}

List<FileLabel> attachmentLabels(Reading source) => [
  for (final (i, file) in rows(source.root['attachments']).indexed)
    fileLabel(
      source.root,
      i,
      validFileName(str(file['name'])) ? file['name'] : '附件',
      HistoryImage(source, i).path.isNotEmpty,
      attachment: true,
    ),
];
