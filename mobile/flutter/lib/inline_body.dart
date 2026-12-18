import 'message_paths.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'answer_controls.dart';
import 'body_reader.dart';
import 'reading.dart';
import 'live_text.dart';

class BodyComplete extends Notification {}

class InlineBody extends StatefulWidget {
  const InlineBody(this.source, this.render, {super.key});
  final Reading source;
  final Widget Function(String) render;
  @override
  State<InlineBody> createState() => _InlineBodyState();
}

class _InlineBodyState extends State<InlineBody> with WidgetsBindingObserver {
  late BodyRead job;
  ScrollPosition? position;
  ModalRoute<dynamic>? route;
  Timer? timer;
  int serial = 0;
  bool queued = false, busy = false, requested = false, selected = false;
  String? issue;
  CheckedBody? shown;
  bool get visible {
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return false;
    if (!mounted || route?.isCurrent != true || !job.current) return false;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return true;
    final rect = MatrixUtils.transformRect(
      box.getTransformTo(viewport),
      box.paintBounds,
    );
    return rect.overlaps(viewport.paintBounds);
  }

  void reset() {
    serial++;
    timer?.cancel();
    timer = null;
    busy = requested = selected = false;
    issue = null;
    final r = widget.source;
    job = BodyRead(r);
    shown = r.bodies.lookup(r.snapshot, r.root);
  }

  @override
  void initState() {
    super.initState();
    reset();
    WidgetsBinding.instance.addObserver(this);
    // A cold Activity may lay out the first frame before its viewport
    // has usable dimensions. Verify again after the initial layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      schedule();
      WidgetsBinding.instance.ensureVisualUpdate();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    route = ModalRoute.of(context);
    final next = Scrollable.maybeOf(context)?.position;
    if (next != position) {
      position?.removeListener(schedule);
      position = next;
      position?.addListener(schedule);
    }
    schedule();
  }

  @override
  void didUpdateWidget(InlineBody old) {
    super.didUpdateWidget(old);
    final r = widget.source;
    if (job.id != r.bodyIdentity ||
        job.epoch != r.bodies.epoch ||
        old.source.side != r.side ||
        old.source.ticket != r.ticket) {
      reset();
    }
    schedule();
  }

  @override
  void didChangeMetrics() => schedule();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      schedule();
      WidgetsBinding.instance.ensureVisualUpdate();
    } else if (mounted && (busy || timer != null)) {
      setState(reset);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    serial++;
    timer?.cancel();
    position?.removeListener(schedule);
    super.dispose();
  }

  void schedule() {
    if (!mounted || queued) return;
    queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      queued = false;
      if (!mounted) return;
      if (!visible) {
        if (busy || timer != null) setState(reset);
        return;
      }
      if (!requested && !busy && !selected && shown?.complete != true) load();
    });
  }

  Future<void> load({bool retry = true}) async {
    if (!visible || busy || selected) return;
    timer?.cancel();
    timer = null;
    final token = ++serial;
    final reader = job;
    bool active() => mounted && serial == token && visible && !selected;
    setState(() {
      busy = requested = true;
      issue = null;
    });
    try {
      final body = await reader.load(active);
      if (active()) {
        shown = body;
        if (body.complete && mounted) BodyComplete().dispatch(context);
      }
    } on BodyInterrupted {
      if (!active()) return;
      shown = reader.source.bodies.lookup(
        reader.source.snapshot,
        reader.source.root,
      );
      issue = '正文未读完';
      if (retry) {
        timer = Timer(const Duration(milliseconds: 600), () {
          timer = null;
          if (active()) load(retry: false);
        });
      }
    } on BodyLimit {
      if (active()) issue = '正文较长，请分段查看';
    } on BodyCancelled {
      if (mounted && serial == token) requested = false;
    } catch (_) {
      if (active()) {
        shown = null;
        issue = '无法核对正文';
      }
    } finally {
      if (mounted && serial == token) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    final files = shown?.files;
    final problem = issue;
    return NotificationListener<ReadingSelection>(
      onNotification: (event) {
        selected = event.active;
        if (selected) {
          serial++;
          timer?.cancel();
          timer = null;
          if (busy) {
            job = BodyRead(widget.source);
            setState(() {
              busy = requested = false;
            });
          }
        } else {
          schedule();
          WidgetsBinding.instance.ensureVisualUpdate();
        }
        return false;
      },
      child: Column(
        crossAxisAlignment: source.root['role'] == 'user'
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          MessagePaths.online(
            source,
            shown?.text ?? source.root['text'],
            widget.render(shown?.text ?? source.root['text']),
            pages: files,
          ),
          if (files != null)
            for (final entry in files.entries)
              if (!source.replyFiles
                  .files(source.root)
                  .any((file) => file.same(entry.key)))
                OutlinedButton.icon(
                  onPressed: () => openReplyFile(
                    context,
                    source,
                    entry.key,
                    body: entry.value,
                  ),
                  icon: Icon(
                    entry.key.image
                        ? Icons.image_outlined
                        : Icons.description_outlined,
                    size: 18,
                  ),
                  label: Text(
                    entry.key.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
          if (busy)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('正在补全正文…'),
            )
          else if (problem != null)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(problem, style: Theme.of(context).textTheme.bodySmall),
                if (problem != '正文较长，请分段查看')
                  TextButton(
                    onPressed: () => load(retry: false),
                    child: const Text('重新读取'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
