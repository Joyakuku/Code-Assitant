part of 'offline.dart';

extension OfflineQuoteSource on OfflineEntry {
  bool get canQuote {
    if (damaged || draftOnly) return false;
    try {
      final data = jsonDecode(header) as Json;
      final binding = jsonDecode(data['binding']) as List;
      final [String provider, String origin, String chat] =
          jsonDecode(binding.first) as List;
      return data['canQuote'] == true &&
          binding.length == 7 &&
          _hash.hasMatch(str(binding[1])) &&
          origin.isNotEmpty &&
          chat.isNotEmpty &&
          const ['codex', 'deepseek'].contains(provider.split(':').first);
    } catch (_) {
      return false;
    }
  }
}

extension LocalQuoting on OfflineShelf {
  // Resolve the selection against the sealed original, not text supplied by
  // a widget. A replaced archive or an edited/locked draft invalidates it.
  Future<void> quoteAnswer(
    OfflineEdit editor,
    Json answer, {
    TextSelection? selection,
    QuoteSlice? slice,
    required bool Function() disconnected,
  }) => library._serial(() async {
    final entry = editor.original.entry;
    _require(slice == null || selection == null);
    _require(!retained && entry.canQuote && disconnected());
    editor._verify(this, editor.original);
    final raw = await _call('get', {'id': entry.id});
    _require(disconnected() && raw is Map && raw['header'] == entry.header);
    final records =
        jsonDecode(utf8.decode((raw as Map)['body'] as Uint8List)) as List;
    final row = records.whereType<Json>().singleWhere(
      (r) => r['key'] == answer['key'],
    );
    final text = str(row['text']);
    _require(
      records.length == entry.count &&
          row['role'] == 'assistant' &&
          row['truncated'] != true &&
          row['version'] == answer['version'] &&
          text == answer['text'] &&
          text.trim().isNotEmpty &&
          str(row['key']).isNotEmpty,
    );
    if (selection != null) {
      _require(DraftCursor.valid(text, selection) && !selection.isCollapsed);
    }
    final next = editor.original.quotes.add(
      slice?.resolve(text) ?? selection?.textInside(text) ?? text,
      row['key'],
    );
    await _writeQuotes(editor, next, disconnected);
  });

  // A saved process is a nested record. Never grant a step the ability to
  // quote a neighbouring step, the whole process or a partially saved field.
  Future<void> quoteActivity(
    OfflineEdit editor,
    Json parent,
    Json step,
    ActivityPart part,
    QuoteSlice slice, {
    required bool Function() disconnected,
  }) => library._serial(() async {
    final entry = editor.original.entry;
    _require(!retained && entry.canQuote && disconnected());
    editor._verify(this, editor.original);
    final raw = await _call('get', {'id': entry.id});
    _require(disconnected() && raw is Map && raw['header'] == entry.header);
    final records =
        jsonDecode(utf8.decode((raw as Map)['body'] as Uint8List)) as List;
    _require(records.length == entry.count && str(parent['key']).isNotEmpty);
    final root = records.whereType<Json>().singleWhere(
      (r) => r['key'] == parent['key'],
    );
    _require(
      root['version'] == parent['version'] && root['role'] == parent['role'],
    );
    final row = rows(root['steps']).singleWhere((r) => r['key'] == step['key']);
    _require(
      str(row['key']).isNotEmpty &&
          row['role'] == 'activity' &&
          row['kind'] != 'reasoning' &&
          row['truncated'] != true &&
          const [
            'role',
            'kind',
            'version',
            'text',
            'activityInputLength',
            'activityOutputOffset',
          ].every((key) => row[key] == step[key]),
    );
    final fragments = activityFragments(row);
    final original =
        part == ActivityPart.body &&
            !row.containsKey('activityInputLength') &&
            !row.containsKey('activityOutputOffset')
        ? str(row['text'])
        : fragments?[part];
    _require(original != null && original.trim().isNotEmpty);
    final next = editor.original.quotes.add(
      slice.resolve(original!),
      row['key'],
    );
    await _writeQuotes(editor, next, disconnected);
  });

  Future<void> removeQuote(
    OfflineEdit editor,
    DraftQuote quote, {
    required bool Function() disconnected,
  }) => library._serial(() async {
    _require(disconnected());
    editor._verify(this, editor.original);
    await _draft(editor.original.entry);
    await _writeQuotes(
      editor,
      editor.original.quotes.remove(quote),
      disconnected,
    );
  });

  Future<void> _writeQuotes(
    OfflineEdit editor,
    DraftQuotes next,
    bool Function() disconnected,
  ) async {
    final draft = editor.original;
    final name = 'quotes:${draft._key}';
    final encoded = next.encoded;
    final changes = <String, String?>{name: encoded};
    final io = library.io;
    if (io is DraftDirectoryPort) {
      (io as DraftDirectoryPort).describeDraft(
        draft._key,
        draft.entry.title,
        draft.entry.project,
        draft.entry.application,
      );
    }
    if (editor._raw != null) {
      final previous = OfflineEdit._(this, draft, editor._raw);
      if (previous.restored != null) {
        // A quotes-only locator must survive until its interrupted body is saved.
        _require(
          !draft.entry.draftOnly ||
              encoded != null ||
              draft.text.isNotEmpty ||
              draft.box.occupied ||
              draft.extras.length > 1,
        );
        final data = jsonDecode(editor._raw!) as List;
        data[1] = editor._fingerprint({...draft._source, 'quotes': encoded});
        changes[editor._name] = jsonEncode(data);
      } else {
        // Removing the last quote must not revive an older, unrelated edit.
        changes[editor._name] = null;
      }
    }
    await _guard();
    editor._verify(this, draft);
    _require(
      disconnected() &&
          await library.io.replaceDraft(editor._expected, changes),
    );
    _require(await library.io.read(name) == encoded && disconnected());
    await _guard();
  }
}
