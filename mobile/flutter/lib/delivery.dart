import 'transport.dart';

const deliveryFlags = <String>[
  'requests',
  'completion',
  'thirdPartyEnabled',
  'securityEnabled',
  'addressEnabled',
  'includeTitle',
  'includeAnswer',
];

class DeliveryChannel {
  DeliveryChannel(Json data)
    : id = _channelId(data['id']),
      configured = _boolean(data['configured']),
      enabled = _boolean(data['enabled']),
      _wireName = data['name'] is String ? data['name'] as String : '' {
    if (enabled && !configured) throw const FormatException('渠道状态无效');
    if (id.startsWith('webhook:') &&
        (_wireName.trim().isEmpty ||
            _wireName.length > 160 ||
            _wireName.codeUnits.any((c) => c < 32 || c == 127))) {
      throw const FormatException('渠道名称无效');
    }
  }

  final String id;
  final bool configured, enabled;
  final String _wireName;
  String _displaySuffix = '';
  String get displayTitle => '$title$_displaySuffix';
  String get title => switch (id) {
    'bark' => 'Bark',
    'ntfy' => 'ntfy',
    'pushplus' => 'PushPlus',
    'webhook:legacy' =>
      _wireName == '默认 Webhook' ? _wireName : 'Webhook · $_wireName',
    _ => 'Webhook · $_wireName',
  };

  static String _channelId(dynamic value) {
    if (value is! String ||
        !<String>{
              'bark',
              'ntfy',
              'pushplus',
              'webhook:legacy',
            }.contains(value) &&
            !RegExp(r'^webhook:[a-f0-9]{32}$').hasMatch(value)) {
      throw const FormatException('渠道标识无效');
    }
    return value;
  }

  static bool _boolean(dynamic value) {
    if (value is! bool) throw const FormatException('渠道状态无效');
    return value;
  }
}

class DeliverySettings {
  DeliverySettings(Json data)
    : revision = _revision(data['revision']),
      flags = _flags(data['flags']),
      channels = _channels(data['channels']);

  final String revision;
  final Map<String, bool> flags;
  final List<DeliveryChannel> channels;

  bool? state(String key) {
    if (deliveryFlags.contains(key)) return flags[key];
    for (final channel in channels) {
      if (channel.id == key) return channel.configured ? channel.enabled : null;
    }
    return null;
  }

  static String _revision(dynamic value) {
    if (value is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) {
      throw const FormatException('网关通知设置不可用');
    }
    return value;
  }

  static Map<String, bool> _flags(dynamic value) {
    if (value is! Json || deliveryFlags.any((key) => value[key] is! bool)) {
      throw const FormatException('通知选项不可用');
    }
    return Map.unmodifiable({
      for (final key in deliveryFlags) key: value[key] as bool,
    });
  }

  static List<DeliveryChannel> _channels(dynamic value) {
    if (value is! List || value.length < 4 || value.length > 24) {
      throw const FormatException('渠道列表不完整');
    }
    final channels = value
        .map(
          (row) =>
              DeliveryChannel(row is Json ? row : const <String, dynamic>{}),
        )
        .toList(growable: false);
    final ids = channels.map((channel) => channel.id).toSet();
    if (ids.length != channels.length ||
        !<String>{
          'bark',
          'ntfy',
          'pushplus',
          'webhook:legacy',
        }.every(ids.contains)) {
      throw const FormatException('渠道列表不完整');
    }
    final duplicates = <String, int>{};
    for (final channel in channels) {
      duplicates.update(channel.title, (n) => n + 1, ifAbsent: () => 1);
    }
    final webhook = <String, int>{};
    for (var index = 0; index < channels.length; index++) {
      final channel = channels[index];
      if ((duplicates[channel.title] ?? 0) > 1) {
        if (channel.id == 'webhook:legacy') {
          channel._displaySuffix = '（默认渠道）';
        } else if (channel.id.startsWith('webhook:')) {
          final number = (webhook[channel.title] ?? 0) + 1;
          webhook[channel.title] = number;
          channel._displaySuffix = '（自定义 $number）';
        }
      }
    }
    return channels;
  }
}
