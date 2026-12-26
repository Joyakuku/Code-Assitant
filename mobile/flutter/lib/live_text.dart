import 'package:flutter/material.dart';
import 'follow_physics.dart';
import 'paragraph_playback.dart';
import 'gateway.dart';
import 'transport.dart';

// The list, not a recycled cell, decides whether the latest row is new.
class TailTracker {
  (String, String, String)? _last;
  bool canAnimate = false;
  bool _active = false;
  int? _ticket;
  bool update(Snapshot snapshot, List<Json> messages, int ticket) {
    final sameSession = _ticket == ticket;
    _ticket = ticket;
    final wasLive = _active;
    final wasAnimating = canAnimate;
    _active = false;
    canAnimate = false;
    final prior = _last;
    final row = messages.lastOrNull;
    if (row == null) {
      _last = null;
      return false;
    }
    final key = str(row['key']), turn = str(row['turnId']);
    _last = (snapshot.binding, turn, key);
    _active = turn.isNotEmpty && snapshot.active && snapshot.turn == turn;
    final sameReader = sameSession && prior?.$1 == snapshot.binding;
    final appended =
        sameReader &&
        wasLive &&
        prior != null &&
        prior.$2 == turn &&
        turn.isNotEmpty &&
        prior.$3 != key &&
        prior.$3.isNotEmpty &&
        messages.length >= 2 &&
        messages[messages.length - 2]['key'] == prior.$3;
    // A live turn sometimes supplies its entire final message in one
    // snapshot. Only the witnessed append can start it. Later rebuilds may
    // finish that cursor but must never start the message a second time.
    final completed =
        !snapshot.active &&
        row['turnStatus'] == 'completed' &&
        liveCandidate(row);
    canAnimate =
        (_active &&
            row['turnStatus'] == 'inProgress' &&
            (prior == null || sameReader)) ||
        (completed &&
            (appended ||
                sameReader && prior == _last && (wasLive || wasAnimating)));
    return appended && (_active || completed);
  }
}

bool liveCandidate(Json row) =>
    row['role'] == 'assistant' &&
    str(row['key']).isNotEmpty &&
    !['', 'history'].contains(str(row['turnId'])) &&
    ['inProgress', 'completed'].contains(row['turnStatus']) &&
    !(row['turnStatus'] == 'inProgress' &&
        const [
          'completed',
          'failed',
          'interrupted',
          'cancelled',
          'canceled',
          'stopped',
        ].contains(row['status'])) &&
    ![
      'plan',
      'loading',
      'placeholder',
      'contextCompaction',
    ].contains(row['kind']) &&
    row['interaction'] != 'response' &&
    // A pending question can keep its turn open until the reader answers.
    row['interaction'] != 'question' &&
    row['truncated'] != true &&
    row['turnError'] != true &&
    str(row['turnError']).isEmpty &&
    row['turnCompletionKnown'] != false &&
    rows(row['attachments']).isEmpty;

// Do not animate a prefix that could change the Markdown parse. Plain
// paragraphs after a closed code fence are independent of the fence.
int plainTail(String source) {
  if (source.isEmpty || source.length > 65536) return -1;
  final start = source.lastIndexOf('\n\n');
  final from = start < 0 ? 0 : start + 2;
  final text = source.substring(from);
  if (text.length > 8192 ||
      text.trim().isEmpty ||
      RegExp(
        r'[\x60$|*~\[\]<>\\_&\r\n#]|^(?:\s|[-+=]|\d+[.)]\s)|://|www\.|@',
      ).hasMatch(text)) {
    return -1;
  }
  if (from > 0) {
    final head = source.substring(0, from);
    if (head.contains('~~~') || head.contains(r'$$') || head.contains(r'\[')) {
      return -1;
    }
    var open = false;
    for (final line in head.split('\n')) {
      if (!line.contains('`')) continue;
      if (open) {
        if (RegExp(r'^```[ \t]*$').hasMatch(line)) open = false;
      } else if (RegExp(r'^```[^`]*$').hasMatch(line)) {
        open = true;
      } else {
        return -1;
      }
    }
    if (open || head.contains(r'\(') || head.contains(r'$')) return -1;
    if (head.contains('[') || head.contains('<') || head.contains('    ')) {
      return -1;
    }
  }
  return from;
}

