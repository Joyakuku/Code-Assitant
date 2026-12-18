part of 'workbench.dart';

extension WorkspacePreferences on Workbench {
  List<Entry> get visibleEntries => api.entries
      .where((e) => e == entry || !preferences.hidden.contains(e.id))
      .toList();
  String get _preferenceKey => preferenceKey(scope);
  int get preferenceBytes => utf8.encode(_rawPreferences ?? '').length;

  Future<void> _loadPreferences(int ticket) async {
    DisplayPreferences next = DisplayPreferences.fallback;
    String? raw;
    var failed = false;
    try {
      raw = await io.read(_preferenceKey).timeout(const Duration(seconds: 4));
      next = DisplayPreferences.decode(raw);
    } catch (_) {
      failed = true;
    }
    if (ticket != connection) return;
    _rawPreferences = raw;
    preferences = next;
    preferencesInvalid = failed;
  }

  Future<void> reloadPreferences(int ticket) async {
    if (!connected || connection != ticket || savingPreferences) return;
    savingPreferences = true;
    _changedPreferences();
    try {
      await _loadPreferences(ticket);
    } finally {
      if (ticket == connection) {
        savingPreferences = false;
        _changedPreferences();
      }
    }
  }

  Future<void> savePreferences(
    int ticket,
    DisplayPreferences expected,
    DisplayPreferences next, {
    bool reset = false,
  }) async {
    if (!connected ||
        ticket != connection ||
        savingPreferences ||
        expected != preferences ||
        (preferencesInvalid && !reset) ||
        (reset && _rawPreferences == null) ||
        (entry != null &&
            next.hidden.contains(entry!.id) &&
            !expected.hidden.contains(entry!.id))) {
      throw StateError('设置已变化，请重新读取');
    }
    final key = _preferenceKey, original = _rawPreferences;
    void guard() {
      if (ticket != connection || !connected || key != _preferenceKey) {
        throw StateError('已切换电脑');
      }
    }

    final value = DisplayPreferences.decode(next.encoded).encoded;
    savingPreferences = true;
    _changedPreferences();
    try {
      final stored = await io.read(key).timeout(const Duration(seconds: 4));
      guard();
      if (stored != original) throw StateError('设置已变化');
      await io.save(key, value).timeout(const Duration(seconds: 4));
      guard();
      final receipt = await io.read(key).timeout(const Duration(seconds: 4));
      guard();
      if (receipt != value) throw StateError('保存未确认');
      preferences = next;
      _rawPreferences = value;
      preferencesInvalid = false;
    } catch (_) {
      if (ticket == connection) preferencesInvalid = true;
      throw StateError('保存结果待核对，请重新读取');
    } finally {
      if (ticket == connection) {
        savingPreferences = false;
        _changedPreferences();
      }
    }
  }

  bool get canResetPreferences => preferencesInvalid && _rawPreferences != null;
  Future<void> markUnread(Chat chat, bool marked) async {
    if (chat.entry != entry || !connected) throw StateError('会话已变化');
    final p = preferences;
    if (p.unread.contains(chat.key) == marked) return;
    final keys = {...p.unread};
    if (marked) {
      keys.add(chat.key);
    } else {
      keys.remove(chat.key);
    }
    await savePreferences(connection, p, p.change(unread: keys));
  }

  Future<TransferUsage> usage(int ticket, {bool Function()? visible}) async {
    final original = api, identity = original.identity;
    bool current() =>
        connected &&
        !suspended &&
        !pickerPaused &&
        connection == ticket &&
        identical(api, original) &&
        identity.isNotEmpty &&
        original.identity == identity &&
        visible?.call() != false;
    void guard() {
      if (!current()) throw StateError('已切换电脑');
    }

    try {
      guard();
      await original.authenticate();
      guard();
      final data = await io.request('/api/session-transfers/summary');
      guard();
      final totals = TransferUsage(data);
      await original.authenticate();
      guard();
      return totals;
    } catch (error) {
      if (current() &&
          (error is GatewayIdentityRejected ||
              error is GatewayHttpFailure && error.denied)) {
        _accessDenied();
      }
      rethrow;
    }
  }

  Future<DeliverySettings> deliverySettings(
    int ticket, {
    DeliverySettings? previous,
    String? id,
    bool? enabled,
  }) async {
    final gateway = api;
    bool current() =>
        connected &&
        !suspended &&
        connection == ticket &&
        identical(api, gateway);
    if (!current()) throw StateError('连接已变化');
    final value = await gateway.deliverySettings(
      previous: previous,
      id: id,
      enabled: enabled,
      current: current,
    );
    if (!current()) throw StateError('连接已变化');
    return value;
  }
}
