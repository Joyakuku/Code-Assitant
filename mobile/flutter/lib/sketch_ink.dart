import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

enum DrawingTool { pen, arrow, rectangle, erase }

final inkColors = <Color, String>{
  Color(0xff2457d4): '蓝色',
  Color(0xffdc453b): '红色',
  Color(0xff248150): '绿色',
  Color(0xff22242b): '黑色',
};

class _Stroke {
  _Stroke(this.first, this.tool, this.color, this.width)
    : last = first,
      path = Path()..moveTo(first.dx, first.dy);
  final Offset first;
  final DrawingTool tool;
  final Color color;
  final double width;
  Offset last;
  final Path path;
  int points = 1;

  void move(Offset to) {
    if ((to - last).distanceSquared < 1) return;
    last = to;
    if (tool == DrawingTool.pen || tool == DrawingTool.erase) {
      path.lineTo(last.dx, last.dy);
      points++;
    }
  }

  void draw(Canvas canvas) {
    final brush = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = tool == DrawingTool.erase ? width * 4 : width;
    switch (tool) {
      case DrawingTool.rectangle:
        canvas.drawRect(Rect.fromPoints(first, last), brush);
      case DrawingTool.arrow:
        final offset = last - first,
            length = math.min(offset.distance * .5, 26.0);
        canvas.drawLine(first, last, brush);
        for (final side in const [-.53, .53]) {
          final angle = offset.direction + side;
          canvas.drawLine(
            last,
            last - Offset(math.cos(angle), math.sin(angle)) * length,
            brush,
          );
        }
      case DrawingTool.erase:
      case DrawingTool.pen:
        if (tool == DrawingTool.erase) brush.blendMode = BlendMode.clear;
        if (points == 1) {
          canvas.drawCircle(
            first,
            brush.strokeWidth / 2,
            brush..style = PaintingStyle.fill,
          );
        } else {
          canvas.drawPath(path, brush);
        }
    }
  }
}

/// A bounded drawing in document coordinates. Pointer movement only repaints
/// the canvas. Earlier strokes are recorded once until the next edit.
class SketchInk extends ChangeNotifier {
  static const size = Size(768, 690);
  static const limit = 512;
  static const pointLimit = 65536;
  final _history = <_Stroke>[], _redo = <_Stroke>[];
  _Stroke? _active;
  int? _pointer;
  int _points = 0;
  ui.Picture? _committed;
  DrawingTool tool = DrawingTool.pen;
  Color color = inkColors.keys.first;
  double width = 4;

  int get count => _history.length;
  bool get active => _active != null;
  bool get canUndo => _history.isNotEmpty && !active;
  bool get canRedo => _redo.isNotEmpty && !active;
  bool get full => count >= limit || _points >= pointLimit;

  static Offset _clamp(Offset point) =>
      Offset(point.dx.clamp(0.0, size.width), point.dy.clamp(0.0, size.height));

  void start(int pointer, Offset point) {
    if (active || full || !point.isFinite) return;
    _pointer = pointer;
    _active = _Stroke(_clamp(point), tool, color, width * 2);
    notifyListeners();
  }

  void move(int pointer, Offset point) {
    final line = _active;
    if (pointer != _pointer ||
        line == null ||
        !point.isFinite ||
        line.points + _points >= pointLimit) {
      return;
    }
    line.move(_clamp(point));
    notifyListeners();
  }

  void end(int pointer, [Offset? point]) {
    if (pointer != _pointer || !active) return;
    if (point != null) {
      move(pointer, point);
      _history.add(_active!);
      _points += _active!.points;
      _redo.clear();
    }
    _pointer = null;
    _active = null;
    _changed();
  }

  void undo() {
    if (!canUndo) return;
    final last = _history.removeLast();
    _points -= last.points;
    _redo.add(last);
    _changed();
  }

  void redo() {
    if (!canRedo) return;
    final line = _redo.removeLast();
    _history.add(line);
    _points += line.points;
    _changed();
  }

  void clear({bool replacingBase = false}) {
    if (active) return;
    if (replacingBase) {
      _redo.clear();
    } else {
      _redo.addAll(_history.reversed);
    }
    _history.clear();
    _points = 0;
    _changed();
  }

  void _changed() {
    _committed?.dispose();
    _committed = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _committed?.dispose();
    _committed = null;
    super.dispose();
  }

  ui.Picture _record() {
    final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
    for (final line in _history) {
      line.draw(canvas);
    }
    return recorder.endRecording();
  }

  void draw(Canvas canvas, ui.Image? base) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = Colors.white);
    if (base != null) {
      paintImage(canvas: canvas, rect: rect, image: base, fit: BoxFit.contain);
    }
    // Erase the annotation layer only, never the original pixels.
    final separate =
        _active?.tool == DrawingTool.erase ||
        _history.any((s) => s.tool == DrawingTool.erase);
    if (separate) canvas.saveLayer(rect, Paint());
    canvas.drawPicture(_committed ??= _record());
    _active?.draw(canvas);
    if (separate) canvas.restore();
  }

  Future<Uint8List> export(ui.Image? base) async {
    if (active || (!canUndo && base == null)) throw StateError('请先绘图');
    final recorder = ui.PictureRecorder();
    draw(Canvas(recorder), base);
    final scene = recorder.endRecording();
    try {
      final image = await scene.toImage(
        size.width.toInt(),
        size.height.toInt(),
      );
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) throw StateError('无法生成草图');
        return Uint8List.sublistView(data);
      } finally {
        image.dispose();
      }
    } finally {
      scene.dispose();
    }
  }
}

class SketchPainter extends CustomPainter {
  SketchPainter(this.ink, this.base) : super(repaint: ink);
  final SketchInk ink;
  final ui.Image? base;
  @override
  void paint(Canvas canvas, Size size) => ink.draw(canvas, base);
  @override
  bool shouldRepaint(SketchPainter oldDelegate) =>
      ink != oldDelegate.ink || oldDelegate.base != base;
}