class StreamingProse extends StatefulWidget {
  const StreamingProse({
    super.key,
    required this.row,
    required this.text,
    required this.follow,
    required this.arrival,
    required this.render,
  });
  final Json row;
  final String text;
  final bool follow, arrival;
  final Widget Function(String) render;
  @override
  State<StreamingProse> createState() => _StreamingProseState();
}

class _StreamingProseState extends State<StreamingProse>
    with SingleTickerProviderStateMixin {
  String? selected;
  bool enabled = false, motion = false, firstLayout = true;
  ReadingScrollController? reader;
  ParagraphCursor? cursor;
  int reservation = 0;
  // Only boundaries of already mounted Markdown blocks. Nothing is queued
  // as a String or Widget, and no stale file opener passes between frames.
  final starts = <int>[0];
  AnimationController? _fade;
  AnimationController get fade => _fade ??= AnimationController(vsync: this);

  String get visible =>
      widget.text.substring(0, cursor?.shown ?? widget.text.length);
  void release() {
    if (mounted && selected != null) setState(() => selected = null);
  }

  void skip() {
    if (mounted && cursor != null) setState(finish);
  }

  void finish() {
    if (cursor case final c?) reader?.playback.detach(c);
    cursor = null;
    reservation++;
    _fade?.stop();
  }

  void advance(int previous) {
    final playback = reader?.playback;
    final c = cursor ??= ParagraphCursor(previous);
    final complete = widget.row['turnStatus'] == 'completed';
    final animate = motion && playback != null;
    if (animate) playback.attach(c, skip, remeasure);
    final waiting = c.entering != null;
    c.advance(widget.text, complete: complete, animate: animate);
    playback?.sync();
    if (c.entering case final start?) {
      if (waiting) return;
      if (start > starts.last &&
          widget.text.substring(starts.last, start).trim().isNotEmpty) {
        starts.add(start);
      }
      reserve(c);
    } else if (complete) {
      finish();
    }
  }

  // The existing follow activity owns all scrolling. Begin fading only
  // after two layouts agree on the measured end and the viewport is idle.
  void remeasure() {
    if (_fade?.isAnimating != true || cursor == null) return;
    fade.stop();
    reserve(cursor!, resume: true);
  }

  void reserve(ParagraphCursor c, {bool resume = false}) {
    final ticket = ++reservation;
    if (!resume) {
      fade.duration =
          c.catchingUp(
            widget.text,
            complete: widget.row['turnStatus'] == 'completed',
          )
          ? const Duration(milliseconds: 90)
          : const Duration(milliseconds: 160);
      fade.value = 0;
    }
    (double, double, Size?)? previous;
    void settled(Duration _) {
      if (!mounted || reservation != ticket) return;
      final view = reader;
      if (view == null ||
          !view.hasClients ||
          view.playback.current != c ||
          !view.mayFollow()) {
        skip();
        return;
      }
      final p = view.position;
      if (!p.hasContentDimensions ||
          p.extentAfter > .5 ||
          p.isScrollingNotifier.value) {
        previous = null;
        if (p.hasContentDimensions && !p.isScrollingNotifier.value) {
          view.onGrowth?.call();
        }
      } else {
        final layout = (p.maxScrollExtent, p.viewportDimension, context.size);
        if (layout == previous) {
          fade.forward().then((_) {
            if (!mounted || reservation != ticket) return;
            setState(() {
              c.entering = null;
              advance(c.shown);
            });
          });
          return;
        }
        previous = layout;
      }
      WidgetsBinding.instance.addPostFrameCallback(settled);
      WidgetsBinding.instance.scheduleFrame();
    }

    WidgetsBinding.instance.addPostFrameCallback(settled);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = ReadingScrollController.of(context);
    if (reader != owner) finish();
    reader = owner;
    enabled =
        TickerMode.of(context) && (ModalRoute.isCurrentOf(context) ?? true);
    motion =
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.accessibleNavigationOf(context);
    if (!enabled) {
      selected = null;
      finish();
    } else if (!motion && cursor?.entering != null) {
      finish();
    } else if (firstLayout &&
        widget.arrival &&
        widget.follow &&
        cursor == null &&
        liveCandidate(widget.row)) {
      advance(0);
    }
    firstLayout = false;
  }

  @override
  void didUpdateWidget(StreamingProse oldWidget) {
    super.didUpdateWidget(oldWidget);
    final revised =
        [
          'turnId',
          'key',
          'phase',
        ].any((k) => widget.row[k] != oldWidget.row[k]) ||
        !widget.text.startsWith(oldWidget.text);
    if (revised) {
      selected = null;
      starts.length = 1;
    }
    if (widget.follow) selected = null;
    final sealing = widget.row['turnStatus'] == 'completed';
    if (revised ||
        !enabled ||
        !widget.follow ||
        !oldWidget.follow ||
        !liveCandidate(widget.row) ||
        !liveCandidate(oldWidget.row) ||
        (oldWidget.row['turnStatus'] != 'inProgress' &&
            (!sealing || oldWidget.text != widget.text))) {
      finish();
    } else if (widget.text != oldWidget.text ||
        (sealing && oldWidget.row['turnStatus'] != 'completed')) {
      advance(oldWidget.text.length);
    }
  }

  @override
  void dispose() {
    finish();
    _fade?.dispose();
    super.dispose();
  }

  Widget blocks(String value) {
    final entering = cursor?.entering;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, start) in starts.indexed)
          if (start <= value.length)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 12),
              child: _ParagraphSlot(
                opacity: entering != null && i == starts.length - 1
                    ? fade
                    : null,
                child: widget.render(
                  value.substring(
                    start,
                    i + 1 < starts.length ? starts[i + 1] : value.length,
                  ),
                ),
              ),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // SelectableText replaces its controller whenever its span changes.
    // Keep the selected span mounted while a plain suffix arrives.
    final held = selected;
    final extra = held == null ? '' : widget.text.substring(held.length);
    final safeSuffix =
        extra.length <= 8192 &&
        extra.trim().isNotEmpty &&
        plainTail(held ?? '') >= 0 &&
        extra
            .split('\n\n')
            .where((p) => p.trim().isNotEmpty)
            .every((p) => plainTail(p.trimLeft()) == 0);
    return Focus(
      canRequestFocus: false,
      onFocusChange: (focused) {
        if (!focused) release();
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          NotificationListener<ReadingSelection>(
            onNotification: (event) {
              if (event.active) {
                selected ??= visible;
                finish();
              } else {
                release();
              }
              return false;
            },
            child: blocks(held ?? visible),
          ),
          if (extra.trim().isNotEmpty)
            if (safeSuffix)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: widget.render(extra),
              )
            else
              SelectableText(
                extra,
                onSelectionChanged: (v, _) =>
                    ReadingSelection.changed(context, v),
              ),
        ],
      ),
    );
  }
}

// Selection callbacks cover Markdown, fenced code and user bubbles. The
// text editor is outside this subtree and must never pause the timeline.
class ReadingSelection extends Notification {
  ReadingSelection(this.active);
  final bool active;
  static void changed(BuildContext context, TextSelection selection) {
    if (context.mounted) {
      ReadingSelection(
        selection.isValid && !selection.isCollapsed,
      ).dispatch(context);
    }
  }
}

// Leave the parser mounted when the next paragraph starts. In particular
// there must be no selectable, tappable or spoken invisible content.
class _ParagraphSlot extends StatelessWidget {
  const _ParagraphSlot({required this.opacity, required this.child});
  final Animation<double>? opacity;
  final Widget child;
  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: opacity != null,
    child: ExcludeSemantics(
      excluding: opacity != null,
      child: FadeTransition(
        opacity: opacity ?? kAlwaysCompleteAnimation,
        child: child,
      ),
    ),
  );
}
