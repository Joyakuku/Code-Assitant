import 'turn_page.dart' show PlanList;
import 'turn_review.dart' show planSource, planSteps;
import 'chat_timeline.dart';
import 'conversation.dart' show ChatBody;
import 'live_text.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'reading.dart';
import 'workbench.dart' show ReadingRecovery;
import 'passive_scope.dart' show safeDetail;
import 'activity_sections.dart';
import 'activity_copy.dart';
import 'transport.dart';

part 'process_frames.dart';

bool _emptySummary(TimelineSegment part) =>
    part.items.every((r) => isReasoning(r) && str(r['text']).trim().isEmpty);

String _warning(TimelineSegment part) =>
    part.items.map(processWarning).where((s) => s.isNotEmpty).firstOrNull ?? '';

String processWarning(Json r) {
  final state = r['status'], alert = r['processAlert'];
  if (alert == 'approval' ||
      ['pendingApproval', 'waitingForApproval'].contains(state)) {
    return '审批记录';
  }
  if (alert == 'failed' ||
      r['role'] == 'error' ||
      ['failed', 'errored', 'error'].contains(state)) {
    return '有失败步骤';
  }
  if (alert != null || ['cancelled', 'interrupted'].contains(state)) {
    return '请核对执行状态';
  }
  return '';
}

class InlineProcess extends StatefulWidget {
  const InlineProcess(
    this.reading,
    this.details, {
    required this.turnOpen,
    this.frames,
    this.follow = false,
    this.arrival = false,
    super.key,
  });
  final Reading reading;
  final VoidCallback details;
  final bool turnOpen, follow, arrival;
  final ProcessFrames? frames;
  @override
  State<InlineProcess> createState() => _InlineProcessState();
}

class _InlineProcessState extends State<InlineProcess> {
  Reading get reading => widget.reading;
  Json get root => reading.root;
  bool get live =>
      root['turnStatus'] == 'inProgress' &&
      reading.snapshot.active &&
      str(root['turnId']).isNotEmpty &&
      root['turnId'] == reading.snapshot.turn &&
      reading.messages.lastOrNull?['turnId'] == root['turnId'];
  bool get automatic =>
      root['turnStatus'] != null &&
      (live || root['processAlert'] != 'approval') &&
      root['processCount'] is int &&
      root['processCount'] > 0 &&
      root['processCount'] != root['reasoningCount'] &&
      root['processCursor'] == root['key'] &&
      str(root['version']).isNotEmpty;
  bool? choice;
  bool get open => choice ?? widget.turnOpen;
  bool get wanted => open || automatic && (choice == null || steps != null);
  final expanded = <String, bool>{};
  _ProcessFrame? frame;

