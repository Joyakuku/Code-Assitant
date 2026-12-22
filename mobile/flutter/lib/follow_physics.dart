// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'paragraph_playback.dart';
import 'reading_position.dart';
import 'turn_folding.dart';
import 'transport.dart';

class FollowPhysics extends ScrollPhysics {
  const FollowPhysics(this.follows, {required this.glides, super.parent});

  final bool Function() follows;

  /// A taller list is left for the glide to catch up with. Shorter still lands at once:
  /// a gap at the bottom can't wait.
  final bool Function() glides;

  @override
  FollowPhysics applyTo(ScrollPhysics? ancestor) =>
      FollowPhysics(follows, glides: glides, parent: buildParent(ancestor));

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    final adjusted = super.adjustPositionForNewDimensions(
      oldPosition: oldPosition,
      newPosition: newPosition,
      isScrolling: isScrolling,
      velocity: velocity,
    );
    if (!follows()) return adjusted;
    // Keep the currently painted location through the first layout. Clamping
    // after a shrink still happens here, before an uncovered edge can paint.
    if (glides()) {
      return newPosition.pixels.clamp(
        newPosition.minScrollExtent,
        newPosition.maxScrollExtent,
      );
    }
    return newPosition.maxScrollExtent;
  }
}

// A single driven activity per viewport. A cubic Hermite segment ends at
// rest. Retargeting uses the current velocity rather than restarting a new
// easing curve from every height notification.
class _FollowActivity extends ScrollActivity {
  _FollowActivity(_ReadingPosition p) : super(p) {
    _target(p, Duration.zero);
    _ticker = p.context.vsync.createTicker(_tick)..start();
  }
  late final Ticker _ticker;
  late double _from, _end, _seconds, _slope;
  Duration _since = Duration.zero,
      _last = Duration.zero,
      _clock = Duration.zero;
  @override
  double velocity = 0;
  @override
  bool get shouldIgnorePointer => false;
  @override
  bool get isScrolling => true;

  void _target(_ReadingPosition p, Duration elapsed) {
    _from = p.pixels;
    _end = p.maxScrollExtent;
    _since = elapsed;
    final distance = _end - _from;
    _seconds =
        (.18 + .065 * distance / p.viewportDimension.clamp(1, double.infinity))
            .clamp(.18, .36);
    // Bound the slope to the monotone range even if the new target is closer.
    _slope = distance <= 0 ? 0 : (velocity * _seconds / distance).clamp(0, 3);
  }

