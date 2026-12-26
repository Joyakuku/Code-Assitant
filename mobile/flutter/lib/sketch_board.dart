import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'attachments.dart';
import 'dialogs.dart' show confirm;
import 'gateway.dart';
import 'input_choices.dart';
import 'sketch_ink.dart';
import 'sketch_source.dart';
import 'workbench.dart';

Future<Uint8List?> drawSketch(
  BuildContext context,
  Workbench w,
  Snapshot s, {
  bool answer = false,
  bool annotateLast = false,
  Uint8List? initial,
  bool Function()? active,
}) {
  final generation = w.generation;
  return Navigator.push<Uint8List>(
    context,
    MaterialPageRoute(
      builder: (_) => SketchBoard(
        w,
        answer: answer,
        annotateLast: annotateLast,
        initial: initial,
        current: () =>
            w.generation == generation &&
            w.connected &&
            w.view?.proof == s.proof &&
            (active?.call() ?? true),
      ),
    ),
  );
}

class SketchBoard extends StatefulWidget {
  const SketchBoard(
    this.w, {
    required this.current,
    this.answer = false,
    this.annotateLast = false,
    this.initial,
    super.key,
  });
  final Workbench w;
  final bool Function() current;
  final bool answer, annotateLast;
  final Uint8List? initial;
  @override
  State<SketchBoard> createState() => _SketchBoardState();
}

class _SketchBoardState extends State<SketchBoard> {
  final ink = SketchInk();
  ui.Image? base;
  bool busy = false, failed = false, dirty = false;
  String issue = '';
  DraftAttachment? pending;
  Workbench get w => widget.w;
  bool get current =>
      mounted &&
      widget.current() &&
      !w.suspended &&
      !w.pickerPaused &&
      !w.onlineActionsPaused;
  bool get drawing => current && pending == null && !busy && !failed;

