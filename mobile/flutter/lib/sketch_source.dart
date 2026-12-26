import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'attachments.dart';
import 'documents.dart';
import 'history_image.dart';
import 'reading.dart';
import 'transport.dart';
import 'workbench.dart';

/// Draft drawings follow the same bounded file path and pending receipt
/// handling as other local attachments. No temporary image file is written.
class SketchDocument implements Document {
  SketchDocument(this.bytes);
  final Uint8List bytes;
  int _offset = 0;
  @override
  String get name => '草图.png';
  @override
  int get size => bytes.length;
  @override
  Future<Uint8List> read(int count) async {
    final start = _offset;
    _offset = math.min(start + count, size);
    return Uint8List.sublistView(bytes, start, _offset);
  }

  @override
  Future<void> close() async {
    _offset = size;
  }
}

HistoryImage? lastSketchImage(Workbench w) {
  if (w.view == null || !w.connected || w.suspended || w.pickerPaused) {
    return null;
  }
  final row = w.messages.reversed
      .where(
        (row) =>
            row['role'] == 'user' &&
            rows(
              row['attachments'],
            ).any((f) => ['image', 'localImage'].contains(f['type'])),
      )
      .firstOrNull;
  if (row == null || rows(row['attachments']).length != 1) return null;
  final image = HistoryImage(Reading(w, row), 0);
  return image.current ? image : null;
}

Future<Uint8List?> pickSketchBase(Workbench w) async {
  final file = await w.withPicker(() => AndroidDocument.pick(image: true));
  if (file == null) return null;
  try {
    if (file.size < 1 || file.size > maxAttachment) {
      throw StateError('底图不能超过 20 MiB');
    }
    final data = BytesBuilder(copy: false);
    await for (final block in blocks(file)) {
      data.add(block);
    }
    return data.takeBytes();
  } finally {
    await file.close();
  }
}

Future<ui.Image?> decodeSketchBase(
  Uint8List bytes,
  Future<bool> Function() shrink,
) async {
  if (bytes.length > maxAttachment || imageType(bytes) == null) {
    throw StateError('请选择 20 MiB 以内的 PNG、JPEG、GIF 或 WebP 图片');
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final width = descriptor.width, height = descriptor.height;
      if (width < 1 ||
          height < 1 ||
          width > 32768 ||
          height > 32768 ||
          width * height > 100000000) {
        throw StateError('图片尺寸过大，请更换底图');
      }
      final ratio = math.min(
        1.0,
        math.min(
          4096 / math.max(width, height),
          math.sqrt(4000000 / (width * height)),
        ),
      );
      if (ratio < 1 && !await shrink()) return null;
      final codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (width * ratio).floor()),
        targetHeight: math.max(1, (height * ratio).floor()),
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
