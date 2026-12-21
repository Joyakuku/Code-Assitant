import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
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
    canAnimate =
        (_active &&
            row['turnStatus'] == 'inProgress' &&
            (prior == null || sameReader)) ||
        (!snapshot.active &&
            row['turnStatus'] == 'completed' &&
            wasLive &&
            sameReader &&
            prior == _last);
    return sameReader &&
        wasLive &&
        prior != null &&
        prior.$2 == turn &&
        turn.isNotEmpty &&
        prior.$3 != key &&
        prior.$3.isNotEmpty &&
        messages.length >= 2 &&
        messages[messages.length - 2]['key'] == prior.$3 &&
        snapshot.active &&
        snapshot.turn == turn;
  }
}

bool liveCandidate(Json row) =>
    row['role'] == 'assistant' &&
    str(row['key']).isNotEmpty &&
    !['', 'history'].contains(str(row['turnId'])) &&
    ['inProgress', 'completed'].contains(row['turnStatus']) &&
    ![
      'plan',
      'loading',
      'placeholder',
      'contextCompaction',
    ].contains(row['kind']) &&
    row['interaction'] != 'response' &&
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

class _StreamingProseState extends State<StreamingProse> {
  String? pendingDisplay;
  String? selected;
  String get visible => pendingDisplay ?? widget.text;

  void release() {
    if (mounted && selected != null) setState(() => selected = null);
  }

  bool enabled = false;
  int _line = 0, _scanned = 0, _sealed = 0;
  String _fence = '';
  void finish() {
    pendingDisplay = null;
    _line = _scanned = _sealed = 0;
    _fence = '';
  }

  // Only complete lines participate in the scanner. A partial line can be
  // revised into a fence, list item or table header by the next fragment.
  static final opening = RegExp(r'^ {0,3}([\x60]{3,}|~{3,})');
  static final closing = RegExp(r'^ {0,3}([\x60]+|~+)[ \t]*$');

  void append(String previous) {
    if (!enabled || widget.row['turnStatus'] != 'inProgress') {
      finish();
      return;
    }
    final text = widget.text;
    for (
      var end = text.indexOf('\n', _scanned);
      end >= 0;
      end = text.indexOf('\n', _line)
    ) {
      final line = text.substring(_line, end).trimRight();
      _line = end + 1;
      if (_fence.isNotEmpty) {
        final match = closing.firstMatch(line)?[1];
        if (match != null &&
            match[0] == _fence[0] &&
            match.length >= _fence.length) {
          _fence = '';
          _sealed = _line;
        }
      } else if (line.isEmpty) {
        _sealed = _line;
      } else {
        _fence = opening.firstMatch(line)?[1] ?? '';
      }
    }
    _scanned = text.length;
    final retained = pendingDisplay ?? previous;
    pendingDisplay = _sealed > retained.length
        ? text.substring(0, _sealed)
        : retained;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    enabled =
        TickerMode.of(context) && (ModalRoute.isCurrentOf(context) ?? true);
    if (enabled && widget.arrival && widget.follow && _scanned == 0) append('');
    if (!enabled) {
      selected = null;
      finish();
    }
  }

  @override
  void didUpdateWidget(StreamingProse oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.follow ||
        !widget.text.startsWith(selected ?? '') ||
        [
          'turnId',
          'key',
          'phase',
        ].any((k) => widget.row[k] != oldWidget.row[k])) {
      selected = null;
    }
    if (!widget.follow ||
        !oldWidget.follow ||
        !liveCandidate(widget.row) ||
        !liveCandidate(oldWidget.row) ||
        oldWidget.row['turnStatus'] != 'inProgress' ||
        [
          'turnId',
          'key',
          'phase',
        ].any((k) => widget.row[k] != oldWidget.row[k]) ||
        !widget.text.startsWith(oldWidget.text)) {
      finish();
    } else if (widget.text != oldWidget.text) {
      append(oldWidget.text);
    } else if (widget.row['turnStatus'] == 'completed') {
      finish();
    }
  }

  @override
  void dispose() {
    finish();
    super.dispose();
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
            child: widget.render(held ?? visible),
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

// Layout reserves the real paragraph height before the follow physics runs.
// A ticker only samples the nearest viewport while an arrival is pending.
class ParagraphReveal extends StatefulWidget {
  const ParagraphReveal({super.key, required this.child, required this.order});
  final Widget child;
  final int order;
  @override
  State<ParagraphReveal> createState() => _ParagraphRevealState();
}

class _ParagraphRevealState extends State<ParagraphReveal>
    with SingleTickerProviderStateMixin {
  late final animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
  );
  int frames = 0;
  bool started = false;
  Duration? settled;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context) ||
        !TickerMode.of(context) ||
        !(ModalRoute.isCurrentOf(context) ?? true)) {
      animation.value = 1;
    } else if (!started) {
      started = true;
      WidgetsBinding.instance.addPostFrameCallback(waitForLayout);
    }
  }

  void waitForLayout(Duration time) {
    if (!mounted || animation.isCompleted) return;
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null ||
        ++frames > 120 ||
        position.userScrollDirection != ScrollDirection.idle) {
      animation.value = 1;
      return;
    }
    if (!position.hasContentDimensions ||
        position.extentAfter > 0.5 ||
        position.isScrollingNotifier.value) {
      settled = null;
    } else {
      settled ??= time;
      if (time - settled! >=
          Duration(milliseconds: widget.order.clamp(0, 5) * 80)) {
        animation.forward();
        return;
      }
    }
    WidgetsBinding.instance.addPostFrameCallback(waitForLayout);
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  void dispose() {
    animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: animation.drive(Tween(begin: .64, end: 1.0)),
    child: widget.child,
  );
}