  @override
  void initState() {
    super.initState();
    if (widget.initial != null || widget.annotateLast) {
      failed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load('initial');
      });
    }
  }

  @override
  void dispose() {
    base?.dispose();
    ink.dispose();
    super.dispose();
  }

  Future<void> _back() async {
    if (busy) return;
    if (dirty &&
        !await confirm(
          context,
          '放弃本次标注？',
          pending == null ? '未完成的修改将被丢弃。' : '附件回执仍可在草稿中核对，未完成的笔迹不会保存。',
          '放弃',
        )) {
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _choose() async {
    if (!current || busy || pending != null || ink.active) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => ActionSheet('草图底图', [
        if (lastSketchImage(w) != null)
          sheetChoice(ctx, 'last', Icons.image_outlined, '标注本会话上张图片'),
        sheetChoice(ctx, 'pick', Icons.photo_library_outlined, '更换底图'),
      ]),
    );
    if (!mounted || !current || choice == null) return;
    if ((ink.canUndo || ink.canRedo || base != null) &&
        !await confirm(context, '更换底图会清除现有笔迹', '可先完成标注。', '继续')) {
      return;
    }
    if (mounted && current) await _load(choice);
  }

  Future<void> _load(String choice) async {
    if (!current || busy) return;
    setState(() {
      busy = true;
      issue = '';
    });
    try {
      Uint8List? bytes;
      if (choice == 'pick') {
        bytes = await pickSketchBase(w);
        if (bytes == null) return;
      } else if (choice == 'initial' && widget.initial != null) {
        bytes = widget.initial!;
      } else {
        final image = lastSketchImage(w);
        if (image == null) throw StateError('无法核对上张图片，请更换底图');
        bytes = await image.load();
        if (!image.current || lastSketchImage(w)?.path != image.path) {
          throw StateError('图片已变化，请重新读取');
        }
      }
      if (!mounted || !current) return;
      final image = await decodeSketchBase(
        bytes,
        () async =>
            mounted &&
            current &&
            await confirm(context, '图片较大', '缩小到 400 万像素以内再标注？', '缩小'),
      );
      if (image == null) return;
      if (!current) {
        image.dispose();
        return;
      }
      ink.clear(replacingBase: true);
      base?.dispose();
      base = image;
      failed = false;
      dirty = choice != 'initial';
    } catch (error) {
      issue = error is StateError ? error.message : '无法打开这张底图，请重新读取或更换底图';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _finish() async {
    if (busy ||
        !current ||
        ink.active ||
        failed ||
        (!ink.canUndo && base == null)) {
      return;
    }
    final snapshot = w.view!, permit = w.writePermit;
    if (permit == null || w.busy || w.pending.isNotEmpty || w.projectBusy) {
      return;
    }
    setState(() {
      busy = true;
      issue = '';
    });
    final previous = w.files.map((file) => file.id).toSet();
    try {
      if (pending != null) {
        await w.checkAttachment(pending!);
        if (current && mounted) Navigator.pop(context);
        return;
      }
      final png = await ink.export(base);
      if (!mounted || !current || permit != w.writePermit) {
        issue = '连接已变化，请重新核对';
        return;
      }
      if (widget.answer) {
        Navigator.pop(context, png);
        return;
      }
      if (!canUpload(snapshot)) throw StateError('当前会话不可添加附件');
      await w.uploadAttachment(snapshot, SketchDocument(png));
      if (current && mounted) Navigator.pop(context);
    } catch (error) {
      if (!current) return;
      pending ??= w.files
          .where(
            (file) =>
                file.checking &&
                file.name == '草图.png' &&
                !previous.contains(file.id),
          )
          .singleOrNull;
      issue = pending != null
          ? '附件尚未确认，画布已保留。请核对上传。'
          : error is StateError
          ? error.message
          : '未能完成草图，请核对附件和网络';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _canvas() => AspectRatio(
    aspectRatio: SketchInk.size.aspectRatio,
    child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: FittedBox(
          child: Semantics(
            label: '可绘制草图',
            child: RawGestureDetector(
              gestures: {
                EagerGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      EagerGestureRecognizer
                    >(EagerGestureRecognizer.new, (_) {}),
              },
              child: Listener(
                key: const ValueKey('sketch-ink'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: (event) {
                  if (!drawing || ink.active) return;
                  if (ink.full) {
                    setState(
                      () => issue = ink.count == SketchInk.limit
                          ? '已达到 512 笔，请先撤销一笔'
                          : '画布已满，请先撤销一笔',
                    );
                    return;
                  }
                  ink.start(event.pointer, event.localPosition);
                },
                onPointerMove: (event) =>
                    ink.move(event.pointer, event.localPosition),
                onPointerCancel: (event) => ink.end(event.pointer),
                onPointerUp: (event) {
                  if (!ink.active) return;
                  ink.end(event.pointer, drawing ? event.localPosition : null);
                  setState(() {
                    dirty = true;
                    issue = '';
                  });
                },
                child: RepaintBoundary(
                  child: CustomPaint(
                    size: SketchInk.size,
                    painter: SketchPainter(ink, base),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: w,
    builder: (ctx, _) {
      final available = drawing && !ink.active;
      return PopScope<Uint8List>(
        canPop: !busy && !dirty,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && !busy) _back();
        },
        child: Scaffold(
          appBar: AppBar(
            leading: BackButton(onPressed: _back),
            title: Text(widget.answer ? '绘制回答' : '草图绘制'),
          ),
          body: SafeArea(
            child: !widget.current()
                ? const Center(child: Text('原会话或问题已变化，请返回核对'))
                : SingleChildScrollView(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 572),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            InputChoices<DrawingTool>(
                              const {
                                DrawingTool.pen: '画笔',
                                DrawingTool.arrow: '箭头',
                                DrawingTool.rectangle: '矩形',
                                DrawingTool.erase: '橡皮',
                              },
                              ink.tool,
                              available
                                  ? (v) => setState(() => ink.tool = v)
                                  : null,
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              child: Row(
                                children: [
                                  for (final entry in inkColors.entries)
                                    Semantics(
                                      selected: entry.key == ink.color,
                                      child: IconButton(
                                        tooltip: entry.value,
                                        icon: Icon(
                                          entry.key == ink.color
                                              ? Icons.radio_button_checked
                                              : Icons.circle,
                                          color: entry.key,
                                          size: 24,
                                        ),
                                        onPressed: available
                                            ? () => setState(
                                                () => ink.color = entry.key,
                                              )
                                            : null,
                                      ),
                                    ),
                                  Expanded(
                                    child: Semantics(
                                      label: '笔画粗细',
                                      child: Slider(
                                        value: ink.width,
                                        min: 2,
                                        max: 14,
                                        divisions: 12,
                                        onChanged: available
                                            ? (v) =>
                                                  setState(() => ink.width = v)
                                            : null,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _canvas(),
                                  if (busy) const LinearProgressIndicator(),
                                  if (issue.isNotEmpty)
                                    Text(
                                      issue,
                                      style: TextStyle(
                                        color: Theme.of(ctx).colorScheme.error,
                                      ),
                                    ),
                                  if (failed && !busy)
                                    TextButton(
                                      onPressed: () => _load('initial'),
                                      child: const Text('重新读取底图'),
                                    ),
                                  Wrap(
                                    children: [
                                      TextButton(
                                        onPressed: available && ink.canUndo
                                            ? () => setState(() {
                                                ink.undo();
                                                issue = '';
                                                dirty = true;
                                              })
                                            : null,
                                        child: const Text('撤销'),
                                      ),
                                      TextButton(
                                        onPressed: available && ink.canRedo
                                            ? () => setState(() {
                                                ink.redo();
                                                dirty = true;
                                              })
                                            : null,
                                        child: const Text('重做'),
                                      ),
                                      TextButton(
                                        onPressed: available && ink.canUndo
                                            ? () => setState(() {
                                                ink.clear();
                                                issue = '';
                                                dirty = true;
                                              })
                                            : null,
                                        child: const Text('清空'),
                                      ),
                                      TextButton(
                                        onPressed: !busy && pending == null
                                            ? _choose
                                            : null,
                                        child: const Text('底图'),
                                      ),
                                    ],
                                  ),
                                  FilledButton(
                                    onPressed:
                                        !busy &&
                                            !failed &&
                                            current &&
                                            !w.projectBusy &&
                                            !w.busy &&
                                            w.pending.isEmpty &&
                                            (ink.canUndo || base != null)
                                        ? _finish
                                        : null,
                                    child: Text(
                                      pending != null
                                          ? '核对上传'
                                          : widget.answer
                                          ? '完成'
                                          : '加入草稿',
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ),
      );
    },
  );
}
