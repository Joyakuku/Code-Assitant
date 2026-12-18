import 'package:flutter/material.dart';
import 'reading_position.dart';
import 'transport.dart';

/// Hold only row identities, in the same order as the search results.
/// Live arrivals do not reorder the user's search. Recheck a destination
/// before moving, including text from a long body which may be evicted.
class SearchCursor extends ReadingPosition {
  SearchCursor._(this.results, this.index, this.origin)
    : super(
        results[index].key,
        results[index].version,
        0,
        term: results[index].term,
      );
  factory SearchCursor.at(
    List<MessageHit> hits,
    int index, {
    ReadingPosition? origin,
  }) => SearchCursor._(
    List.unmodifiable(hits.map((hit) => hit.position)),
    index,
    origin?.coordinates,
  );
  // The main conversation is remounted for each jump. Carry only the
  // pre-search coordinates through those jumps, never a previous query.
  final ReadingPosition? origin;
  final List<ReadingPosition> results;
  final int index;

  SearchCursor? move(int step, List<Json> messages) {
    final next = (index + step) % results.length;
    final destination = results[next];
    final row = messages.where(destination.matches).singleOrNull;
    if (row == null || findMessages([row], term).isEmpty) return null;
    return SearchCursor._(results, next, origin);
  }
}

class SearchControls extends StatelessWidget {
  const SearchControls(
    this.mark, {
    super.key,
    required this.messages,
    required this.onMove,
    required this.onClose,
    this.onReturn,
  });
  final ReadingPosition? mark;
  final List<Json>? Function() messages;
  final ValueChanged<ReadingPosition> onMove;
  final VoidCallback onClose;
  final bool Function()? onReturn;

  @override
  Widget build(BuildContext context) {
    final cursor = mark;
    if (cursor is! SearchCursor) {
      return const SizedBox.shrink();
    }
    final count = cursor.results.length, number = cursor.index + 1;
    void move(int step) {
      if (!context.mounted ||
          ModalRoute.of(context)?.isCurrent != true ||
          context.widget != this) {
        return;
      }
      final rows = messages();
      if (rows == null) return;
      final next = cursor.move(step, rows);
      if (next != null) {
        onMove(next);
      } else {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('匹配的消息已变化，请重新搜索。')));
      }
    }

    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        bottom: false,
        child: Row(
          children: [
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '$number / $count',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                semanticsLabel: '第 $number 条匹配，共 $count 条',
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            if (onReturn != null)
              IconButton(
                tooltip: '返回查找前的位置',
                icon: const Icon(Icons.undo_rounded),
                onPressed: () {
                  if (!context.mounted ||
                      context.widget != this ||
                      ModalRoute.of(context)?.isCurrent != true ||
                      messages() == null) {
                    return;
                  }
                  if (!onReturn!()) {
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(
                        const SnackBar(content: Text('原阅读位置已变化，已保留当前位置。')),
                      );
                  }
                },
              ),
            if (count > 1)
              IconButton(
                tooltip: '上一条匹配',
                onPressed: () => move(-1),
                icon: const Icon(Icons.keyboard_arrow_up_rounded),
              ),
            if (count > 1)
              IconButton(
                tooltip: '下一条匹配',
                onPressed: () => move(1),
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
              ),
            IconButton(
              tooltip: '结束查找',
              onPressed: () {
                if (context.mounted &&
                    context.widget == this &&
                    ModalRoute.of(context)?.isCurrent == true) {
                  onClose();
                }
              },
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
  }
}
