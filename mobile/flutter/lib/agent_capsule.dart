import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'agent_notice.dart';

// A sibling of the reading list. Neither timers nor animation rebuild the
// editor or take part in the scroll extent.
class AgentDock extends StatefulWidget {
  const AgentDock({
    super.key,
    required this.events,
    required this.canPresent,
    required this.open,
    this.shortcut,
  });

  final ValueListenable<List<AgentNotice>> events;
  final bool Function() canPresent;
  final ValueChanged<String?> open;
  final Widget? shortcut;

  @override
  State<AgentDock> createState() => _AgentDockState();
}

class _AgentDockState extends State<AgentDock>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _enter = Duration(milliseconds: 240);
  static const _exit = Duration(milliseconds: 180);
  static const _hold = Duration(seconds: 2);
  final _group = <String, AgentNotice>{};
  late final AnimationController _motion;
  Timer? _until;
  int _epoch = 0;
  bool _exiting = false;
  bool _reduced = false;
  bool _front = true;
  bool _covered = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _covered =
        ModalRoute.isCurrentOf(context) == false || !TickerMode.of(context);
    if (_covered && _group.isNotEmpty) _reset();
  }

  @override
  void initState() {
    super.initState();
    _motion = AnimationController(vsync: this, duration: _enter);
    WidgetsBinding.instance.addObserver(this);
    // Only new batches are announcements. Do not read the last batch here.
    widget.events.addListener(_changed);
  }

  @override
  void didUpdateWidget(AgentDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.events != widget.events) {
      oldWidget.events.removeListener(_changed);
      _reset();
      widget.events.addListener(_changed);
    } else if (_group.isNotEmpty && !widget.canPresent()) {
      _reset();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _front = state == AppLifecycleState.resumed;
    if (!_front) _clear();
  }

  @override
  void dispose() {
    widget.events.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    _reset();
    _motion.dispose();
    super.dispose();
  }

  void _reset() {
    _epoch++;
    _until?.cancel();
    _motion.stop();
    _group.clear();
    _exiting = false;
  }

  void _clear() {
    if (_group.isNotEmpty) setState(_reset);
  }

  bool get _active {
    final scaffold = Scaffold.maybeOf(context);
    return _front &&
        !_covered &&
        ModalRoute.isCurrentOf(context) != false &&
        scaffold?.isDrawerOpen != true &&
        scaffold?.isEndDrawerOpen != true &&
        widget.canPresent();
  }

  void _changed() {
    final events = widget.events;
    final batch = events.value;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.events == events &&
            identical(events.value, batch)) {
          _accept(batch);
        }
      });
    } else {
      _accept(batch);
    }
  }

  Future<void> _accept(List<AgentNotice> batch) async {
    if (batch.isEmpty || !_active) {
      _clear();
      return;
    }
    final fresh = batch.where((e) => _group[e.id]?.version != e.version);
    if (fresh.isEmpty) return;
    final entering = _group.isEmpty || _exiting;
    _until?.cancel();
    final ticket = ++_epoch;
    setState(() {
      if (_exiting) _group.clear();
      _exiting = false;
      _reduced = MediaQuery.disableAnimationsOf(context);
      for (final event in batch) {
        _group[event.id] = event;
      }
    });
    try {
      if (_reduced) {
        _motion.value = 1;
      } else if (entering || !_motion.isCompleted) {
        _motion.duration = _enter;
        await _motion.forward(from: entering ? 0 : _motion.value).orCancel;
      }
      if (!mounted || ticket != _epoch) return;
      _until = Timer(_hold, () async {
        if (!mounted || ticket != _epoch) return;
        if (!_reduced) {
          setState(() => _exiting = true);
          _motion.duration = _exit;
          try {
            await _motion.forward(from: 0).orCancel;
          } on TickerCanceled {
            return;
          }
        }
        if (mounted && ticket == _epoch) _clear();
      });
    } on TickerCanceled {
      // Replaced, dismissed or disposed.
    }
  }

  void _tap() {
    if (_group.isEmpty || !_active) return;
    final id = _group.length == 1 ? _group.values.first.id : null;
    _clear();
    widget.open(id);
  }

  @override
  Widget build(BuildContext context) {
    final visible =
        _group.isNotEmpty && ModalRoute.isCurrentOf(context) != false;
    if (!visible && widget.shortcut == null) return const SizedBox.shrink();
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (widget.shortcut != null) widget.shortcut!,
        if (visible)
          Flexible(
            child: AnimatedBuilder(
              animation: _motion,
              builder: (_, child) {
                final t = _exiting
                    ? Curves.easeOut.transform(_motion.value)
                    : const Cubic(.2, .78, .19, 1).transform(_motion.value);
                final delta = _exiting ? t : 1 - t;
                return IgnorePointer(
                  ignoring: delta >= .995,
                  child: Opacity(
                    opacity: (1 - delta).clamp(0, 1),
                    child: Transform.translate(
                      offset:
                          (_exiting
                              ? const Offset(9, -6)
                              : const Offset(42, 5)) *
                          delta,
                      child: Transform.scale(
                        alignment: Alignment.centerRight,
                        scale: 1 - (_exiting ? .02 : .07) * delta,
                        child: child,
                      ),
                    ),
                  ),
                );
              },
              child: _AgentChip(_group.values.toList(growable: false), _tap),
            ),
          ),
      ],
    );
  }
}

