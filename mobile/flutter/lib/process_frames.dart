part of 'inline_process.dart';

// Route-local display data. Never retain Reading, callbacks, input, output,
// attachments or summary text. Only a verified group can populate a frame.
class ProcessFrames {
  final _saved = <String, _ProcessFrame>{};

  void clear() => _saved.clear();

  _ProcessFrame? _find(String binding, Json row) {
    if (row['slot'] != true && row['processCursor'] != row['key']) return null;
    final frame = _saved[row['key']];
    return frame != null &&
            frame.binding == binding &&
            frame.turn == row['turnId'] &&
            frame.version == row['version']
        ? frame
        : null;
  }

  _ProcessFrame? _save(
    Reading source,
    List<TimelineSegment> parts,
    bool? choice,
    bool turnOpen,
    Map<String, bool> expanded,
  ) {
    final root = source.root, key = str(root['key']);
    final previous = _find(source.snapshot.binding, root);
    _saved.remove(key);
    if (!RegExp(r'^process-[a-f0-9]{24}$').hasMatch(key) ||
        root['processCursor'] != key ||
        str(root['turnId']).isEmpty ||
        parts.length > 512) {
      return null;
    }
    final frame = _ProcessFrame(
      source.snapshot.binding,
      root['turnId'],
      root['version'],
      choice,
      turnOpen,
    );
    for (final part in parts.reversed) {
      final item = part.items.first;
      final slot = _Slot();
      if (part.kind == TimelineKind.activities) {
        slot.label = part.summary;
        slot.empty = _emptySummary(part);
        slot.warning = _warning(part);
        slot.expanded =
            expanded[part.key] ?? _showSteps(part, choice, turnOpen);
      } else if (part.kind == TimelineKind.commentary &&
          item['kind'] == 'agentMessage' &&
          item['interaction'] == null &&
          item['turnId'] == frame.turn &&
          str(item['text']).trim().isNotEmpty &&
          str(item['text']).length <= frame.remaining) {
        final preview = str(item['text']);
        final old = previous?.slots[part.key]?.comment;
        final text =
            item['truncated'] == true &&
                old?['version'] == item['version'] &&
                str(old?['text']).startsWith(preview) &&
                str(old?['text']).length <= frame.remaining
            ? str(old?['text'])
            : preview;
        slot.comment = {
          'key': part.key,
          'role': 'assistant',
          'version': item['version'],
          'text': text,
        };
        frame.remaining -= text.length;
      }
      frame.slots[part.key] = slot;
    }
    _saved[key] = frame;
    while (_saved.length > 10) {
      _saved.remove(_saved.keys.first);
    }
    return frame;
  }

  Widget? preview(
    BuildContext context,
    String binding,
    Json row,
    double fontSize,
  ) {
    final frame = _find(binding, row);
    if (frame == null) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (frame.heading.measuredHeight(context, fontSize) case final height?)
          SizedBox(height: height),
        for (final slot in frame.slots.values.toList().reversed)
          if (slot.comment case final comment?)
            ProcessComments([comment], fontSize)
          else
            SizedBox(
              height: slot.measuredHeight(context, fontSize),
              child: slot.label.isEmpty
                  ? null
                  : Align(
                      alignment: Alignment.topCenter,
                      child: _ProcessHeader(
                        slot.label,
                        slot.expanded,
                        warning: slot.warning,
                        empty: slot.empty,
                      ),
                    ),
            ),
      ],
    );
  }
}

class _ProcessFrame {
  _ProcessFrame(
    this.binding,
    this.turn,
    this.version,
    this.choice,
    this.turnOpen,
  );
  final String binding, turn, version;
  final bool? choice;
  final bool turnOpen;
  final slots = <String, _Slot>{};
  final heading = _Slot();
  int remaining = 24000;

  void complete(Json item, String text) {
    final comment = slots[item['key']]?.comment;
    if (comment == null ||
        item['version'] != comment['version'] ||
        item['turnId'] != turn ||
        !text.startsWith(str(item['text']))) {
      return;
    }
    final extra = text.length - str(comment['text']).length;
    if (extra > remaining) return;
    remaining -= extra;
    comment['text'] = text;
  }
}

class _Slot {
  Json? comment;
  String label = '', warning = '';
  bool expanded = false, empty = false;
  double height = 0;
  Object? dimensions;
  static Object geometry(BuildContext context, double fontSize) => (
    MediaQuery.sizeOf(context).width,
    MediaQuery.textScalerOf(context).scale(fontSize),
  );

  double? measuredHeight(BuildContext context, double fontSize) =>
      height > 0 && dimensions == geometry(context, fontSize) ? height : null;
}

class _MeasureSlot extends SingleChildRenderObjectWidget {
  const _MeasureSlot(
    this.slot,
    this.dimensions, {
    required super.child,
    super.key,
  });
  final _Slot? slot;
  final Object dimensions;

  @override
  _SlotBox createRenderObject(BuildContext context) =>
      _SlotBox(slot, dimensions);

  @override
  void updateRenderObject(BuildContext context, _SlotBox box) {
    if (slot != box.slot || dimensions != box.dimensions) {
      box.slot = slot;
      box.dimensions = dimensions;
      box.markNeedsLayout();
    }
  }
}

class _SlotBox extends RenderProxyBox {
  _SlotBox(this.slot, this.dimensions);
  _Slot? slot;
  Object dimensions;
  @override
  void performLayout() {
    super.performLayout();
    slot?.height = size.height;
    slot?.dimensions = dimensions;
  }
}
