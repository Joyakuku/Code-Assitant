part of 'offline.dart';

// This journal is never a draft or an outbox item. It is only read after the
// original offline entry has passed the current owner's access checks.
class OfflineEdit {
  OfflineEdit._(this._shelf, this.original, this._raw) {
    _stamp = _fingerprint(original._source);
    if (_raw == null || original.locked) return;
    try {
      if (jsonDecode(_raw!) case [1, String stamp, String text, final cursor]
          when stamp == _stamp &&
              text.length <= 100000 &&
              text != original.text &&
              (cursor == null || cursor is String)) {
        restored = DraftCursor.value(
          text,
          DraftCursor.parse(text, cursor as String?),
        );
      }
    } catch (_) {
      // An old, malformed or mismatched edit cannot replace the stored draft.
    }
  }

  String _fingerprint(Map<String, String?> source) => _digest(
    jsonEncode([
      {
        _shelf.library._key(_shelf.host):
            _shelf._account?._marker ?? _shelf._owner,
      },
      original._key,
      source,
    ]),
  );
  final OfflineShelf _shelf;
  final LocalDraft original;
  String? _raw;
  late final String _stamp;
  TextEditingValue? restored;
  String get _name => 'offline-edit:${original._key}';
  Map<String, String?> get _expected => {
    ..._shelf._routeCheck,
    for (final field in original._source.entries)
      '${field.key}:${original._key}': field.value,
    'pending:${original._key}': null,
    _name: _raw,
  };
  TextEditingValue? _latest;
  Future<bool>? _pending;
  bool failed = false;
  bool get busy => _pending != null;
  bool get hasCheckpoint => busy || _raw != null;

  void _verify(OfflineShelf shelf, LocalDraft draft) {
    _require(
      identical(_shelf, shelf) &&
          identical(original, draft) &&
          !failed &&
          !busy &&
          !original.locked,
    );
  }

  // Only an edit made while unlocked can be queued. On backgrounding, the
  // last queued value can finish without reopening the record. Each commit
  // atomically compares the route, source data, receipt and prior journal.
  Future<bool> stage(
    TextEditingValue value, {
    required bool Function() disconnected,
  }) {
    _shelf._checkAccess();
    _require(
      disconnected() &&
          !original.locked &&
          !failed &&
          value.text.length <= 100000,
    );
    _latest = DraftCursor.value(value.text, value.selection);
    final running = _pending;
    if (running != null) return running;
    final done = Completer<bool>();
    _pending = done.future;
    unawaited(
      _shelf.library._serial(() async {
        try {
          while (_latest != null) {
            final next = _latest!;
            _latest = null;
            final raw = next.text == original.text
                ? null
                : jsonEncode([
                    1,
                    _stamp,
                    next.text,
                    DraftCursor.encode(next.text, next.selection),
                  ]);
            if (raw == _raw) continue;
            _require(_shelf._revision == _shelf.library._revision(_shelf.host));
            _require(
              await _shelf.library.io.replaceDraft(_expected, {_name: raw}),
            );
            _raw = raw;
          }
        } catch (_) {
          failed = true;
          _latest = null;
        } finally {
          _pending = null;
          done.complete(!failed);
        }
      }),
    );
    return done.future;
  }

  bool matches(OfflineEdit other) =>
      !failed &&
      _stamp == other._stamp &&
      _raw == other._raw &&
      original.locked == other.original.locked &&
      original.entry.header == other.original.entry.header;

  Future<bool> settle() async => await _pending ?? !failed;
}

extension OfflineEditing on OfflineShelf {
  Future<OfflineEdit> beginEdit(
    OfflineEntry entry, {
    required bool Function() disconnected,
  }) => library._serial(() async {
    _require(disconnected());
    final original = await _draft(entry);
    final raw = original.locked
        ? null
        : await library.io.read('offline-edit:${original._key}');
    await _guard();
    _require(disconnected());
    return OfflineEdit._(this, original, raw);
  });
}
