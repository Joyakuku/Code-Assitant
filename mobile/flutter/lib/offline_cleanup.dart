part of 'offline.dart';

// Only fingerprints cross the confirmation dialog, never a cache of private
// draft bodies or a query to be evaluated against a different account.
class OfflineCleanup {
  OfflineCleanup._(
    this._shelf,
    this._rows,
    this.copies,
    this.drafts,
    this.messages,
    this.edits,
  );
  final OfflineShelf _shelf;
  final Map<String, String> _rows;
  final int copies, drafts, messages, edits;
  String get account => _shelf._owner.substring(0, 8);
  String get host => _shelf.host;
  bool _used = false;
}

class OfflineCleanupBlocked extends StateError {
  OfflineCleanupBlocked() : super('有待核对的发送、附件或异常待发记录。请先回到原会话核对。');
}

extension OfflineCleanupActions on OfflineShelf {
  Future<OfflineCleanup> prepareCleanup({
    required bool Function() disconnected,
  }) => library._serial(() => _scanCleanup(disconnected));

  Future<({LocalDraft draft, String? raw, String stamp})> _cleanupRow(
    OfflineEntry entry,
  ) async {
    _require(_readingScope(entry) != null);
    final draft = await _readFields(entry);
    if (draft.locked ||
        draft.box.damaged ||
        draft.box.items.any((m) => m.state == MailState.checking) ||
        DraftAttachment.restore(
          draft._source['files'],
        ).any((f) => f.checking)) {
      throw OfflineCleanupBlocked();
    }
    _require(!entry.draftOnly || draft.occupied);
    final raw = await library.io.read('offline-edit:${draft._key}');
    await _guard();
    return (
      draft: draft,
      raw: raw,
      stamp: _digest(
        jsonEncode([
          entry.header,
          entry.size,
          entry.draftOnly,
          draft._source,
          raw,
        ]),
      ),
    );
  }

  Future<OfflineCleanup> _scanCleanup(bool Function() live) async {
    _require(live() && library.io is DraftDirectoryPort);
    final list = await _directory();
    _require(
      live() &&
          !list.incomplete &&
          (list.entries.isNotEmpty || this is _CleanupOnlyShelf),
    );
    final stamps = <String, String>{};
    int copies = 0, drafts = 0, messages = 0, edits = 0;
    for (final entry in list.entries) {
      _require(live() && !stamps.containsKey(entry.id));
      final row = await _cleanupRow(entry);
      stamps[entry.id] = row.stamp;
      if (!entry.draftOnly) copies++;
      if (row.draft.text.isNotEmpty || row.draft.extras.isNotEmpty) drafts++;
      messages += row.draft.box.items.length;
      if (row.raw != null) edits++;
    }
    _require(live());
    return OfflineCleanup._(this, stamps, copies, drafts, messages, edits);
  }

  Future<void> clearAccount(
    OfflineCleanup plan, {
    required bool Function() disconnected,
  }) => library._serial(() async {
    _require(identical(plan._shelf, this) && !plan._used && disconnected());
    plan._used = true;
    final fresh = await _scanCleanup(disconnected);
    _require(
      fresh._rows.length == plan._rows.length &&
          fresh._rows.entries.every((e) => plan._rows[e.key] == e.value),
    );
    final list = await _directory();
    _require(!list.incomplete && list.entries.length == plan._rows.length);
    for (final entry in list.entries) {
      _require(disconnected());
      final row = await _cleanupRow(entry);
      _require(disconnected() && row.stamp == plan._rows[entry.id]);
      final draft = row.draft;
      final expected = OfflineEdit._(this, draft, row.raw)._expected;
      final changes = <String, String?>{
        for (final field in draft._source.keys) '$field:${draft._key}': null,
        'offline-edit:${draft._key}': null,
      };
      if (changes.keys.any((name) => expected[name] != null)) {
        _require(await library.io.replaceDraft(expected, changes));
        await library.cursors.write(draft._key, '', null);
      }
      if (!entry.draftOnly) {
        await _guard();
        _require(disconnected());
        _require(
          await library._call({
                ..._route,
                'op': 'drop',
                'id': entry.id,
                'expectedHeader': entry.header,
              }) ==
              true,
        );
      }
    }
    final remaining = await _directory();
    _require(
      disconnected() && !remaining.incomplete && remaining.entries.isEmpty,
    );
  });
}
