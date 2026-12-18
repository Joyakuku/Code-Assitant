import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'reading_position.dart';
import 'transport.dart';

class SearchReveal {
  GlobalKey? key;
  bool moving = false;
  int _revision = 0;
  void cancel() => _revision++;

  // Schedule once per navigation, never when a recycled row mounts again.
  // A list may first need a layout pass after moving its center sliver.
  void schedule(bool Function() current) {
    final token = key = GlobalKey();
    final revision = ++_revision;
    void reveal(Duration _) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (revision != _revision ||
          !current() ||
          state != null && state != AppLifecycleState.resumed) {
        return;
      }
      final context = token.currentContext;
      if (context == null || ModalRoute.of(context)?.isCurrent != true) return;
      final box = context.findRenderObject();
      final position = Scrollable.maybeOf(context)?.position;
      if (box is! SearchPaint ||
          !box.attached ||
          !box.hasSize ||
          position == null ||
          !position.hasContentDimensions ||
          position.isScrollingNotifier.value ||
          position.axisDirection != AxisDirection.down) {
        return;
      }
      final viewport = RenderAbstractViewport.maybeOf(box);
      final hit = box.highlights.firstOrNull;
      if (viewport == null || hit == null) return;
      final rect = MatrixUtils.transformRect(box.getTransformTo(viewport), hit);
      final height = position.viewportDimension;
      if (!rect.isFinite ||
          height <= 0 ||
          rect.top >= 0 && rect.bottom <= height) {
        return;
      }
      final offset = (position.pixels + rect.top - height * .32).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      moving = true;
      try {
        position.jumpTo(offset);
      } finally {
        moving = false;
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (revision != _revision || !current()) return;
      WidgetsBinding.instance.addPostFrameCallback(reveal);
      WidgetsBinding.instance.ensureVisualUpdate();
    });
  }
}

// Paint over the laid-out glyphs. Markdown syntax, link recognizers,
// selectable text and the offsets used by quotes stay untouched.
class SearchMark extends SingleChildRenderObjectWidget {
  const SearchMark(this.term, this.labels, {super.key, required super.child});
  final String term;
  final Set<String> labels;

  static Widget apply(
    ReadingPosition? target,
    Json row,
    Widget child, {
    SearchReveal? reveal,
  }) {
    if (target == null || target.term.isEmpty || !target.matches(row)) {
      return child;
    }
    return SearchMark(
      target.term,
      {
        str(row['title']),
        for (final file in rows(row['attachments'])) str(file['name']),
      },
      key: reveal?.key,
      child: child,
    );
  }

  Color _color(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const Color(0x66e2a020)
      : const Color(0x77ffcb32);

  @override
  SearchPaint createRenderObject(BuildContext context) =>
      SearchPaint(term, labels, _color(context));
  @override
  void updateRenderObject(BuildContext context, SearchPaint renderObject) =>
      renderObject.update(term, labels, _color(context));
}

class SearchPaint extends RenderProxyBox {
  SearchPaint(this._term, this._labels, this._color);
  String _term;
  Set<String> _labels;
  Color _color;
  late RegExp _pattern = searchPattern(_term);
  void update(String term, Set<String> labels, Color color) {
    if (term != _term) {
      _term = term;
      _pattern = searchPattern(term);
    }
    _labels = labels;
    _color = color;
    markNeedsPaint();
  }

  Iterable<Rect> get highlights sync* {
    final results = <Rect>[];
    void collect(RenderObject object) {
      if (!object.attached || object is RenderOffstage && object.offstage) {
        return;
      }
      InlineSpan? span;
      if (object is RenderEditable && object.readOnly) {
        span = object.text;
      } else if (object is RenderParagraph) {
        span = object.text;
      } else {
        object.visitChildren(collect);
        return;
      }
      if (span == null || object is! RenderBox || !object.hasSize) return;
      final text = span.toPlainText(includeSemanticsLabels: false);
      if (object is RenderParagraph && !_labels.contains(text)) return;
      final hit = _pattern.firstMatch(text);
      if (hit == null) return;
      final selection = TextSelection(
        baseOffset: hit.start,
        extentOffset: hit.end,
      );
      final boxes = object is RenderEditable
          ? object.getBoxesForSelection(selection)
          : (object as RenderParagraph).getBoxesForSelection(selection);
      final transform = object.getTransformTo(this);
      Rect clip = Offset.zero & size;
      RenderObject? parent = object;
      while (parent != null && parent != this) {
        if (parent is RenderBox && parent.hasSize) {
          clip = clip.intersect(
            MatrixUtils.transformRect(
              parent.getTransformTo(this),
              Offset.zero & parent.size,
            ),
          );
        }
        parent = parent.parent;
      }
      for (final box in boxes) {
        final rect = MatrixUtils.transformRect(
          transform,
          box.toRect(),
        ).intersect(clip);
        if (!rect.isEmpty && rect.isFinite) results.add(rect);
      }
    }

    if (child != null) collect(child!);
    yield* results;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final paint = Paint()..color = _color;
    for (final box in highlights) {
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(box.shift(offset), const Radius.circular(3)),
        paint,
      );
    }
  }
}
