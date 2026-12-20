import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'answer_controls.dart';
import 'history_image.dart';
import 'reading.dart';
import 'reply_files.dart';
import 'reply_layout.dart';
import 'transport.dart';

/// The current message owns its grants, including grants from completed
/// body pages. No URL from Markdown is ever used as a transport endpoint.
class ReplyMedia extends InheritedWidget {
  const ReplyMedia({
    super.key,
    required this.reading,
    required this.links,
    required this.layout,
    this.pages,
    required super.child,
  });
  final Reading? reading;
  final ReplyLinks? links;
  final ReplyLayout layout;
  final Map<ReplyFile, Json>? pages;
  static ReplyMedia? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReplyMedia>();
  @override
  bool updateShouldNotify(ReplyMedia oldWidget) =>
      reading != oldWidget.reading ||
      pages != oldWidget.pages ||
      layout != oldWidget.layout ||
      links != oldWidget.links;

  Widget image(Uri uri, String? alt) {
    final fallback = Text(alt?.isNotEmpty == true ? alt! : '图片');
    final reading = this.reading;
    if (reading == null) {
      return !uri.hasScheme &&
              !uri.hasAuthority &&
              layout.images.contains(displayReference(uri.toString()))
          ? const ThumbnailFrame()
          : fallback;
    }
    if (uri.hasScheme ||
        uri.hasAuthority ||
        uri.path.isEmpty ||
        reading.snapshot.deep ||
        reading.snapshot.meta['preview'] == true ||
        reading.snapshot.meta['loadingHistory'] == true ||
        reading.snapshot.wire['pending'] == true ||
        reading.snapshot.wire['gaps'] == true ||
        reading.snapshot.wire['indexOnly'] == true ||
        reading.root['role'] != 'assistant') {
      return fallback;
    }
    final href = uri.toString();
    final file = links?.lookup(href);
    if (file == null ||
        !file.image ||
        file.localProject ||
        file.project.isNotEmpty) {
      return fallback;
    }
    final source = ReplySource(reading, file, body: pages?[file]);
    if (!source.current) return const ThumbnailFrame();
    return ReplyThumbnail(
      source,
      alt?.trim().isNotEmpty == true ? alt! : file.name,
    );
  }
}

// Limit outstanding work for all readers on a connection. A queued row
// must still be visible when it acquires a slot.
class _Slots {
  int _running = 0;
  final _queue = Queue<Completer<void>>();
  Future<void> acquire() async {
    if (_running < 2) {
      _running++;
      return;
    }
    final waiter = Completer<void>();
    _queue.add(waiter);
    await waiter.future;
  }

  void release() {
    if (_queue.isEmpty) {
      _running--;
    } else {
      _queue.removeFirst().complete();
    }
  }
}

class ReplyThumbnail extends StatefulWidget {
  const ReplyThumbnail(this.source, this.label, {super.key});
  final ReplySource source;
  final String label;
  @override
  State<ReplyThumbnail> createState() => _ReplyThumbnailState();
}

class _ReplyThumbnailState extends State<ReplyThumbnail>
    with WidgetsBindingObserver {
  static final _slots = Expando<_Slots>();
  ui.Image? picture;
  ReplySource? request;
  ModalRoute<dynamic>? route;
  final positions = <ScrollPosition>[];
  bool scheduled = false, failed = false;
  String? notice;

  bool get visible {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!mounted ||
        route?.isCurrent != true ||
        state != null && state != AppLifecycleState.resumed ||
        !widget.source.current) {
      return false;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty) {
      return false;
    }
    RenderObject? ancestor = box.parent;
    while (ancestor != null) {
      if (ancestor is RenderAbstractViewport) {
        final rect = MatrixUtils.transformRect(
          box.getTransformTo(ancestor),
          box.paintBounds,
        );
        if (!rect.overlaps(ancestor.paintBounds)) return false;
      }
      ancestor = ancestor.parent;
    }
    return true;
  }

  void discard() {
    request?.cancelled = true;
    request = null;
    picture?.dispose();
    picture = null;
    failed = false;
    notice = null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) schedule();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    route = ModalRoute.of(context);
    for (final position in positions) {
      position.removeListener(schedule);
    }
    positions.clear();
    for (final axis in Axis.values) {
      final position = Scrollable.maybeOf(context, axis: axis)?.position;
      if (position != null) {
        positions.add(position);
        position.addListener(schedule);
      }
    }
    schedule();
  }

  @override
  void didUpdateWidget(ReplyThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    final a = oldWidget.source, b = widget.source;
    if (!a.current ||
        !a.file.same(b.file) ||
        a.reading.ticket != b.reading.ticket ||
        a.reading.snapshot.binding != b.reading.snapshot.binding ||
        a.reading.side != b.reading.side ||
        a.reading.auxiliary != b.reading.auxiliary ||
        a.reading.root['key'] != b.reading.root['key'] ||
        a.reading.root['version'] != b.reading.root['version'] ||
        a.reading.root['turnId'] != b.reading.root['turnId'] ||
        a.body != b.body) {
      discard();
    }
    schedule();
  }

  @override
  void didChangeMetrics() => schedule();
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      schedule();
    } else if (mounted) {
      setState(discard);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final position in positions) {
      position.removeListener(schedule);
    }
    discard();
    super.dispose();
  }

  void schedule() {
    if (scheduled || !mounted) return;
    scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      scheduled = false;
      if (!mounted) return;
      if (!visible) {
        if (request != null || failed || picture != null) setState(discard);
      } else if (request == null && picture == null && !failed) {
        load();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> load() async {
    final source = widget.source;
    final job = ReplySource(source.reading, source.file, body: source.body);
    request = job;
    bool current() => mounted && request == job && job.current && visible;
    final slots = _slots[job.w] ??= _Slots();
    await slots.acquire();
    try {
      if (!current()) return;
      final bytes = await job.thumbnail(current);
      if (!current()) return;
      final decoded = await decodePreview(bytes, longestEdge: 800);
      if (current()) {
        setState(() => picture = decoded);
      } else {
        decoded.dispose();
      }
    } catch (error) {
      if (current()) {
        setState(() {
          failed = true;
          if (error is ThumbnailTooLarge) notice = error.message;
        });
      }
    } finally {
      slots.release();
      if (request == job) request = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    return ThumbnailFrame(
      label: widget.label,
      picture: source.current ? picture : null,
      failed: failed,
      notice: notice,
      onTap: () {
        if (visible) {
          openReplyFile(
            context,
            source.reading,
            source.file,
            body: source.body,
          );
        }
      },
    );
  }
}

class ThumbnailFrame extends StatelessWidget {
  const ThumbnailFrame({
    this.label = '图片',
    this.picture,
    this.failed = false,
    this.notice,
    this.onTap,
    super.key,
  });
  final String label;
  final ui.Image? picture;
  final bool failed;
  final String? notice;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 384),
      child: AspectRatio(
        aspectRatio: 1.6,
        child: Semantics(
          button: true,
          enabled: onTap != null,
          label: '预览图片 $label',
          child: Material(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: Center(
                child: picture != null
                    ? SizedBox.expand(
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0, end: 1),
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 120),
                          child: RawImage(image: picture, fit: BoxFit.contain),
                          builder: (_, opacity, child) =>
                              Opacity(opacity: opacity, child: child),
                        ),
                      )
                    : failed
                    ? Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          notice ?? '未能载入缩略图，点按查看',
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      )
                    : Icon(
                        Icons.image_outlined,
                        color: colors.onSurfaceVariant,
                        size: 30,
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
