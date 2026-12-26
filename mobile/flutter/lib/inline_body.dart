import 'message_paths.dart';
import 'quote_reading.dart';
import 'quote_selection.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'body_reader.dart';
import 'reading.dart';
import 'transport.dart';
import 'reply_files.dart';
import 'live_text.dart';

part 'body_window.dart';

class BodyComplete extends Notification {}

class InlineBody extends StatefulWidget {
  const InlineBody(this.source, this.render, {this.quote, super.key});
  final ReadingQuote? quote;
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
  _BodyWindow? window;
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
    final next = BodyRead(r);
    if (window?.identity != displayBodyKey(r.snapshot, r.root) ||
        window?.identity == null ||
        next.id == null ||
        window?.ticket != r.ticket ||
        window?.epoch != next.epoch) {
      window = null;
    } else {
      window!.rebind(next);
    }
    job = next;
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
      final identity = displayBodyKey(r.snapshot, r.root);
      final keepSelection =
          selected &&
          identity != null &&
          old.source.ticket == r.ticket &&
          old.source.side == r.side &&
          old.source.auxiliary == r.auxiliary &&
          job.epoch == r.bodies.epoch &&
          identity == displayBodyKey(old.source.snapshot, old.source.root);
      reset();
      selected = keepSelection;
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
      if (busy || selected) return;
      if (window != null) {
        if (issue == null) unawaited(extendWindow());
      } else if (!requested && shown?.complete != true) {
        load();
      }
    });
  }

  Future<void> extendWindow() async {
    final slices = window;
    if (slices == null || !visible || busy || selected) return;
    final target = slices.prepare();
    if (slices.released) setState(() {});
    if (target == null) return;
    final token = ++serial;
    bool active() => mounted && serial == token && visible && !selected;
    busy = true;
    issue = null;
    try {
      await slices.fetch(job, target, active);
      if (!active()) return;
      if (mounted && slices.complete) BodyComplete().dispatch(context);
      schedule();
    } on BodyCancelled {
      // The pending read belongs to an older view.
    } catch (_) {
      if (active()) issue = '无法核对正文';
    } finally {
      if (mounted && token == serial) setState(() => busy = false);
    }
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
    } on WindowedBody catch (value) {
      if (!active()) return;
      window = _BodyWindow(reader, value.initial);
      schedule();
    } on BodyLimit {
      if (active()) issue = '正文资源超过安全上限';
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
    final retained = shown?.complete == true
        ? null
        : source.bodies.display(source.snapshot, source.root);
    final text = retained?.text ?? shown?.text ?? source.root['text'];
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
          if (window case final slices?)
            ...slices.render(widget)
          else
            MessagePaths.online(
              source,
              text,
              shown?.complete == true &&
                      retained == null &&
                      widget.quote != null
                  ? widget.quote!.wrap(widget.render(text), text)
                  : widget.render(text),
              pages: files,
              preview: retained?.layout,
            ),
          if (problem != null && retained == null && !busy)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(problem, style: Theme.of(context).textTheme.bodySmall),
                if (problem != '正文资源超过安全上限')
                  TextButton(
                    onPressed: () =>
                        window == null ? load(retry: false) : extendWindow(),
                    child: const Text('重新读取'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
