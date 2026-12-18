import 'reading_position.dart';
import 'package:flutter/material.dart';
import 'transport.dart';

// The timeline may supply milliseconds or an ISO timestamp with an explicit
// zone. Never substitute synchronization, receipt or file modification time.
final _iso = RegExp(
  r'^(\d{4})-(\d\d)-(\d\d)T([01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$',
);
String messageClock(Object? value, {DateTime? now}) {
  DateTime? date;
  if (value is num &&
      value.isFinite &&
      value >= 1 &&
      value <= 8640000000000000) {
    date = DateTime.fromMillisecondsSinceEpoch(value.toInt());
  } else if (value is String && value.length <= 64) {
    final parts = _iso.firstMatch(value);
    if (parts == null) return '';
    final month = int.parse(parts[2]!);
    final day = int.parse(parts[3]!);
    if (month < 1 ||
        month > 12 ||
        day < 1 ||
        day > DateTime.utc(int.parse(parts[1]!), month + 1, 0).day) {
      return '';
    }
    date = DateTime.tryParse(value)?.toLocal();
  }
  if (date == null || date.millisecondsSinceEpoch <= 0) return '';
  final today = now?.toLocal() ?? DateTime.now();
  final prefix = DateUtils.isSameDay(date, today)
      ? ''
      : '${date.year == today.year ? '' : '${date.year}年'}${date.month}月${date.day}日 ';
  String pad(int n) => n.toString().padLeft(2, '0');
  return '$prefix${pad(date.hour)}:${pad(date.minute)}';
}

class MessageHeader extends StatelessWidget {
  const MessageHeader(this.row, {super.key, this.showSender = true});
  final Json row;
  final bool showSender;
  @override
  Widget build(BuildContext context) {
    if (row['role'] != 'user' || row['interaction'] == 'response') {
      return const SizedBox.shrink();
    }
    final time = messageClock(row['timestamp']);
    final sender = showSender && delegatedInput(row);
    if (time.isEmpty && !sender) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (time.isNotEmpty)
            Center(
              child: Text(
                time,
                semanticsLabel: '发送时间 $time',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          if (sender)
            Text(
              '由 ChatGPT 发来',
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
        ],
      ),
    );
  }
}

class ContextCompaction extends StatelessWidget {
  const ContextCompaction({super.key});
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.compress, size: 16, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              '已整理上下文',
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}
