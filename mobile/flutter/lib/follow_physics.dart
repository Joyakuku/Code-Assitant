// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.
import 'package:flutter/material.dart';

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

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final offset = owner.restoreOffset;
    owner.restoreOffset = null;
    if (offset != null && pixels != offset) {
      correctPixels(offset);
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
