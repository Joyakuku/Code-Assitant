part of 'offline.dart';

// Only an authenticated copy can supply the original binding. Neither a
// title nor a session digest can recover the encrypted editor's field names.
extension OfflineIndex on OfflineShelf {
  Future<({int scanned, int restored, int skipped})> restoreDraftIndex({
    required bool Function() disconnected,
  }) => library._serial(() async {
    final io = library.io;
    _require(
      disconnected() && io is DraftDirectoryPort && this is! _CleanupOnlyShelf,
    );
    final port = io as DraftDirectoryPort;
    final before = await _locations();
    _require(!before.incomplete && disconnected());
    final copies = await _list();
    final seen = <String>{};
    final candidates = <String>{};
    int skipped = 0;
    for (final copy in copies) {
      _require(disconnected() && seen.add(copy.id));
      final scope = _readingScope(copy);
      if (scope == null) {
        skipped++;
        continue;
      }
      if (before.rows.containsKey(copy.id)) continue;
      final binding = jsonDecode(copy.header)['binding'] as String;
      final key = jsonEncode([scope, binding]);
      try {
        // Require the same seven-part main-session binding and account hash
        // accepted by the directory before reading even one editor field.
        _validateEditor(scope, binding, copy.title, copy.application);
      } catch (_) {
        skipped++;
        continue;
      }
      await _guard();
      _require(disconnected());
      port.describeDraft(key, copy.title, copy.project, copy.application);
      // The private store backfills occupancy and labels on these exact
      // reads. Never rewrite a source field or open the conversation body.
      for (final type in DraftUsage.fields) {
        await _guard();
        _require(disconnected());
        await io.read('$type:$key');
      }
      candidates.add(copy.id);
    }
    _require(disconnected());
    final after = await _locations();
    _require(disconnected() && !after.incomplete);
    return (
      scanned: candidates.length,
      restored: candidates.where(after.rows.containsKey).length,
      skipped: skipped,
    );
  });
}