  void restoreFrame() {
    frame = widget.frames?._find(reading.snapshot.binding, root);
    final previous = frame;
    if (previous == null || previous.turnOpen != widget.turnOpen) {
      frame = null;
      return;
    }
    choice = previous.choice;
    for (final entry in previous.slots.entries) {
      if (entry.value.label.isNotEmpty) {
        expanded[entry.key] = entry.value.expanded;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    restoreFrame();
  }

  // Complete commentary needs no paging, detail callbacks or file grants.
  // Keep its display subtree local to this mounted process group.
  final _comments = <String, ({ChatBody body, Arrival view})>{};
  List<TimelineSegment> segments = [];
  bool stale = false;
  String? arriving;
  List<Json>? steps;
  bool failed = false, loading = false, queued = false, inFlight = false;
  int revision = 0;
  Timer? timer;
  final clock = Stopwatch()..start();
  int lastStart = -600;
  ScrollPosition? position;
  ModalRoute<dynamic>? route;
  bool get visible {
    if (!mounted ||
        route?.isCurrent != true ||
        !reading.current ||
        reading.w.suspended ||
        reading.w.pickerPaused) {
      return false;
    }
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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _summaries.clear();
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
  void didUpdateWidget(InlineProcess old) {
    super.didUpdateWidget(old);
    final before = old.reading;
    final changedPage =
        before.snapshot.wire['sourceVersion'] !=
        reading.snapshot.wire['sourceVersion'];
    final sameScope =
        (reading.mainChat && before.mainChat ||
            reading.side != null &&
                reading.side == before.side &&
                reading.side!.current &&
                !reading.side!.invalid &&
                samePayload(
                  before.snapshot.meta['attachedParent'],
                  reading.snapshot.meta['attachedParent'],
                ) &&
                before.snapshot.meta['temporary'] ==
                    reading.snapshot.meta['temporary']) &&
        RegExp(r'^process-[a-f0-9]{24}$').hasMatch(str(root['key'])) &&
        [before, reading].every(
          (r) =>
              r.root['processCursor'] == r.root['key'] &&
              str(r.root['turnId']).isNotEmpty &&
              str(r.root['version']).isNotEmpty &&
              r.snapshot.wire['gaps'] != true &&
              r.snapshot.wire['hasNewer'] != true &&
              (r.mainChat
                  ? safeDetail(r.snapshot, r.snapshot.wire)
                  : r.snapshot.meta['readable'] != false &&
                        r.snapshot.access['readable'] != false &&
                        r.snapshot.wire['readable'] != false &&
                        obj(r.snapshot.meta['attachedParent'])['id'] ==
                            r.side!.thread.parent.id),
        );
    if (before.snapshot.binding != reading.snapshot.binding ||
        before.ticket != reading.ticket ||
        before.auxiliary != reading.auxiliary ||
        before.side != reading.side ||
        changedPage && !sameScope ||
        before.root['turnId'] != root['turnId'] ||
        before.root['key'] != root['key']) {
      expanded.clear();
      choice = null;
      lastStart = -600;
      discard();
      restoreFrame();
    } else if (before.root['version'] != root['version'] ||
        before.root['turnStatus'] != root['turnStatus'] ||
        old.turnOpen != widget.turnOpen ||
        before.root['processCount'] != root['processCount'] ||
        changedPage && (loading || failed) ||
        before.snapshot.active != reading.snapshot.active && !sameScope ||
        before.auxiliary != null && before.snapshot != reading.snapshot) {
      final retain =
          (sameScope || !changedPage) &&
          before.snapshot.meta['attachedParent']?.toString() ==
              reading.snapshot.meta['attachedParent']?.toString() &&
          reading.snapshot.meta['readable'] != false &&
          reading.snapshot.access['readable'] != false;
      discard(retain: retain);
    }
    schedule();
  }

  void discard({bool retain = false}) {
    revision++;
    timer?.cancel();
    timer = null;
    stale = true;
    arriving = null;
    frame = null;
    if (!retain) {
      steps = null;
      segments = [];
      _comments.clear();
      _summaries.clear();
    }
    failed = loading = false;
  }

  @override
  void dispose() {
    position?.removeListener(schedule);
    discard();
    clock.stop();
    super.dispose();
  }

  void schedule() {
    if (queued || !mounted || steps != null && !stale && !loading) return;
    queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      queued = false;
      if (!mounted) return;
      if (!visible || !wanted) {
        if (loading || timer != null) setState(() => discard(retain: true));
        return;
      }
      if (steps != null && !stale || failed || inFlight || timer != null) {
        return;
      }
      // A live main-chat group follows the session feed's steady cadence.
      final interval = reading.mainChat && live ? 140 : 180;
      final delay = lastStart + interval - clock.elapsedMilliseconds;
      if (delay <= 0) {
        load();
      } else {
        timer = Timer(Duration(milliseconds: delay), () {
          timer = null;
          load();
        });
      }
    });
  }

  Future<void> load() async {
    if (!visible || !wanted || inFlight) return;
    inFlight = true;
    final token = ++revision, source = reading;
    lastStart = clock.elapsedMilliseconds;
    loading = true;
    if (failed) setState(() => failed = false);
    try {
      bool active() =>
          mounted && token == revision && visible && source.current;
      final result = await collectProcess(source, steps ?? const [], active);
      if (!active()) return;
      final old = steps?.lastOrNull;
      final parts = TimelineSegment.split(result);
      arriving =
          live &&
              widget.follow &&
              parts.isNotEmpty &&
              (old == null
                  ? widget.arrival
                  : result.length > steps!.length &&
                        result[steps!.length - 1]['key'] == old['key'] &&
                        parts.last.key != segments.last.key)
          ? parts.last.key
          : null;
      steps = result;
      segments = parts;
      if (source.mainChat) {
        source.w.screenComments(
          source.ticket,
          source.snapshot.binding,
          source.root,
          result,
        );
      }
      final kept = parts.map((p) => p.key).toSet();
      _comments.removeWhere((k, _) => !kept.contains(k));
      _summaries.removeWhere((k, _) => !kept.contains(k));
      expanded.removeWhere((k, _) => !kept.contains(k));
      frame = widget.frames?._save(
        source,
        parts,
        choice,
        widget.turnOpen,
        expanded,
      );
      stale = false;
    } catch (_) {
      if (mounted && token == revision && visible) failed = true;
    } finally {
      inFlight = false;
      if (mounted && token == revision) {
        setState(() => loading = false);
      } else if (mounted && wanted) {
        // Coalesce updates while an older read drains, even when manually open.
        schedule();
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    }
  }

  void toggle([TimelineSegment? part]) {
    ReadingSelection(true).dispatch(context);
    setState(() {
      if (part != null) {
        expanded[part.key] = !(expanded[part.key] ?? open);
        frame?.slots[part.key]?.expanded = expanded[part.key]!;
      } else {
        choice = !open;
        if (!open) discard();
      }
    });
    if (open && steps == null && !loading) {
      timer?.cancel();
      timer = null;
      load();
    }
  }

  Widget summary(
    String label,
    bool shown,
    VoidCallback tap, {
    String warning = '',
  }) {
    return _ProcessHeader(
      label,
      shown,
      warning: warning,
      tap: tap,
      onTap: segments.isEmpty ? widget.details : tap,
      details: () => widget.details(),
    );
  }

  // A verified, closed group carries no body or action callback that
  // depends on a page version. Keep its element when only a later group grew.
  final _summaries = <String, (String, String, Widget)>{};
  Widget groupHeader(
    TimelineSegment part,
    String label,
    bool visible,
    String warning,
  ) {
    if (_emptySummary(part)) {
      return _ProcessHeader(
        label,
        false,
        warning: warning,
        empty: true,
        onTap: widget.details,
        details: widget.details,
      );
    }
    final cached = _summaries[part.key];
    if (!visible &&
        cached != null &&
        cached.$1 == label &&
        cached.$2 == warning) {
      return cached.$3;
    }
    final header = summary(
      label,
      visible,
      () => toggle(part),
      warning: warning,
    );
    if (!visible) _summaries[part.key] = (label, warning, header);
    return header;
  }

  Widget step(Json row) =>
      _Step(reading, row, disabled: stale, key: ValueKey(row['key']));

  Widget segment(TimelineSegment part) {
    final item = part.items.first;
    if (part.kind == TimelineKind.commentary && item['truncated'] != true) {
      final cached = _comments[part.key];
      final follow = widget.follow && live && part == segments.last;
      final size = reading.w.preferences.fontSize.toDouble();
      final animate = arriving == part.key;
      if (cached != null &&
          cached.view.animate == animate &&
          cached.body.fontSize == size &&
          cached.body.follow == follow &&
          samePayload(cached.body.row, item)) {
        return cached.view;
      }
      final body = ChatBody(
        row: item,
        text: str(item['text']),
        follow: follow,
        arrival: false,
        fontSize: size,
      );
      final view = Arrival(
        key: ValueKey(part.key),
        animate: animate,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: body,
        ),
      );
      _comments[part.key] = (body: body, view: view);
      return view;
    }
    _comments.remove(part.key);
    final visible = !_emptySummary(part) && (expanded[part.key] ?? open);
    final warning = _warning(part);
    final prose = part.kind == TimelineKind.commentary;
    final response = part.kind == TimelineKind.response;
    final group = part.kind == TimelineKind.activities;
    final label = group ? part.summary : '';
    final plan = part.kind == TimelineKind.plan && planSteps(item).isNotEmpty;
    final prefs = reading.w.preferences;
    return Arrival(
      key: ValueKey(part.key),
      animate: arriving == part.key,
      child: group
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                groupHeader(part, label, visible, warning),
                if (visible)
                  Padding(
                    padding: const EdgeInsets.only(left: 24, right: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (part.items.length > 8)
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight:
                                  MediaQuery.sizeOf(context).height * .48,
                            ),
                            child: ListView.builder(
                              key: PageStorageKey((
                                reading.snapshot.binding,
                                root['turnId'],
                                part.key,
                              )),
                              primary: false,
                              padding: EdgeInsets.zero,
                              itemCount: part.items.length,
                              itemBuilder: (_, index) =>
                                  step(part.items[index]),
                            ),
                          )
                        else
                          for (final row in part.items) step(row),
                      ],
                    ),
                  ),
              ],
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (plan) PlanList(item),
                  if (response)
                    Text('已回答', style: Theme.of(context).textTheme.labelMedium),
                  if (prose)
                    _Comment(
                      reading,
                      item,
                      widget.details,
                      frame: frame,
                      active: !stale,
                      follow: widget.follow && live && part == segments.last,
                      key: ValueKey((item['turnId'], item['key'])),
                    )
                  else if (!plan || item['role'] == 'assistant')
                    SelectableText(
                      str(item['text']),
                      style: TextStyle(
                        fontSize: prefs.fontSize.toDouble(),
                        height: 1.55,
                      ),
                      onSelectionChanged: (v, _) =>
                          ReadingSelection.changed(context, v),
                    ),
                  if (!prose && item['truncated'] == true)
                    TextButton(
                      onPressed: () => widget.details(),
                      child: const Text('查看完整执行记录'),
                    ),
                ],
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final warning = processWarning(root), title = str(root['title']);
    final count = root['processCount'];
    final pure = count is int && count > 0 && count == root['reasoningCount'];
    final label = pure
        ? '思考摘要'
        : title.isEmpty
        ? '查看执行过程'
        : title;
    final size = reading.w.preferences.fontSize.toDouble();
    final dimensions = _Slot.geometry(context, size);
    final previous = segments.isEmpty && wanted && frame != null
        ? widget.frames?.preview(context, reading.snapshot.binding, root, size)
        : null;
    final cached =
        previous == null &&
            segments.isEmpty &&
            wanted &&
            reading.mainChat &&
            !failed
        ? reading.w.resumedComments(
            reading.ticket,
            reading.snapshot.binding,
            root,
          )
        : const <Json>[];
    return _PaintObserver(
      onPaint: schedule,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (previous != null)
            previous
          else if (segments.isEmpty && cached.isNotEmpty)
            ProcessComments(cached, reading.w.preferences.fontSize.toDouble())
          else if (segments.isEmpty)
            summary(label, open, toggle, warning: warning)
          else ...[
            if (widget.turnOpen && !pure && title.isNotEmpty && title != '执行过程')
              _MeasureSlot(
                frame?.heading,
                dimensions,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 6, 18, 0),
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ),
              ),
            for (final part in segments)
              _MeasureSlot(
                frame?.slots[part.key],
                dimensions,
                key: ValueKey(part.key),
                child: segment(part),
              ),
          ],

          if (failed)
            TextButton.icon(
              onPressed: load,
              icon: const Icon(Icons.refresh),
              label: const Text('重新读取过程'),
            ),
        ],
      ),
    );
  }
}

