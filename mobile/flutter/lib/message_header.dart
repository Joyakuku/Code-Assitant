import 'reading_position.dart';
import 'timeline_clock.dart';
import 'package:flutter/material.dart';
import 'transport.dart';

// The timeline may supply milliseconds or an ISO timestamp with an explicit
// zone. Never substitute synchronization, receipt or file modification time.
String messageClock(Object? value, {DateTime? now}) {
  DateTime? date;
  if (value is num &&
      value.isFinite &&
      value >= 1 &&
      value <= 8640000000000000) {
    date = DateTime.fromMillisecondsSinceEpoch(value.toInt());
  } else if (value is String) {
    date = zonedInstant(value)?.toLocal();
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
