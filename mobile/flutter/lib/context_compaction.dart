import 'package:flutter/material.dart';
import 'transport.dart';

class ContextCompaction extends StatefulWidget {
  const ContextCompaction(this.row, {super.key});
  final Json row;
  @override
  State<ContextCompaction> createState() => _ContextCompactionState();
}

class _ContextCompactionState extends State<ContextCompaction> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    final detail = str(widget.row['text']).trim();
    const label = '上下文已自动压缩';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            button: true,
            expanded: expanded,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => expanded = !expanded),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 42),
                child: Row(
                  children: [
                    Icon(Icons.compress, size: 18, color: color),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: color,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                      size: 16,
                      color: color,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.only(left: 26, right: 8, bottom: 8),
              child: Text(
                detail.isNotEmpty && detail != label && detail != '已整理上下文'
                    ? detail
                    : '较早的对话已压缩，为后续消息腾出空间。',
                style: theme.textTheme.bodySmall?.copyWith(color: color),
              ),
            ),
        ],
      ),
    );
  }
}
