import 'transport.dart';

String quotaSummary(Json result) {
  const unavailable = '暂时无法读取额度';
  if (result['status'] == 'unsupported') return '当前服务商不支持额度查询';
  String timestamp(int seconds) => DateTime.fromMillisecondsSinceEpoch(
    seconds * 1000,
  ).toString().split('.').first;
  final updated = result['updatedAt'];
  final source = str(result['source']);
  if (!['ok', 'exhausted'].contains(result['status']) ||
      updated is! int ||
      updated <= 0 ||
      updated > 253402300799 ||
      source.isEmpty ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(str(result['binding']))) {
    return unavailable;
  }
  final windows = <String>[];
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
    windows.add("${str(item['label'])} 剩余 $remaining $unit");
    if (reset is int && reset > updated && reset <= 253402300799) {
      windows.add('重置于 ${timestamp(reset)}');
    }
  }
  if (windows.isEmpty) return unavailable;
  return [
    if (result['status'] == 'exhausted') '额度已用尽',
    ...windows,
    '$source · 更新于 ${timestamp(updated)}',
  ].join('\n');
}
