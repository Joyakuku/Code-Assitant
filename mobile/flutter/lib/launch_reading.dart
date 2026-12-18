part of 'workbench.dart';

// A display-only projection. This object cannot issue requests or construct a
// Snapshot. Only the authenticated session can supply controls and cursors.
class LaunchReading {
  LaunchReading(
    this.scope,
    this.binding,
    this.title,
    this.rows,
    this.prefs,
    this.mark,
    this.open,
  );
  final String scope, binding, title;
  final List<Json> rows;
  final DisplayPreferences prefs;
  final ReadingPosition? mark;
  final List<(String, String)> open;
  String get chat => jsonDecode(binding)[0] as String;
  String get encoded => jsonEncode({
    'scope': scope,
    'binding': binding,
    'title': title,
    'rows': rows,
    'mark': mark?.coordinates.encoded,
    'open': [
      for (final t in open) [t.$1, t.$2],
    ],
  });

  static LaunchReading? capture(Workbench w) {
    final s = w.view;
    if (s == null ||
        !w.connected ||
        w.suspended ||
        w.pickerPaused ||
        !w.archiveAvailable ||
        w.preferencesInvalid ||
        w.preferences.startup != 'recent' ||
        w.preferences.hidden.contains(s.chat.entry.id) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(s.account) ||
        s.wire['gaps'] == true ||
        s.wire['hasNewer'] == true ||
        [s.chat.row, s.meta].any(
          (m) =>
              m['temporary'] == true ||
              m['sideChat'] == true ||
              m['attachedParent'] != null ||
              m['archived'] == true ||
              m['loadingHistory'] == true,
        )) {
      return null;
    }
    final items = w._screenItems ?? w.messages;
    final anchor = w.location;
    final start = anchor == null ? -1 : items.indexWhere(anchor.matches);
    final list = <Json>[];
    int remaining = 24000;
    for (final r in start < 0 ? items.reversed : items.skip(start)) {
      if (list.length == 10) break;
      final text = str(r['text']);
      if (!['assistant', 'user'].contains(r['role']) ||
          text.trim().isEmpty ||
          r['interaction'] == 'response' ||
          r['truncated'] == true ||
          ![null, '', 'commentary', 'final_answer'].contains(r['phase']) ||
          [
            'plan',
            'loading',
            'placeholder',
            'contextCompaction',
          ].contains(r['kind'])) {
        continue;
      }
      if (text.length > remaining) break;
      remaining -= text.length;
      list.add({
        'key': str(r['key']),
        'role': r['role'],
        'text': text,
        'version': str(r['version']),
        if (delegatedInput(r)) 'kind': 'functionCallOutput',
        if (w._headers.containsKey(r['key'])) 'summary': w._headers[r['key']],
      });
    }
    if (list.isEmpty) return null;
    return LaunchReading(
      w.scope,
      s.binding,
      s.chat.title,
      start < 0 ? list.reversed.toList() : list,
      w.preferences,
      start >= 0 ? anchor : null,
      w._expanded,
    );
  }

  static Future<LaunchReading?> read(
    Transport io,
    String host,
    String owner,
  ) async {
    final raw = await io.read(_screenKey(host));
    if (raw == null || raw.length > 160000) return null;
    final data = obj(jsonDecode(raw));
    final scope = str(data['scope']), binding = str(data['binding']);
    final identity = jsonDecode(scope), parts = jsonDecode(binding);
    if (identity is! List ||
        identity.length != 2 ||
        identity.first != host ||
        DraftUsage.owner(scope) != owner ||
        parts is! List ||
        parts.length != 7 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(str(parts[1]))) {
      return null;
    }
    final chat = str(parts.first), entry = savedEntry(chat);
    if (entry == null || await io.read('last:$scope') != chat) return null;
    final prefs = DisplayPreferences.decode(
      await io.read(preferenceKey(scope)),
    );
    if (prefs.startup != 'recent' || prefs.hidden.contains(entry)) return null;
    final list = (data['rows'] as List).cast<Json>();
    final keys = <String>{};
    int remaining = 24000;
    if (list.isEmpty || list.length > 10) return null;
    for (final row in list) {
      remaining -= str(row['text']).length;
      if (remaining < 0 ||
          str(row['key']).isEmpty ||
          !keys.add(str(row['key'])) ||
          !['user', 'assistant'].contains(row['role']) ||
          str(row['text']).trim().isEmpty ||
          row['version'] is! String ||
          row.keys.any(
            (k) => !{
              'key',
              'role',
              'text',
              'version',
              'summary',
              'kind',
            }.contains(k),
          )) {
        return null;
      }
    }
    final open = [
      for (final item in (data['open'] as List).take(10))
        (item[0] as String, item[1] as String),
    ];
    return LaunchReading(
      scope,
      binding,
      str(data['title']),
      list,
      prefs,
      ReadingPosition.parse(data['mark']),
      open,
    );
  }
}

