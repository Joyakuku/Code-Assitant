// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.
import 'package:flutter/material.dart';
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
    if (isScrolling || velocity != 0 || !follows()) return adjusted;
    // 上一帧之后可能刚追过底(帧后 jumpTo):看当前位置,也看上次记下的。
    final at = newPosition.pixels > oldPosition.pixels
        ? newPosition.pixels
        : oldPosition.pixels;
    if (oldPosition.maxScrollExtent - at > 1 && !glides()) return adjusted;
    if (glides() && newPosition.maxScrollExtent >= at) return adjusted;
    return newPosition.maxScrollExtent;
  }
}

Future<void> glideToEnd(ScrollPosition p) {
  final distance =
      p.extentAfter / p.viewportDimension.clamp(1, double.infinity);
  final ms = (180 + distance * 65).clamp(180, 360).round();
  return p.animateTo(
    p.maxScrollExtent,
    duration: Duration(milliseconds: ms),
    curve: Curves.easeOutCubic,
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
    scroll.restoreOffset = null;
  }

  bool get canFollow => following && !touching && !selectionHold;

  // A layout change can enqueue another follow while an animation is running.
  // Only the latest intent may move this route, and only on its own controller.
  Future<void> followEnd(int ticket, {required bool glide}) async {
    if (!mounted || motion != ticket || !canFollow || !scroll.hasClients) {
      return;
    }
    final position = scroll.position;
    if (position.extentAfter <= .5) return;
    if (!glide || MediaQuery.disableAnimationsOf(context)) {
      position.jumpTo(position.maxScrollExtent);
      return;
    }
    await glideToEnd(position);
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
  double? restoreOffset;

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
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
