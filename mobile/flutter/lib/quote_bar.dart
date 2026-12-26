import 'package:flutter/material.dart';
import 'draft_quotes.dart';

class QuoteBar extends StatelessWidget {
  const QuoteBar(
    this.quotes,
    this.text, {
    super.key,
    required this.current,
    required this.changes,
    required this.latest,
    this.remove,
  });
  final DraftQuotes quotes;
  final String text;
  final bool Function() current;
  final Listenable changes;
  final DraftQuotes Function() latest;
  final Future<void> Function(DraftQuote)? remove;

  Future<void> show(BuildContext context, int index) async {
    if (!current()) return;
    final quote = quotes.items[index];
    await showModalBottomSheet<void>(
      context: context,
      sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => ListenableBuilder(
        listenable: changes,
        builder: (_, _) => !current() || !identical(latest(), quotes)
            ? const SafeArea(child: ListTile(title: Text('引用已变化，请返回原会话')))
            : SafeArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(ctx).height * .65,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        title: Text('引用 ${index + 1} / ${quotes.items.length}'),
                        trailing: IconButton(
                          tooltip: '收起引用',
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ),
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                          child: SelectableText(
                            quote.text,
                            style: Theme.of(ctx).textTheme.bodyLarge,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!quotes.fits(text))
          Text(
            '正文与引用合计超过 100000 字符，请缩短后发送',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final (index, quote) in quotes.items.indexed)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: InputChip(
                    key: ObjectKey(quote),
                    tooltip: '查看引用 ${index + 1}',
                    deleteButtonTooltipMessage: '移除引用 ${index + 1}',
                    avatar: const Icon(Icons.format_quote, size: 18),
                    label: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width * .45,
                      ),
                      child: Text(
                        '${index + 1} · ${quote.text.characters.take(60)}',
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                    ),
                    onPressed: () => show(context, index),
                    onDeleted: remove == null
                        ? null
                        : () async {
                            if (!current()) return;
                            try {
                              await remove!(quote);
                            } catch (_) {
                              if (context.mounted && current()) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('未能移除引用，请核对草稿')),
                                );
                              }
                            }
                          },
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}