String _screenKey(String host) => 'launch-reading:v1:$host';
const _enabledKey = 'local:launch-reading:v1';

extension ReadingRecovery on Workbench {
  bool get localLaunchEnabled => _screenEnabled && recoveryError.isEmpty;
  Future<void> _readScreenOption() async {
    try {
      final value = await io
          .read(_enabledKey)
          .timeout(const Duration(seconds: 4));
      _screenEnabled =
          value == 'on' ||
          value == null && (_recoveryRaw == null || recovery.preview);
    } catch (_) {
      _screenEnabled = false;
    }
  }

  Future<void> _writeScreen(String name, String? data) {
    final result = _screenWrites.then((_) => io.save(_screenKey(name), data));
    _screenWrites = result.catchError((Object _) {});
    return result;
  }

  Future<void> clearLaunchReading({bool all = false}) async {
    _screenTimer?.cancel();
    _screenSuppressed = generation;
    _lastScreen = null;
    launchReading = null;
    for (final name in all ? computers : [host]) {
      await _writeScreen(name, null);
      if (await io.read(_screenKey(name)) != null) throw StateError('清除未确认');
    }
  }

  Future<void> setLaunchReading(bool value) async {
    if (savingScreen) return;
    savingScreen = true;
    _changedStartup();
    try {
      final expected = value ? 'on' : 'off';
      await io.save(_enabledKey, expected);
      if (await io.read(_enabledKey) != expected) throw StateError('保存未确认');
      _screenEnabled = value;
      if (!value) {
        await clearLaunchReading(all: true);
      } else {
        _screenSuppressed = null;
        scheduleScreen();
      }
    } finally {
      savingScreen = false;
      _changedStartup();
    }
  }

  void _forgetScreen(String name) {
    _screenTimer?.cancel();
    launchReading = null;
    _lastScreen = null;
    unawaited(_writeScreen(name, null).catchError((Object _) {}));
  }

  void screenRows(
    List<Json> items,
    Map<String, String> labels,
    List<(String, String)> expanded,
  ) {
    _screenItems = items;
    _headers = labels;
    _expanded = expanded;
    scheduleScreen();
  }

  void releaseScreen(int ticket) {
    if (ticket == generation && !_disposed) {
      _screenTimer?.cancel();
      if (_screenItems != null) saveScreen();
    }
  }

  void scheduleScreen() {
    if (!localLaunchEnabled ||
        !archiveAvailable ||
        view == null ||
        _screenSuppressed == generation) {
      return;
    }
    _screenTimer?.cancel();
    _screenTimer = Timer(const Duration(milliseconds: 650), saveScreen);
  }

  LaunchReading? saveScreen() {
    _screenTimer?.cancel();
    if (!localLaunchEnabled || _screenSuppressed == generation) return null;
    final local = LaunchReading.capture(this);
    if (local != null) {
      final data = local.encoded;
      if (data != _lastScreen && data.length <= 160000) {
        _lastScreen = data;
        unawaited(
          _writeScreen(host, data).catchError((Object _) {
            if (_lastScreen == data) _lastScreen = null;
          }),
        );
      }
    }
    return local;
  }

  Future<void> retryReading() async {
    final local = launchReading;
    if (local == null || phase.isNotEmpty || connected) return;
    await connect('https://$host', startupOwner: DraftUsage.owner(local.scope));
  }

  void dismissReading() {
    launchReading = null;
    _changedStartup();
  }
}
