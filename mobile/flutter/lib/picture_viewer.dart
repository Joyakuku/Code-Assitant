import 'package:flutter/material.dart';

/// The owner supplies an already-authorized image and manages its lifetime.
class PictureViewer extends StatefulWidget {
  const PictureViewer({super.key, required this.child});
  final Widget child;

  @override
  State<PictureViewer> createState() => _PictureViewerState();
}

class _PictureViewerState extends State<PictureViewer> {
  final transform = TransformationController();
  Offset? focus;

  @override
  void dispose() {
    transform.dispose();
    super.dispose();
  }

  void toggle(Offset point) {
    final reset = transform.value.getMaxScaleOnAxis() > 1.001;
    transform.value = reset
        ? Matrix4.identity()
        : (Matrix4.identity()
            ..translateByDouble(-point.dx, -point.dy, 0, 1)
            ..scaleByDouble(2, 2, 1, 1));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => Semantics(
      onTap: () => toggle(bounds.biggest.center(Offset.zero)),
      hint: '放大或还原图片',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onDoubleTapDown: (d) => focus = d.localPosition,
        onDoubleTapCancel: () => focus = null,
        onDoubleTap: () {
          final point = focus;
          focus = null;
          if (point != null) toggle(point);
        },
        child: InteractiveViewer(
          transformationController: transform,
          minScale: 1,
          maxScale: 6,
          child: SizedBox.expand(child: widget.child),
        ),
      ),
    ),
  );
}
