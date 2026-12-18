import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'transport.dart';

// Coordinates belong to one verified conversation. Only the local encrypted
// bookmark stores the optional row digest and one independent fallback.
class ReadingPosition {
  const ReadingPosition(
    this.key,
    this.version,
    this.offset, {
    this.term = '',
    this.digest = '',
    this.neighbor,
  });
  final String term;
  final String key, version, digest;
  final double offset;
  final ReadingPosition? neighbor;

  static String _digest(Json row) =>
      sha256.convert(utf8.encode(jsonEncode(row))).toString();

  factory ReadingPosition.at(Json row, [double offset = 0]) {
    final version = str(row['version']);
    return ReadingPosition(
      str(row['key']),
      version,
      offset,
      digest: version.isEmpty ? _digest(row) : '',
    );
  }

  // Capture the next visible item, or the preceding item at the end of
  // the projected list. Never carry the old pixel offset to another row.
  factory ReadingPosition.capture(List<Json> items, int index, double offset) {
    final primary = ReadingPosition.at(items[index], offset.clamp(0, 1000000));
    if (items.length == 1) return primary;
    final adjacent = ReadingPosition.at(
      items[index + 1 < items.length ? index + 1 : index - 1],
    );
    if (adjacent.key.isEmpty || adjacent.key == primary.key) return primary;
    return ReadingPosition(
      primary.key,
      primary.version,
      primary.offset,
      digest: primary.digest,
      neighbor: adjacent,
    );
  }

  ReadingPosition get coordinates => term.isEmpty
      ? this
      : ReadingPosition(
          key,
          version,
          offset,
          digest: digest,
          neighbor: neighbor,
        );

  bool matches(Json row) =>
      key.isNotEmpty &&
      row['key'] == key &&
      str(row['version']) == version &&
      (digest.isEmpty || digest == _digest(row));

  bool unique(List<Json> items) {
    final row = items.where((r) => r['key'] == key).singleOrNull;
    return row != null && matches(row);
  }

  // The first row in a partial page may be the immediate successor of
  // an exact match on the next page. Give the exact match priority.
  ReadingPosition? resolve(List<Json> items, {required bool earlier}) {
    if (unique(items)) return this;
    if (items.where((r) => r['key'] == key).take(2).length > 1) return null;
    final other = neighbor;
    if (other == null || !other.unique(items)) return null;
    if (earlier &&
        items.first['key'] == other.key &&
        !items.any((r) => r['key'] == key)) {
      return null;
    }
    return other;
  }

  List<Object> get _point => [key, version, digest];
  String get encoded => neighbor == null && digest.isEmpty
      ? jsonEncode([key, version, offset])
      : jsonEncode([2, _point, offset, neighbor?._point]);

  static ReadingPosition? _readPoint(Object? point, double offset) {
    if (point case [String key, String version, String digest]) {
      if (key.isNotEmpty &&
          offset.isFinite &&
          offset >= 0 &&
          offset <= 1000000 &&
          (version.isEmpty
              ? RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)
              : digest.isEmpty)) {
        return ReadingPosition(key, version, offset, digest: digest);
      }
    }
    return null;
  }

  static ReadingPosition? parse(String? raw) {
    if (raw == null || raw.length > 4096) return null;
    try {
      final value = jsonDecode(raw);
      if (value case [String key, String version, num offset]) {
        // Old unversioned coordinates have no proof of unchanged content.
        return _readPoint([key, version, ''], offset.toDouble());
      }
      if (value case [2, final point, num offset, final next]) {
        final mark = _readPoint(point, offset.toDouble());
        if (mark == null || next == null) return mark;
        final other = _readPoint(next, 0);
        if (other == null || other.key == mark.key) return null;
        return ReadingPosition(
          mark.key,
          mark.version,
          mark.offset,
          digest: mark.digest,
          neighbor: other,
        );
      }
    } catch (_) {}
    return null;
  }
}

// One pending save per conversation. A delayed write must not resurrect a
// cleared bookmark or replace a more recent scroll after a fast reopen.
class ReadingBookmarks {
  ReadingBookmarks(this.io);
  final Transport io;
  final _writes = <String, Future<void>>{};
  final _latest = <String, String?>{};
  Future<void> save(String key, String? data) {
    _latest[key] = data;
    return _writes.putIfAbsent(
      key,
      () => Future.microtask(() async {
        try {
          while (_latest.containsKey(key)) {
            final next = _latest.remove(key);
            try {
              await io.save('reading:$key', next);
            } catch (_) {
              // Local reading hints never interrupt editing or streaming.
            }
          }
        } finally {
          _writes.remove(key);
        }
      }),
    );
  }

  Future<void> drain(String key) async {
    while (_writes.containsKey(key)) {
      await _writes[key];
    }
  }

  Future<ReadingPosition?> read(String key) async {
    try {
      while (_writes.containsKey(key)) {
        await _writes[key];
      }
      return ReadingPosition.parse(await io.read('reading:$key'));
    } catch (_) {
      return null;
    }
  }
}

bool delegatedInput(Json row) =>
    row['role'] == 'user' &&
    row['interaction'] != 'response' &&
    row['kind'] == 'functionCallOutput';

String inputAuthor(Json row) => delegatedInput(row) ? '由 ChatGPT 发来' : '我';

class MessageHit {
  MessageHit(this.position, this.label, this.preview, this.start, this.end);
  final ReadingPosition position;
  final String label, preview;
  final int start, end;
}

RegExp searchPattern(String term) =>
    RegExp(RegExp.escape(term), caseSensitive: false, unicode: true);

List<MessageHit> findMessages(List<Json> messages, String input) {
  final query = input.trim();
  if (query.isEmpty || query.length > 200) return const [];
  final matcher = searchPattern(query);
  final hits = <MessageHit>[];
  for (final row in messages.reversed) {
    final position = ReadingPosition(
      str(row['key']),
      str(row['version']),
      0,
      term: query,
    );
    if (position.key.isEmpty) continue;
    final body = [
      str(row['title']),
      str(row['text']),
      str(row['output']),
      for (final file in rows(row['attachments'])) str(file['name']),
    ].where((s) => s.isNotEmpty).join('\n');
    final match = matcher.firstMatch(body);
    if (match == null) continue;
    var from = (match.start - 40).clamp(0, body.length),
        to = (match.end + 70).clamp(0, body.length);
    if (from > 0 && (body.codeUnitAt(from) & 0xfc00) == 0xdc00) from--;
    if (to < body.length && (body.codeUnitAt(to) & 0xfc00) == 0xdc00) to++;
    final prefix = from > 0 ? '…' : '';
    final preview =
        prefix + body.substring(from, to) + (to < body.length ? '…' : '');
    hits.add(
      MessageHit(
        position,
        switch (row['role']) {
          'user' => inputAuthor(row),
          'assistant' => '回复',
          _ => '执行记录',
        },
        preview,
        match.start - from + prefix.length,
        match.end - from + prefix.length,
      ),
    );
  }
  return hits;
}
