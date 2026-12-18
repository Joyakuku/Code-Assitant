part of 'body_reader.dart';

bool _emptyList(Object? value) =>
    value == null || value is List && value.isEmpty;

bool _plainTail(Snapshot s, Json row) =>
    _identity(s, row) != null &&
    row['role'] == 'assistant' &&
    row['kind'] == 'agentMessage' &&
    row['interaction'] == null &&
    row['turnCompletionKnown'] != false &&
    row['turnError'] != true &&
    str(row['turnError']).isEmpty &&
    ['inProgress', 'completed'].contains(row['turnStatus']) &&
    _emptyList(row['attachments']) &&
    _emptyList(row['files']) &&
    _emptyList(s.wire['files']) &&
    s.meta['temporary'] != true &&
    s.wire['temporary'] != true &&
    RegExp(r'^[a-f0-9]{64}$').hasMatch(s.account);

/// A read hint tied to one immutable recent snapshot. The request never
/// contains the text or a hash of it. Only the server sends a digest.
class BodyTail {
  BodyTail._(
    this.shelf,
    this.epoch,
    this.previous,
    this.row,
    this.body,
    this.points,
  );
  final BodyShelf shelf;
  final int epoch, points;
  final Snapshot previous;
  final Json row;
  final CheckedBody body;
  String get query => '&tailFrom=${row['key']}:$points';

  static BodyTail? offer(BodyShelf? shelf, Snapshot previous) {
    if (shelf == null) return null;
    final row = rows(previous.wire['rows']).lastOrNull;
    if (row == null || !_plainTail(previous, row)) return null;
    final body = shelf.lookup(previous, row);
    if (body == null ||
        !body.complete ||
        !body.textOnly ||
        body.files.isNotEmpty ||
        body.text.length < 4096 ||
        !body.text.startsWith(row['text'])) {
      return null;
    }
    final points = body.text.runes.length;
    if (points < 1 || points >= 262144) return null;
    return BodyTail._(shelf, shelf.epoch, previous, row, body, points);
  }

  void accept(Snapshot fresh) {
    if (epoch != shelf.epoch ||
        !identical(shelf.lookup(previous, row), body) ||
        previous.binding != fresh.binding ||
        previous.meta['temporary'] != fresh.meta['temporary'] ||
        jsonEncode(previous.meta['attachedParent']) !=
            jsonEncode(fresh.meta['attachedParent'])) {
      return;
    }
    final proof = obj(fresh.wire['bodyPrefix']);
    final next = rows(fresh.wire['rows']).lastOrNull;
    final length = proof['length'];
    if (next == null ||
        !_plainTail(fresh, next) ||
        next['version'] == row['version'] ||
        [
          'key',
          'turnId',
          'role',
          'kind',
          'phase',
          'interaction',
          'detailCursor',
        ].any((k) => row[k] != next[k]) ||
        row['turnStatus'] == 'completed' && next['turnStatus'] != 'completed' ||
        proof['key'] != row['key'] ||
        proof['points'] is! int ||
        proof['points'] != points ||
        length is! int ||
        length <= points ||
        length > 262144 ||
        !body.text.startsWith(next['text']) ||
        proof['sha256'] != sha256.convert(utf8.encode(body.text)).toString()) {
      return;
    }
    // Never promote attachment descriptors or complete-answer metadata.
    // The new detail and source checks still have to succeed.
    shelf._keep(
      _identity(fresh, next)!,
      CheckedBody(body.text, false, const {}, length: length),
    );
  }
}
