import 'transport.dart';

int? quotaLifetime(Json result) {
  if (!['ok', 'exhausted'].contains(result['status'])) return null;
  final seconds = result['validFor'];
  if (result.containsKey('validFor') ||
      result['kind'] == 'wallet' ||
      result['kind'] == 'keyQuota') {
    return seconds is int && seconds >= 1 && seconds <= 300 ? seconds : null;
  }
  // Legacy gateways only include server timestamps. Do not compare clocks
  // across devices or give a value more than one observation interval.
  final observed = result['updatedAt'];
  if (observed is! int) return null;
  var duration = 300;
  for (final item in rows(result['windows'])) {
    final reset = item['resetAt'];
    if (reset is int && reset - observed < duration) {
      duration = reset - observed;
    }
  }
  return duration > 0 ? duration : null;
}

typedef QuotaWindow = ({
  String label,
  num remaining,
  String unit,
  String reset,
});

class QuotaView {
  const QuotaView({
    this.message = '',
    this.source = '',
    this.updated = '',
    this.balance = '',
    this.isKeyQuota = false,
    this.windows = const [],
    this.lifetime = 0,
  });
  final String message, source, updated, balance;
  final List<QuotaWindow> windows;
  final bool isKeyQuota;
  String get title => isKeyQuota
      ? '维构 AI · 密钥剩余额度'
      : balance.isNotEmpty
      ? '维构 AI · 账户钱包'
      : source.isEmpty
      ? '当前接入'
      : source;
  final int lifetime;

  num? get percent {
    num? least;
    for (final window in windows) {
      if (window.unit == '%' && (least == null || window.remaining < least)) {
        least = window.remaining;
      }
    }
    return least;
  }

  String get shortLabel {
    final value = percent;
    if (value != null) {
      if (value > 0 && value < 1) return '<1%';
      return '${value.floor()}%';
    }
    if (balance.isNotEmpty) return balance[0];
    if (windows.isNotEmpty) return 'T';
    return '—';
  }

  String get description => [
    if (message.isNotEmpty) message,
    if (balance.isNotEmpty) '$title $balance',
    for (final window in windows)
      '${window.label} 剩余 ${window.remaining} ${window.unit}${window.reset.isEmpty ? '' : '，重置于 ${window.reset}'}',
    if (updated.isNotEmpty) '$source · 更新于 $updated',
  ].join('，');
}

QuotaView readQuota(Json result, {String? walletEntry, bool keyQuota = false}) {
  const unavailable = QuotaView(message: '暂时无法读取额度');
  if (result['status'] == 'unsupported') {
    return const QuotaView(message: '当前服务商不支持额度查询');
  }
  String timestamp(int seconds) => DateTime.fromMillisecondsSinceEpoch(
    seconds * 1000,
  ).toString().split('.').first;
  final updated = result['updatedAt'];
  final source = str(result['source']);
  final key = result['kind'] == 'keyQuota';
  if (key && !keyQuota) return unavailable;
  final wallet = result['kind'] == 'wallet' || key;
  if (wallet) {
    if (source != 'Wegoo' ||
        walletEntry == null ||
        result['entry'] != walletEntry) {
      return unavailable;
    }
    if (key && result['status'] != 'ok') {
      return QuotaView(
        isKeyQuota: true,
        message: switch (result['status']) {
          'unbound' => '当前接入已变化，请刷新额度',
          'unauthorized' => '请检查当前 Wegoo API 密钥及访问权限',
          'unitUnknown' => 'Wegoo 额度的计量单位待核对',
          _ => '暂时无法读取 Wegoo 密钥额度，请稍后重试',
        },
      );
    }
    switch (result['status']) {
      case 'unbound':
        return const QuotaView(message: '请在电脑端配置或重新核对 Wegoo 钱包');
      case 'unauthorized':
        return const QuotaView(message: '请在电脑端重新授权 Wegoo 钱包');
      case 'unitUnknown':
        return const QuotaView(message: 'Wegoo 钱包的计量单位待核对');
      case 'ok':
        break;
      default:
        return const QuotaView(message: '暂时无法读取 Wegoo 钱包，请稍后重试');
    }
  } else if (result['kind'] != null || source == 'Wegoo') {
    return unavailable;
  }
  final lifetime = quotaLifetime(result);
  if (lifetime == null ||
      updated is! int ||
      updated <= 0 ||
      updated > 253402300799 ||
      source.isEmpty ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(str(result['binding']))) {
    return unavailable;
  }
  if (wallet) {
    if (result.containsKey('unlimited')) {
      if (!key || result['unlimited'] != true || result.containsKey('amount')) {
        return unavailable;
      }
      return QuotaView(
        isKeyQuota: true,
        message: 'Wegoo 密钥未设上限，实际可用额度取决于账户余额',
        source: source,
        updated: timestamp(updated),
        lifetime: lifetime,
      );
    }
    final amount = result['amount'];
    final precision = result['precision'];
    if (amount is! String ||
        !RegExp(r'^-?(0|[1-9][0-9]{0,15})\.[0-9]{2,12}$').hasMatch(amount) ||
        precision is! int ||
        amount.split('.').last.length != precision ||
        !['USD', 'CNY'].contains(result['currency'])) {
      return unavailable;
    }
    final symbol = result['currency'] == 'CNY' ? '¥' : r'$';
    return QuotaView(
      source: source,
      updated: timestamp(updated),
      lifetime: lifetime,
      isKeyQuota: key,
      balance: '$symbol$amount ${result['currency']}',
    );
  }
  final windows = <QuotaWindow>[];
  for (final item in rows(result['windows'])) {
    final remaining = item['remaining'],
        unit = item['unit'],
        reset = item['resetAt'];
    if (remaining is! num ||
        remaining < 0 ||
        !remaining.isFinite ||
        !['%', 'tokens'].contains(unit) ||
        unit == '%' && remaining > 100) {
      continue;
    }
    windows.add((
      label: str(item['label']).isEmpty ? '额度' : str(item['label']),
      remaining: remaining,
      unit: unit as String,
      reset: reset is int && reset > updated && reset <= 253402300799
          ? timestamp(reset)
          : '',
    ));
  }
  if (windows.isEmpty) return unavailable;
  return QuotaView(
    source: source,
    updated: timestamp(updated),
    lifetime: lifetime,
    windows: List.unmodifiable(windows),
    message:
        result['status'] == 'exhausted' &&
            windows.every((w) => w.remaining == 0) &&
            windows.length == rows(result['windows']).length
        ? '额度已用尽'
        : '',
  );
}