  void _tick(Duration elapsed) {
    final p = delegate as _ReadingPosition;
    if (p.extentAfter <= 0 || !p.owner.mayFollow()) {
      p.goIdle();
      return;
    }
    if (_end != p.maxScrollExtent) _target(p, _last);
    // A missed display interval is not a painted frame. A busy renderer
    // must not consume an entire paragraph glide in its first visible tick.
    final dt = (elapsed - _clock).inMicroseconds.clamp(0, 34000);
    _clock = elapsed;
    _last += Duration(microseconds: dt);
    final t = ((_last - _since).inMicroseconds / 1000000 / _seconds).clamp(
      0.0,
      1.0,
    );
    final rest = 1 - t;
    final fraction = t * t * (3 - 2 * t) + _slope * t * rest * rest;
    velocity =
        (_end - _from) * rest * (6 * t + _slope * (1 - 3 * t)) / _seconds;
    final next = (_from + (_end - _from) * fraction).clamp(p.pixels, _end);
    if (p.setPixels(next) != 0 || t >= 1) p.goIdle();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

// Sliver indices on the earlier side count backwards from the pivot.
// The outer key lets Flutter move the existing child across an insertion
// inside one sliver. The inner row GlobalKey handles crossing the pivot.
class ReadingSlivers {
  ReadingSlivers(this.items, this.origin, this.render);
  final List<Json> items;
  final int origin;
  final Widget Function(int) render;
  late final _indices = {
    for (final (i, item) in items.indexed) str(item['key']): i,
  };

  SliverList list({Key? key, bool earlier = false}) => SliverList.builder(
    key: key,
    itemCount: earlier ? origin : items.length - origin,
    findChildIndexCallback: (key) {
      if (key is! ValueKey<String>) return null;
      final index = _indices[key.value];
      if (index == null || (index < origin) != earlier) return null;
      return earlier ? origin - 1 - index : index - origin;
    },
    itemBuilder: (_, i) {
      final at = earlier ? origin - 1 - i : origin + i;
      return KeyedSubtree(
        key: ValueKey(str(items[at]['key'])),
        child: render(at),
      );
    },
  );
}

// Keep one sliver origin per route. Once a drag settles, anchor the list
// at the visible row so a later height change anywhere above it grows away
// from the reader, even when no message key or version changes.
mixin ReadingViewport<T extends StatefulWidget> on State<T> {
  ReadingScrollController get scroll;
  final viewport = GlobalKey();
  final rowKeys = <String, GlobalKey>{};
  List<Json> projected = const [];
  String? pivot;
  bool following = true, selectionHold = false, touching = false;
  bool tailOrigin = false, restoringFirst = false;
  int motion = 0;

  void interruptMotion() {
    motion++;
    scroll.stopFollowing();
    scroll.playback.skip();
    scroll.restoreOffset = null;
  }

  Widget latestShortcut() => Positioned(
    right: 16,
    bottom: 8,
    child: ValueListenableBuilder<bool>(
      valueListenable: scroll.playback.backlog,
      builder: (_, backlog, _) => !backlog
          ? const SizedBox.shrink()
          : IconButton.filledTonal(
              tooltip: '直接看最新',
              onPressed: () {
                interruptMotion();
                final ticket = motion;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && motion == ticket) followEnd(immediate: true);
                });
              },
              icon: const Icon(Icons.keyboard_double_arrow_down),
            ),
    ),
  );

  bool get canFollow => following && !touching && !selectionHold;

  bool _positioned = false;
  bool _motionAllowed = false;
  bool get glide => _positioned && _motionAllowed;
  bool _pending = false;

  void followTail() {
    if (_pending || !canFollow) return;
    _pending = true;
    final ticket = motion;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (mounted && motion == ticket) followEnd();
    });
  }

  void followEnd({bool immediate = false}) {
    if (!mounted || !canFollow || !scroll.hasClients) return;
    final p = scroll.position as _ReadingPosition;
    final animate = glide && !immediate;
    _positioned = true;
    if (p.extentAfter <= .5) return;
    if (!animate) {
      p.jumpTo(p.maxScrollExtent);
    } else {
      p.follow();
    }
  }

  void restorePoint(ReadingPosition point) {
    pivot = point.key;
    tailOrigin = false;
    restoringFirst = true;
    scroll.restoreOffset = point.offset;
  }

  void settleOrigin() {
    if (!mounted ||
        following ||
        selectionHold ||
        touching ||
        !scroll.hasClients ||
        scroll.position.isScrollingNotifier.value ||
        scroll.restoreOffset != null) {
      return;
    }
    final point = visibleRow(viewport, rowKeys, projected);
    if (point == null) return;
    final key = str(projected[point.index]['key']);
    if (key.isEmpty || key == pivot && !tailOrigin && restoringFirst) return;
    setState(() => restorePoint(ReadingPosition(key, '', point.offset)));
  }

  // The visible row always outranks a bookmark. Never replay an older
  // offset when its row was absorbed into a much shorter disclosure.
  ReadingPosition? projectWindow(
    TurnLayout layout, {
    required bool retain,
    ReadingPosition? fallback,
  }) {
    _motionAllowed =
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.accessibleNavigationOf(context) &&
        TickerMode.of(context) &&
        (ModalRoute.isCurrentOf(context) ?? true);
    scroll.onGrowth = followTail;
    scroll.mayFollow = () => mounted && canFollow && _motionAllowed;
    ReadingPosition? kept;
    if (retain &&
        !following &&
        scroll.restoreOffset == null &&
        scroll.hasClients) {
      kept = layout.retainVisible(viewport, rowKeys, projected);
      final point = kept ?? (touching || selectionHold ? null : fallback);
      if (point != null) restorePoint(point);
    }
    projected = layout.items;
    if (layout.hiddenBy[pivot] case final owner?) {
      restorePoint(ReadingPosition.at(owner));
    }
    rowKeys.removeWhere((_, key) => key.currentContext == null);
    return kept;
  }

  int get originIndex {
    final index = projected.indexWhere((m) => m['key'] == pivot);
    final start = index < 0 ? 0 : index;
    if (projected.isNotEmpty) pivot = projected[start]['key'];
    return start;
  }
}

// When a different prefix is delivered, center the slivers on the retained
// message. Consume the within-row offset during layout, before any paint.
class ReadingScrollController extends ScrollController {
  ReadingScrollController({super.initialScrollOffset})
    : super(keepScrollOffset: false);
  final playback = ParagraphPlayback();

  static ReadingScrollController? of(BuildContext context) {
    final p = Scrollable.maybeOf(context)?.position;
    return p is _ReadingPosition ? p.owner : null;
  }

  @override
  void dispose() {
    playback.dispose();
    super.dispose();
  }

  double? restoreOffset;
  VoidCallback? onGrowth;
  bool Function() mayFollow = () => false;

  void stopFollowing() {
    if (hasClients) (position as _ReadingPosition).stopFollowing();
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _ReadingPosition(this, physics, context, oldPosition);
}

class _ReadingPosition extends ScrollPositionWithSingleContext {
  _ReadingPosition(
    this.owner,
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? old,
  ) : super(
        physics: physics,
        context: context,
        oldPosition: old,
        keepScrollOffset: false,
        initialPixels: owner.initialScrollOffset,
      );
  final ReadingScrollController owner;
  int corrections = 0;
  void follow() {
    if (activity is IdleScrollActivity) beginActivity(_FollowActivity(this));
  }

  void stopFollowing() {
    if (activity is _FollowActivity) goIdle();
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final offset = owner.restoreOffset;
    // A re-centred sliver may correct the estimate again when it measures
    // the first child. Keep the requested offset until that pass settles.
    if (offset != null && pixels != offset && corrections < 2) {
      corrections++;
      correctPixels(offset);
      return false;
    }
    corrections = 0;
    owner.restoreOffset = null;
    if (hasContentDimensions && this.maxScrollExtent != maxScrollExtent) {
      owner.playback.remeasure();
    }
    final grew = hasContentDimensions && maxScrollExtent > this.maxScrollExtent;
    final accepted = super.applyContentDimensions(
      minScrollExtent,
      maxScrollExtent,
    );
    if (grew &&
        offset == null &&
        maxScrollExtent > pixels &&
        activity is IdleScrollActivity) {
      owner.onGrowth?.call();
    }
    return accepted;
  }
}