// These verified paragraphs contain no commands or private process results.
// Keep them visible until the complete process digest has been checked.
class ProcessComments extends StatelessWidget {
  const ProcessComments(this.comments, this.fontSize, {super.key});
  final List<Json> comments;
  final double fontSize;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final row in comments)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: ChatBody(
            row: row,
            text: str(row['text']),
            fontSize: fontSize,
            follow: false,
            arrival: false,
            key: ValueKey(row['key']),
          ),
        ),
    ],
  );
}

class _Step extends StatelessWidget {
  const _Step(this.reading, this.row, {required this.disabled, super.key});
  final Reading reading;
  final Json row;
  final bool disabled;
  @override
  Widget build(BuildContext context) {
    final warning = processWarning(row);
    final prefs = reading.w.preferences;
    final parts = activityFragments(row);
    final activity = row['role'] == 'activity';
    final caption = str(row['title'] ?? row['toolName'] ?? row['kind']);
    if (isReasoning(row)) {
      final text = str(row['text']);
      if (text.trim().isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: SelectableText(
          row['truncated'] == true ? '$text…' : text,
          onSelectionChanged: (v, _) => ReadingSelection.changed(context, v),
          style: TextStyle(fontSize: prefs.fontSize.toDouble(), height: 1.55),
        ),
      );
    }
    Widget body(String text) => SelectableText(
      text,
      onSelectionChanged: (v, _) => ReadingSelection.changed(context, v),
      style: TextStyle(fontFamily: activity ? 'monospace' : null, height: 1.45),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  [
                    caption.isEmpty ? '步骤' : caption,
                    if (warning.isNotEmpty) warning,
                  ].join(' · '),
                  style: TextStyle(
                    color: warning.isEmpty
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
              if (!disabled && ActivityText(row).choices.isNotEmpty)
                Flexible(flex: 2, child: ActivityCopy(reading, row)),
            ],
          ),
          if (planSource(row)) PlanList(row),
          if (parts != null)
            for (final part in parts.entries)
              if (part.key == ActivityPart.input
                  ? prefs.expandInput
                  : prefs.expandOutput)
                body(part.value)
              else
                Text(part.key == ActivityPart.input ? '输入已收起' : '输出已收起')
          else if (activity && (!prefs.expandInput || !prefs.expandOutput))
            const Text('工具内容已收起')
          else if (str(row['text']).isNotEmpty)
            body(row['text']),
        ],
      ),
    );
  }
}