class _AgentChip extends StatelessWidget {
  const _AgentChip(this.events, this.open);
  final List<AgentNotice> events;
  final VoidCallback open;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final failed = events.where((e) => e.failed).length;
    final label = agentNoticeLabel(events);
    final finished = events.every((e) => e.state == 'completed');
    final stopped = events.every((e) => e.state == 'interrupted');
    final name = events.length == 1 ? events.single.name : '';
    final dark = Theme.of(context).brightness == Brightness.dark;
    final status = failed > 0
        ? colors.error
        : !finished
        ? (stopped ? colors.onSurfaceVariant : colors.primary)
        : dark
        ? const Color(0xff65d79a)
        : const Color(0xff138753);
    final style = Theme.of(context).textTheme.labelMedium!.copyWith(
      fontSize: 13,
      height: 1.25,
      color: colors.onSurface,
      fontWeight: FontWeight.w600,
    );
    return TextFieldTapRegion(
      child: Semantics(
        button: true,
        liveRegion: true,
        label: name.isEmpty ? label : '$label，$name',
        onTap: open,
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: open,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48, maxWidth: 305),
            child: Align(
              alignment: Alignment.centerRight,
              widthFactor: 1,
              heightFactor: 1,
              child: DecoratedBox(
                key: const ValueKey('agent-capsule'),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(
                    color: colors.outlineVariant.withValues(alpha: .65),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: colors.shadow.withValues(alpha: dark ? .19 : .09),
                      offset: const Offset(0, 3),
                      blurRadius: 14,
                    ),
                  ],
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(9, 8, 13, 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: status.withValues(alpha: .14),
                        ),
                        child: SizedBox.square(
                          dimension: 21,
                          child: Icon(
                            failed > 0
                                ? Icons.priority_high_rounded
                                : finished
                                ? Icons.check_rounded
                                : stopped
                                ? Icons.stop_rounded
                                : Icons.group_outlined,
                            size: 15,
                            color: status,
                          ),
                        ),
                      ),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text.rich(
                          TextSpan(
                            style: style,
                            children: [
                              TextSpan(text: label),
                              if (name.isNotEmpty) ...[
                                WidgetSpan(
                                  alignment: PlaceholderAlignment.middle,
                                  child: Container(
                                    height: 12,
                                    width: 1,
                                    margin: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    color: colors.outlineVariant,
                                  ),
                                ),
                                TextSpan(
                                  text: name,
                                  style: style.copyWith(
                                    fontWeight: FontWeight.w400,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
