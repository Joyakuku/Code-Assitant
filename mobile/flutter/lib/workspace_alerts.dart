part of 'workbench.dart';

extension WorkspaceAlerts on Workbench {
  void _stopFeed() {
    _feed?.close();
    _feed = null;
    alertStatus = '';
  }

  void _syncFeed() {
    final port = alerts;
    if (port == null ||
        !connected ||
        suspended ||
        pickerPaused ||
        preferencesInvalid ||
        !preferences.alerts) {
      _stopFeed();
      return;
    }
    if (_feed != null) return;
    late AlertFeed feed;
    feed = AlertFeed(
      api,
      port,
      host,
      scope,
      () => visibleEntries,
      (status) {
        if (_feed != feed || status == alertStatus) return;
        alertStatus = status;
        _alertChanged();
      },
      timing: timing,
      discover: () => requestDirectory(forAlert: true),
      reject: () {
        if (_feed == feed) _accessDenied();
      },
    );
    _feed = feed;
    feed.start();
  }

  Future<void> toggleAlerts(int ticket, bool enable) async {
    final port = alerts, p = preferences;
    bool valid() =>
        connected &&
        ticket == connection &&
        preferences == p &&
        !preferencesInvalid;
    if (!valid() || port == null || p.alerts == enable) {
      throw StateError('连接已变化');
    }
    if (enable && !await port.available(request: true)) {
      throw StateError('请在系统设置中允许任务提醒');
    }
    if (!valid()) throw StateError('连接已变化');
    final original = host, key = 'alerts:$scope';
    if (enable) await io.save(key, null);
    if (!valid()) throw StateError('连接已变化');
    await savePreferences(ticket, p, p.change(alerts: enable));
    if (!enable) {
      await port.clear(original);
      await io.save(key, null);
    }
  }

  bool get _alertIdle =>
      alerts != null &&
      !picking &&
      !busy &&
      !projectBusy &&
      !removingComputer &&
      !savingPreferences &&
      !namingComputer &&
      !savingRecovery &&
      phase.isEmpty;

  Future<int?> _alertCursor(Json route) async {
    final stream = str(route['stream']);
    if (stream.isEmpty || stream.length > 128) return null;
    final raw = await io.read('alerts:${route['scope']}');
    if (raw == null) return null;
    final record = obj(jsonDecode(raw));
    final cursor = record['cursor'];
    if (record['streamId'] != stream ||
        cursor is! int ||
        cursor < 0 ||
        cursor > 9007199254740991) {
      return null;
    }
    return cursor;
  }

  // The destination is supplied only by the encrypted, one-use native registry.
  Future<bool> openAlert(
    Json route, {
    Future<bool> Function(String target)? confirmSwitch,
    bool Function()? foreground,
  }) async {
    final target = str(route['host']), destination = str(route['scope']);
    final entryId = str(route['entry']), id = str(route['id']);
    if (!_alertIdle ||
        !computers.contains(target) ||
        destination.isEmpty ||
        entryId.isEmpty ||
        !validThread(Entry(entryId, '', false), id)) {
      return false;
    }
    final epoch = ++_tap, original = connection, sessionTicket = generation;
    bool ready() =>
        epoch == _tap &&
        _alertIdle &&
        (foreground?.call() ?? true) &&
        computers.contains(target);
    bool unchanged() =>
        ready() && original == connection && sessionTicket == generation;
    if (!unchanged()) return false;
    if (!connected || host != target) {
      final owner = jsonDecode(destination);
      if (owner is! List ||
          owner.length != 2 ||
          owner.first != target ||
          owner.last is! String) {
        return false;
      }
      final identity = jsonDecode(owner.last);
      if (identity is! List ||
          identity.length != 2 ||
          identity.any((e) => str(e).isEmpty)) {
        return false;
      }
      Future<bool> enabled() async {
        final saved = DisplayPreferences.decode(
          await io.read(preferenceKey(destination)),
        );
        return unchanged() &&
            saved.alerts &&
            !saved.hidden.contains(entryId) &&
            await _alertCursor(route) != null &&
            unchanged();
      }

      if (!await enabled()) return false;
      if ((connected || suspended) && host != target) {
        if (confirmSwitch == null ||
            !await confirmSwitch(target) ||
            !unchanged() ||
            !await enabled()) {
          return false;
        }
        await disconnect();
        if (!ready() || connection != original + 1 || connected || suspended) {
          return false;
        }
      }
    }
    if (!connected) {
      suspended = false;
      _resume = (
        scope: destination,
        chat: null,
        binding: null,
        questions: null,
      );
      await connect('https://$target', resuming: true);
    }
    final ticket = generation, session = connection;
    bool current() =>
        ready() &&
        connected &&
        ticket == generation &&
        session == connection &&
        !picking &&
        !busy &&
        !projectBusy &&
        preferences.alerts &&
        !preferencesInvalid &&
        host == target &&
        scope == route['scope'];
    if (!current()) return false;
    final e = visibleEntries.where((e) => e.id == route['entry']).singleOrNull;
    if (e == null || !validThread(e, id)) return false;
    final cursor = await _alertCursor(route);
    if (!current() || cursor == null) return false;
    await api.authenticate();
    if (!current()) return false;
    final live = await io.request('/api/mobile/events?after=$cursor');
    if (!current() ||
        live['enabled'] != true ||
        live['streamId'] != route['stream'] ||
        live['cursor'] is! int ||
        live['cursor'] < cursor ||
        live['cursor'] > 9007199254740991) {
      return false;
    }
    final chat = await api.member(e, id);
    if (!current() || chat == null || !visibleEntries.contains(e)) return false;
    await chooseExact(e, chat.key);
    return connected &&
        session == connection &&
        selected?.key == chat.key &&
        view?.chat.key == chat.key;
  }
}