class _Comment extends StatefulWidget {
  const _Comment(
    this.source,
    this.item,
    this.details, {
    required this.frame,
    required this.active,
    required this.follow,
    super.key,
  });
  final Reading source;
  final Json item;
  final VoidCallback details;
  final bool active, follow;
  final _ProcessFrame? frame;
  @override
  State<_Comment> createState() => _CommentState();
}

class _CommentState extends State<_Comment> {
  String? full;
  int revision = 0;
  bool failed = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(_Comment old) {
    super.didUpdateWidget(old);
    if (old.item['version'] != widget.item['version'] ||
        old.item['text'] != widget.item['text'] ||
        old.source.ticket != widget.source.ticket ||
        old.source.snapshot.binding != widget.source.snapshot.binding) {
      full = null;
      failed = false;
      revision++;
      load();
    } else if (widget.active && full != null && old.frame != widget.frame) {
      widget.frame?.complete(widget.item, full!);
    } else if (!old.active && widget.active && full == null) {
      load();
    }
  }

  Future<void> load() async {
    final row = widget.item, source = widget.source;
    if (!widget.active || row['truncated'] != true) return;
    final token = ++revision;
    bool valid() =>
        mounted && token == revision && widget.active && source.current;
    try {
      int offset = 0;
      int? total;
      final text = StringBuffer();
      do {
        if (!valid()) return;
        final page = await source.body(row, offset, total);
        total = page['bodyLength'];
        if (total! > 262144 ||
            page['truncated'] == true ||
            page['gaps'] == true) {
          throw StateError('内容过长或已变化');
        }
        text.write(page['text']);
        offset += str(page['text']).runes.length;
      } while (offset < total);
      if (!text.toString().startsWith(str(row['text']))) {
        throw StateError('正文已变化');
      }
      if (valid()) {
        setState(() => full = text.toString());
        widget.frame?.complete(row, full!);
        if (source.mainChat) {
          source.w.completeScreenComment(
            source.ticket,
            source.root,
            row,
            full!,
          );
        }
      }
    } catch (_) {
      if (valid()) setState(() => failed = true);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ChatBody(
        row: widget.item,
        text:
            full ??
            widget.frame?.slots[widget.item['key']]?.comment?['text'] ??
            str(widget.item['text']),
        follow: widget.follow,
        arrival: false,
        fontSize: widget.source.w.preferences.fontSize.toDouble(),
      ),
      if (failed && full == null)
        TextButton(
          onPressed: () => widget.details(),
          child: const Text('查看完整执行记录'),
        ),
    ],
  );
}

