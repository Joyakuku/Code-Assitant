import 'reading_position.dart';
import 'side_chat.dart';
import 'return_positions.dart';
import 'transport.dart';

// Keep only identity digests and optional coordinates in memory. The next
// visit must obtain the thread, access and messages from a fresh read.
class SideReturn {
  SideReturn(SideReader reader, this.position)
    : id = reader.thread.chat.id,
      temporary = reader.thread.temporary,
      directory = str(reader.thread.chat.row['cwd']),
      identity = bindingDigest(reader.view!.snapshot.binding);

  final String id, identity;
  final String directory;
  final bool temporary;
  final SidePosition? position;

  SideThread? resolve(SideDirectory list) {
    final t = list.find(id);
    return t != null &&
            !t.archived &&
            t.temporary == temporary &&
            str(t.chat.row['cwd']) == directory
        ? t
        : null;
  }
}

class SidePosition {
  SidePosition._(this.binding, this._anchor);
  final String binding;
  final ReadingPosition _anchor;

  factory SidePosition.at(
    SideReader reader,
    List<Json> items,
    int index,
    double offset,
  ) {
    return SidePosition._(
      bindingDigest(reader.view!.snapshot.binding),
      ReadingPosition.capture(items, index, offset),
    );
  }

  ReadingPosition? locate(SideReader reader) {
    if (!reader.current ||
        reader.invalid ||
        binding != bindingDigest(reader.binding ?? '')) {
      return null;
    }
    return _anchor.resolve(reader.messages, earlier: false);
  }

  Future<ReadingPosition?> restore(
    SideReader reader, {
    bool Function()? current,
  }) async {
    if (reader.invalid ||
        !reader.current ||
        binding != bindingDigest(reader.binding ?? '')) {
      return null;
    }
    final visited = <String>{};
    for (int i = 0; i < 3; i++) {
      if (current?.call() == false) return null;
      if (reader.messages.any((m) => m['key'] == _anchor.key) ||
          reader.before.isEmpty ||
          !visited.add(reader.before)) {
        break;
      }
      await reader.older();
      if (!reader.current ||
          reader.invalid ||
          binding != bindingDigest(reader.binding ?? '')) {
        return null;
      }
    }
    return locate(reader);
  }
}
