import 'dart:convert';
import 'return_positions.dart';
import 'tasks.dart';

// Only keep digests, coordinates and folding state. A saved task identifier
// is never sent back to the gateway. Resolve it from the new directory.
String _member(TaskRow row) => bindingDigest(
  jsonEncode([
    row.deep,
    row.id,
    row.depth,
    row.data['parentId'],
    row.data['kind'],
    row.title,
    row.data['archived'],
    row.data['role'],
    row.data['path'],
  ]),
);

String _listDigest(Iterable<TaskRow> items) => bindingDigest(
  jsonEncode([
    for (final row in items) [_member(row), row.subtitle, row.expandable],
  ]),
);

String _detailDigest(Iterable<TaskBlock> blocks) => bindingDigest(
  jsonEncode([
    for (final block in blocks) [block.label, block.output, block.body],
  ]),
);

class TaskReturn {
  TaskReturn(TaskList list, this.pixels, [this.child])
    : count = list.items.length,
      digest = _listDigest(list.items);
  final int count;
  final String digest;
  final double pixels;
  final TaskSelection? child;

  double offset(TaskList next) =>
      next.items.length >= count &&
          _listDigest(next.items.take(count)) == digest
      ? pixels
      : 0;

  TaskRow? resolve(TaskList next) => child == null
      ? null
      : next.items
            .where((r) => r.expandable && _member(r) == child!.identity)
            .singleOrNull;
}

class TaskSelection {
  TaskSelection(TaskRow row, TaskDetail detail, this.pixels, Set<int> open)
    : identity = _member(row),
      count = detail.blocks.length,
      digest = _detailDigest(detail.blocks),
      expanded = Set.unmodifiable(open);
  final String identity, digest;
  final double pixels;
  final int count;
  final Set<int> expanded;

  bool matches(TaskRow row, TaskDetail next) =>
      identity == _member(row) &&
      next.blocks.length >= count &&
      _detailDigest(next.blocks.take(count)) == digest;
}
