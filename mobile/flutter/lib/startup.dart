part of 'workbench.dart';

const _startupKey = 'local:connect-on-launch:v1';

extension StartupConnection on Workbench {
  Future<void> _readStartup(int ticket) async {
    try {
      final value = await io
          .read(_startupKey)
          .timeout(const Duration(seconds: 4));
      if (ticket != connection) return;
      if (value != null && value != 'on' && value != 'off') {
        throw const FormatException();
      }
      connectOnLaunch = value != 'off';
      startupIssue = '';
    } catch (_) {
      if (ticket != connection) return;
      connectOnLaunch = false;
      startupIssue = '无法读取启动设置，请重新选择是否自动连接。';
    }
  }

  Future<void> setConnectOnLaunch(bool enabled) async {
    if (!_ready || savingStartup || phase.isNotEmpty || removingComputer) {
      return;
    }
    final value = enabled ? 'on' : 'off';
    savingStartup = true;
    _changedStartup();
    try {
      await io.save(_startupKey, value);
      if (await io.read(_startupKey) != value) throw StateError('设置未确认');
      connectOnLaunch = enabled;
      startupIssue = '';
    } catch (_) {
      startupIssue = '启动设置保存未确认，请重试。';
    } finally {
      savingStartup = false;
      _changedStartup();
    }
  }

  // The host list is already ordered by successful gateway discovery. Never
  // try the next host if the newest one is unavailable or has lost its grant.
  Future<void> startSavedComputer(bool Function() visible) async {
    if (_launchConsumed) return;
    _launchConsumed = true;
    await initialized;
    bool valid() =>
        visible() &&
        connection == 0 &&
        !connected &&
        !suspended &&
        !savingStartup &&
        connectOnLaunch &&
        startupIssue.isEmpty &&
        recoveryError.isEmpty &&
        !savingRecovery &&
        !removingComputer &&
        !namingComputer &&
        phase.isEmpty &&
        error.isEmpty;
    if (!valid() || computers.isEmpty || !library.supported) return;
    final target = computers.first;
    String? owner;
    try {
      owner = await io
          .read('offline-owner:$target')
          .timeout(const Duration(seconds: 4));
    } catch (_) {
      return;
    }
    if (!valid() ||
        computers.firstOrNull != target ||
        owner == null ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(owner)) {
      return;
    }
    Future<LaunchReading?> excerpt(String expected) async {
      try {
        final page = await LaunchReading.read(
          io,
          target,
          expected,
          journal: _journal,
        );
        if (page != null &&
            visible() &&
            await io.read('offline-owner:$target') == expected &&
            visible()) {
          return page;
        }
      } catch (_) {
        // Optional encrypted excerpts cannot block connection establishment.
      }
      return null;
    }

    final cold = localLaunchEnabled
        ? excerpt(
            owner,
          ).timeout(const Duration(milliseconds: 350), onTimeout: () => null)
        : null;
    await connect('https://$target', startupOwner: owner, coldReading: cold);
  }
}
