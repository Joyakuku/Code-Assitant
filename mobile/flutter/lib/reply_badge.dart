import 'package:flutter/material.dart';

import 'history_image.dart';
import 'reading.dart';
import 'reply_layout.dart';
import 'transport.dart';
import 'timing.dart';

class ReferencePainted extends Notification {
  ReferencePainted(this.id, this.box, this.scale);
  final double scale;
  final (String, String, bool, int) id;
  final RenderBox box;
}

// Compare visible geometry relative to its message, so scrolling itself
// never counts as a shift. This small sample stays with its reader.
class ReferenceTracker {
  final _boxes = <(String, String, bool, int), Rect>{};
  (double, double)? _metrics;
  void reset() => _boxes.clear();

  bool observe(
    ReferencePainted event,
    GlobalKey viewport,
    Map<String, GlobalKey> rows,
    bool local,
    void Function(Stage)? mark,
  ) {
    final context = viewport.currentContext;
    final area = context?.findRenderObject();
    final row = rows[event.id.$1]?.currentContext?.findRenderObject();
    final box = event.box;
    if (context == null ||
        area is! RenderBox ||
        !area.attached ||
        !area.hasSize ||
        row is! RenderBox ||
        !row.attached ||
        !box.attached ||
        !(box.localToGlobal(Offset.zero) & box.size).overlaps(
          area.localToGlobal(Offset.zero) & area.size,
        )) {
      return false;
    }
    final metrics = (area.size.width, event.scale);
    if (_metrics != metrics) {
      reset();
      _metrics = metrics;
    }
    final rect = box.localToGlobal(Offset.zero, ancestor: row) & box.size;
    final before = _boxes.remove(event.id);
    if (local) mark?.call(Stage.referenceFrame);
    if (before != null && before != rect) mark?.call(Stage.referenceShift);
    _boxes[event.id] = rect;
    if (_boxes.length > 128) _boxes.remove(_boxes.keys.first);
    return true;
  }
}

class ReplyBadge extends StatelessWidget {
  const ReplyBadge(
    this.row,
    this.index,
    this.label, {
    this.attachment = false,
    this.onTap,
    super.key,
  });
  final Json row;
  final int index;
  final FileLabel label;
  final bool attachment;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, limits) {
      final colors = Theme.of(context).colorScheme;
      final scale = MediaQuery.textScalerOf(context).scale(14);
      final hint = label.size;
      final name = label.name.isEmpty
          ? (label.image
                ? '图片'
                : attachment
                ? '附件'
                : '文件')
          : label.name;
      final icon = Icon(
        label.image
            ? Icons.image_outlined
            : attachment
            ? Icons.attach_file
            : Icons.description_outlined,
        size: attachment ? 17 : 18,
      );
      final text = Text(
        name,
        maxLines: attachment ? 1 : 2,
        overflow: TextOverflow.ellipsis,
      );
      final id = (str(row['key']), str(row['version']), attachment, index);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        final box = context.findRenderObject();
        if (box is! RenderBox ||
            !box.attached ||
            !box.hasSize ||
            !limits.maxWidth.isFinite) {
          return;
        }
        if (label.name.isNotEmpty) {
          recordFileSize(row, attachment, index, (
            width: box.size.width,
            height: box.size.height,
            available: limits.maxWidth,
            scale: scale,
          ));
        }
        ReferencePainted(id, box, scale).dispatch(context);
      });
      Widget child;
      if (attachment) {
        child = label.image
            ? ActionChip(
                avatar: icon,
                label: text,
                tooltip: onTap == null ? null : '查看图片 · $name',
                onPressed: onTap,
                disabledColor: colors.surface,
                labelStyle: TextStyle(color: colors.onSurface),
                side: BorderSide(color: colors.outline),
              )
            : Chip(avatar: icon, label: text);
      } else {
        child = OutlinedButton.icon(
          style: ButtonStyle(
            foregroundColor: WidgetStatePropertyAll(colors.primary),
            iconColor: WidgetStatePropertyAll(colors.primary),
            side: WidgetStatePropertyAll(BorderSide(color: colors.outline)),
          ),
          onPressed: onTap,
          icon: icon,
          label: text,
        );
      }
      if (label.name.isEmpty &&
          hint != null &&
          hint.available == limits.maxWidth &&
          hint.scale == scale) {
        return SizedBox(width: hint.width, height: hint.height, child: child);
      }
      return child;
    },
  );
}

Iterable<Widget> historyBadges(
  BuildContext context,
  Json row,
  List<FileLabel> labels, {
  Reading? reading,
}) sync* {
  for (final (i, label) in labels.indexed) {
    yield ReplyBadge(
      row,
      i,
      label,
      key: ValueKey(('attachment', i)),
      attachment: true,
      onTap: reading == null || !label.image
          ? null
          : () {
              final source = HistoryImage(reading, i);
              if (!source.current ||
                  reading.w.suspended ||
                  reading.w.pickerPaused) {
                return;
              }
              Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => HistoryImagePage(source),
                ),
              );
            },
    );
  }
}
