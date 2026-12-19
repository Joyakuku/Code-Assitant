import 'dart:convert';
import 'gateway.dart';
import 'background.dart';
import 'transport.dart';

const startupNames = {'recent': '最近活动的对话', 'empty': '空白页'};
const themeNames = {'system': '跟随系统', 'light': '浅色', 'dark': '深色'};
const sizeNames = {15: '小', 17: '标准', 20: '大'};

String preferenceKey(String scope) => 'preferences:$scope';

class DisplayPreferences {
  const DisplayPreferences({
    this.wrapCode = false,
    this.expandGroups = false,
    this.expandOutput = true,
    this.expandInput = true,
    this.alerts = false,
    this.background = 'smart',
    this.syncSaved = false,
    this.delta = true,
    this.startup = 'recent',
    this.theme = 'system',
    this.fontSize = 17,
    this.hidden = const {},
    this.unread = const {},
    this.extra = const {},
  });
  final bool alerts, syncSaved, delta, wrapCode, expandGroups;
  final bool expandInput;
  final bool expandOutput;
  final String startup, theme, background;
  final int fontSize;
  final Set<String> hidden, unread;
  final Json extra;
  static const fallback = DisplayPreferences(
    startup: 'empty',
    delta: false,
    background: 'off',
  );
  factory DisplayPreferences.decode(String? raw) {
    if (raw == null) return const DisplayPreferences();
    final data = jsonDecode(raw);
    if (data is! Json ||
        data['version'] != 1 ||
        data.containsKey('background') &&
            !backgroundModes.containsKey(data['background']) ||
        data.containsKey('expandOutput') && data['expandOutput'] is! bool ||
        data.containsKey('expandInput') && data['expandInput'] is! bool ||
        data.containsKey('wrapCode') && data['wrapCode'] is! bool ||
        data.containsKey('expandGroups') && data['expandGroups'] is! bool ||
        data.containsKey('syncSaved') && data['syncSaved'] is! bool ||
        data.containsKey('delta') && data['delta'] is! bool ||
        data.containsKey('alerts') && data['alerts'] is! bool ||
        !startupNames.containsKey(data['startup']) ||
        !themeNames.containsKey(data['theme']) ||
        data['fontSize'] is! int ||
        !sizeNames.containsKey(data['fontSize'])) {
      throw const FormatException('显示偏好不可用');
    }
    Set<String> values(String key) {
      final list = data[key];
      if (list is! List ||
          list.any((v) => v is! String || v.isEmpty || v.length > 4096)) {
        throw const FormatException('列表不可用');
      }
      return Set.unmodifiable(list.cast<String>());
    }

    return DisplayPreferences(
      expandOutput: data['expandOutput'] != false,
      expandInput: data['expandInput'] != false,
      wrapCode: data['wrapCode'] == true,
      expandGroups: data['expandGroups'] == true,
      syncSaved: data['syncSaved'] == true,
      delta: data['delta'] != false,
      alerts: data['alerts'] == true,
      background: data['background'] ?? 'smart',
      startup: data['startup'],
      theme: data['theme'],
      fontSize: data['fontSize'],
      hidden: values('hidden'),
      unread: values('unread'),
      extra: Map.unmodifiable(data),
    );
  }
  String get encoded => jsonEncode({
    ...extra,
    'version': 1,
    'expandOutput': expandOutput,
    'expandInput': expandInput,
    'wrapCode': wrapCode,
    'expandGroups': expandGroups,
    'alerts': alerts,
    'background': background,
    'syncSaved': syncSaved,
    'delta': delta,
    'startup': startup,
    'theme': theme,
    'fontSize': fontSize,
    'hidden': hidden.toList(),
    'unread': unread.toList(),
  });
  DisplayPreferences change({
    bool? wrapCode,
    bool? expandGroups,
    bool? expandOutput,
    bool? expandInput,
    bool? alerts,
    String? background,
    bool? syncSaved,
    bool? delta,
    String? startup,
    String? theme,
    int? fontSize,
    Set<String>? hidden,
    Set<String>? unread,
  }) => DisplayPreferences.decode(
    DisplayPreferences(
      wrapCode: wrapCode ?? this.wrapCode,
      expandGroups: expandGroups ?? this.expandGroups,
      expandOutput: expandOutput ?? this.expandOutput,
      expandInput: expandInput ?? this.expandInput,
      syncSaved: syncSaved ?? this.syncSaved,
      delta: delta ?? this.delta,
      alerts: alerts ?? this.alerts,
      background: background ?? this.background,
      startup: startup ?? this.startup,
      theme: theme ?? this.theme,
      fontSize: fontSize ?? this.fontSize,
      hidden: hidden ?? this.hidden,
      unread: unread ?? this.unread,
      extra: extra,
    ).encoded,
  );
}

String? savedEntry(String? raw) {
  if (raw == null) return null;
  try {
    final data = jsonDecode(raw);
    if (data case [String id, String host, String session]) {
      if (session.isNotEmpty &&
          session.length <= 4096 &&
          Entry(id, '', false).host == host) {
        return id;
      }
    }
  } catch (_) {}
  return null;
}

class TransferUsage {
  TransferUsage(Json data)
    : count = _count(data['sessionCount']),
      bytes = _count(data['totalBytes']),
      reused = _count(data['totalReusedBytes']);
  final int count, bytes, reused;
  static int _count(dynamic v) {
    if (v is! int || v < 0 || v > 9007199254740991) throw StateError('网关统计不完整');
    return v;
  }
}

String sizeLabel(int count) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB'];
  var size = count.toDouble(), unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  return '${size.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
}

extension ChatDisplay on Chat {
  String get source {
    final name = str(row['source']);
    if (name.isNotEmpty) return name;
    final fallback = str(row['backend']);
    return fallback.isEmpty ? entry.name : fallback;
  }
}
