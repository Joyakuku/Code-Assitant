part of 'workbench.dart';

/// No widget references. One arbiter for foreground, picker and route intents.
/// Account and target checks still run independently on each protected action.
final class SessionRuntime {
  int intent = 0, notification = 0, connection = 0, generation = 0;
  bool hidden = false;
  bool hide({required bool detached}) {
    if (hidden && !detached) return false;
    hidden = true;
    intent++;
    return true;
  }

  bool show() {
    final resumed = hidden;
    hidden = false;
    return resumed;
  }
}

extension SessionLifecycle on Workbench {
  void hideWindow({bool detached = false}) {
    if (!runtime.hide(detached: detached)) return;
    final port = io;
    if (!detached) {
      if (picking && connected) {
        pausePicker();
        return;
      }
      if (port is PrivateTransport && port.suspendAuthorization()) return;
      if (_background?.handoff() == true) return;
    }
    final restore =
        connected ||
        awaitingResume ||
        suspended ||
        phase.isNotEmpty &&
            (launchReading != null ||
                _resume != null ||
                !detached && !restoringComputer);
    if (detached || restore || phase.isNotEmpty) {
      unawaited(disconnect(pause: restore, releaseNode: detached));
    }
  }

  bool showWindow() {
    final port = io;
    if (port is PrivateTransport) port.resumeAuthorization();
    if (runtime.show()) {
      beginForeground();
      _background?.foreground();
      if ((launchReading?.revision ?? 0) > 0) {
        _changedStartup();
      }
    } else if (connected) {
      _routeRecovery.wake();
      _rootFeed?.verifyPending();
      _background?.focusReturned();
    }
    _resumeRetry?.focus();
    if (!picking || !pickerPaused) return true;
    unawaited(resumePicker());
    return false;
  }
}
