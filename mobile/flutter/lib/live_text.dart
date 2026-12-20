import 'dart:async';
import 'package:flutter/material.dart';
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
  Timer? timer;
  String? pendingDisplay;
  String? selected;
  String get visible => pendingDisplay ?? widget.text;

  void release() {
    if (mounted && selected != null) setState(() => selected = null);
  }

  bool enabled = false;
  void finish() {
    timer?.cancel();
    timer = null;
    pendingDisplay = null;
  }

  // Preserve every update in the source. Publish the current suffix together
  // at the first deadline, even if new fragments never stop arriving.
  static final _boundary = RegExp(
    r'\r?\n[ \t]*\r?\n|^(?:```|~~~)[ \t]*\r?\n',
    multiLine: true,
  );

  void append(String previous) {
    final from = previous.length;
    if (!enabled ||
        widget.row['turnStatus'] != 'inProgress' ||
        _boundary
            .allMatches(widget.text, (from - 6).clamp(0, from))
            .any((match) => match.end > from)) {
      finish();
      return;
    }
    pendingDisplay ??= previous;
    timer ??= Timer(const Duration(milliseconds: 80), () {
      if (mounted) setState(finish);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    enabled =
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.accessibleNavigationOf(context) &&
        TickerMode.of(context) &&
        (ModalRoute.isCurrentOf(context) ?? true);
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