// A cached sliver child can be laid out before it is painted. In particular,
// the first Android frame can still have an empty viewport. Recheck after
// painting, including resizes that do not emit any scroll notification.
class _PaintObserver extends SingleChildRenderObjectWidget {
  const _PaintObserver({required this.onPaint, required super.child});
  final VoidCallback onPaint;
  @override
  _PaintProbe createRenderObject(BuildContext context) => _PaintProbe(onPaint);
  @override
  void updateRenderObject(BuildContext context, _PaintProbe renderObject) {
    renderObject.onPaint = onPaint;
  }
}

class _PaintProbe extends RenderProxyBox {
  _PaintProbe(this.onPaint);
  VoidCallback onPaint;
  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    onPaint();
  }
}

class _ProcessHeader extends StatelessWidget {
  const _ProcessHeader(
    this.label,
    this.shown, {
    required this.warning,
    this.tap,
    this.details,
    this.onTap,
    this.empty = false,
  });
  final bool empty;
  final String label, warning;
  final bool shown;
  final VoidCallback? tap, details, onTap;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      expanded: empty ? null : shown,
      child: InkWell(
        onTap: onTap,
        child: Row(
          children: [
            if (empty)
              const SizedBox(width: 18)
            else
              IconButton(
                tooltip: shown ? '收起过程预览' : '展开过程预览',
                onPressed: tap,
                icon: Icon(
                  shown ? Icons.expand_more : Icons.chevron_right,
                  size: 19,
                ),
              ),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
            if (warning.isNotEmpty)
              Flexible(
                child: Text(
                  warning,
                  style: TextStyle(color: colors.error, fontSize: 12),
                ),
              ),
            IconButton(
              tooltip: '完整详情',
              icon: const Icon(Icons.more_horiz, size: 18),
              onPressed: details,
            ),
          ],
        ),
      ),
    );
  }
}
