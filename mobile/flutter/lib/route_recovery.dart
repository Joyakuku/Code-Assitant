part of 'workbench.dart';

/// Keep a single native route loss associated with the original reader.
/// Active writes, editor commits and pickers finish first. No polling timer
/// may outlive the selection, authentication epoch or Activity.
final class _RouteRecovery {
  _RouteRecovery(this.w);
  final Workbench w;
  Object? _owner;
  _ResumeBudget? _recent;
  Timer? _stable;
  bool _scheduled = false;
  Object get _current => (
    w.connection,
    w.generation,
    w._displayEpoch,
    w.host,
    w.selected?.key,
    w.view?.binding,
  );

  // HTTP success can precede an immediate route loss on the new stream.
  // Keep its original recovery budget until the route has stayed up.
  void confirmed(_ResumeBudget budget) {
    if (budget.used == 0 || w.view == null || !w.connected || w._disposed) {
      return;
    }
    _recent = budget;
    _stable?.cancel();
    if (_owner == null) {
      _stable = Timer(const Duration(seconds: 20), () => _recent = null);
    }
  }

  void signal() {
    if (w._disposed || !w.connected || w.view == null || w.suspended) return;
    _stable?.cancel();
    if (_owner == null) w.addListener(wake);
    _owner = _current;
    wake();
  }

  void clear() {
    _stable?.cancel();
    _recent = null;
    if (_owner != null) w.removeListener(wake);
    _owner = null;
  }

  bool get _available =>
      !w.runtime.hidden &&
      WidgetsBindingState.foreground &&
      !w.suspended &&
      !w.resumingScreen &&
      !w.picking &&
      !w.pickerPaused &&
      !w.busy &&
      !w.projectBusy &&
      !w.savingRecovery &&
      !w.savingScreen &&
      !w.removingComputer &&
      !w.namingComputer &&
      !w.reading &&
      w._attaching == null &&
      w._editorWrites == null &&
      w.phase.isEmpty;

  void wake() {
    if (_owner == null || _scheduled || !_available) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      if (_owner == null || !_available) return;
      final same = _owner == _current;
      final previous = _recent;
      clear();
      if (!same || w._disposed || !w.connected || !w.onlineActionsPaused) {
        return;
      }
      unawaited(_replace(previous));
    });
  }

  Future<void> _replace(_ResumeBudget? previous) async {
    // Use the normal pause projection. It preserves a pending join and
    // respects a disabled local excerpt without suppressing route recovery.
    final ticket = w.connection + 1;
    await w._disconnect(pause: true, releaseNode: true, routeChanged: true);
    if (w._disposed ||
        w.connection != ticket ||
        !w.suspended ||
        w.runtime.hidden ||
        !WidgetsBindingState.foreground) {
      return;
    }
    await w._resumeAfterRoute(previous);
  }
}
