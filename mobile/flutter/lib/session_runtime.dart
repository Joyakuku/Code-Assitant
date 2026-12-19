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
      _background?.foreground();
      beginForeground();
    }
    if (!picking || !pickerPaused) return true;
    unawaited(resumePicker());
    return false;
  }

  void trimMemory() {
    previews.clear();
    previewRows = const [];
    // Keep the mounted rows, anchor and complete visible text. The next sync
    // can always request a full bounded page instead of these delta hints.
    if (displayReading case final WarmReading local) {
      local.retained = const {};
    }
  }
}
