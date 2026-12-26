import 'dart:async';
import 'dart:convert';
import 'preferences.dart';
import 'image_digest.dart';
import 'draft_quotes.dart';
import 'agent_notice.dart';
import 'quote_selection.dart';
import 'activity_copy.dart' show ActivityPart;
import 'activity_fragments.dart';
import 'draft_usage.dart';
import 'draft_cursor.dart';
import 'package:flutter/services.dart' show TextSelection, TextEditingValue;
import 'outbox.dart';
import 'slash_input.dart';
import 'dart:typed_data';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'gateway.dart';
import 'documents.dart';
import 'composer.dart';
import 'attachments.dart';
import 'transport.dart';
part 'offline_transfer.dart';
part 'retained_records.dart';
part 'offline_edit.dart';
part 'offline_cleanup.dart';
part 'offline_index.dart';
part 'offline_quotes.dart';
part 'offline_rejected.dart';
part 'download_cache.dart';
part 'preview_storage.dart';

String _digest(String text) => sha256.convert(utf8.encode(text)).toString();
const archiveLimit = 16 * 1024 * 1024;

void _require(bool valid) {
  if (!valid) throw StateError('离线记录不完整或身份已变化');
}

class OfflineEntry {
  final String id, title, project, application;
  final int size, count, updated;
  final bool earlier, partial, damaged;
  final String header;
  final int draftBits;
  final bool draftOnly;
  bool get hasMail => draftBits & 16 != 0;

  // The title or application label alone cannot identify an online target.
  ({String key, String binding})? onlineTarget(String currentScope) {
    if (damaged || draftOnly || header.isEmpty) return null;
    try {
      final fields = jsonDecode(header) as Json;
      final binding = fields['binding'];
      if (currentScope.isEmpty ||
          fields['scope'] != currentScope ||
          binding is! String ||
          _digest('session:$binding') != id) {
        return null;
      }
      final parts = jsonDecode(binding);
      if (parts is! List ||
          parts.length != 7 ||
          parts.first is! String ||
          !_hash.hasMatch(str(parts[1]))) {
        return null;
      }
      return (key: parts.first as String, binding: binding);
    } catch (_) {
      return null;
    }
  }

  String get draftLabel => hasMail
      ? draftBits == 16
            ? '本机待发'
            : '草稿和待发'
      : '本机草稿';

  OfflineEntry._local(
    this.id,
    this.header,
    this.title,
    this.project,
    this.application,
    this.updated,
    this.draftBits,
  ) : draftOnly = true,
      size = 0,
      count = 0,
      earlier = false,
      partial = false,
      damaged = false;

  OfflineEntry(String id, String header, int size)
    : this._from(id, header, size, jsonDecode(header) as Json);
  OfflineEntry._from(
    this.id,
    this.header,
    this.size,
    Json fields, [
    this.draftBits = 0,
  ]) : draftOnly = false,
       title = fields['title'],
       project = fields['project'],
       application = fields['app'],
       updated = fields['updated'],
       count = fields['count'],
       earlier = fields['earlier'],
       partial = fields['partial'],
       damaged = false {
    _require(
      fields['version'] == 1 &&
          fields['id'] == id &&
          count >= 0 &&
          count <= 100000 &&
          updated >= 0 &&
          updated <= 8640000000000000 &&
          title.isNotEmpty,
    );
  }
  OfflineEntry.damaged(this.id, this.size)
    : draftOnly = false,
      draftBits = 0,
      header = '',
      title = '无法读取的记录',
      project = '',
      application = '',
      updated = 0,
      count = 0,
      earlier = true,
      partial = true,
      damaged = true;
}

class ArchiveUsage {
  const ArchiveUsage(this.history, this.bytes, this.damaged);
  final int history, bytes, damaged;
}

class SavedChat {
  SavedChat(this.entry, this.messages);
  final OfflineEntry entry;
  final List<Json> messages;
  // Keep the top-level list unchanged for overlap checks and startup.
  late final List<Json> readerRows = [
    for (final row in messages) ...[row, ...rows(row['steps'])],
  ];
}

List<OfflineEntry> olderThan(
  List<OfflineEntry> entries,
  Duration age,
  DateTime now,
) {
  final cutoff = now.subtract(age).millisecondsSinceEpoch;
  return entries
      .where((e) => !e.draftOnly && !e.damaged && e.updated < cutoff)
      .toList();
}

class LocalDraft {
  LocalDraft._(
    this.entry,
    this._key,
    this.text,
    this.locked,
    this.extras,
    this.box,
    this.quotes,
    this.plain,
    this._source,
    this.cursor,
  );
  final TextSelection? cursor;
  final Outbox box;
  final DraftQuotes quotes;
  final bool plain;
  final Map<String, String?> _source;
  bool get occupied => text.isNotEmpty || box.occupied || extras.isNotEmpty;
  bool canStore(String body) =>
      !locked &&
      box.canAdd &&
      plain &&
      !SlashInput(body).reserved &&
      quotes.fits(body) &&
      (body.trim().isNotEmpty || quotes.items.isNotEmpty);
  final OfflineEntry entry;
  final String _key, text;
  final bool locked;
  final List<String> extras;
}

class OfflineAccessDenied extends StateError {
  OfflineAccessDenied() : super('登录状态已变化，请重新连接这台电脑并核验原账号。');
}

// Lazily read the encrypted headers and one selected body. The port exposes
// no HTTP path, command or draft callback, even for untrusted Markdown.
class OfflineLibrary {
  OfflineLibrary(this.io, {DraftCursors? cursors})
    : cursors = cursors ?? DraftCursors(io);
  final DraftCursors cursors;
  final Transport io;
  Future<void>? _tail;
  bool get supported => io is ArchivePort;
  Future<T> _serial<T>(Future<T> Function() job) {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return Future<T>.sync(() async {
      try {
        if (previous != null) await previous;
        return await job();
      } finally {
        if (identical(_tail, done.future)) _tail = null;
        done.complete();
      }
    });
  }

  Future<Object?> _call(Json request) =>
      (io as ArchivePort).archiveRequest(request);
  String _owner(String scope) => _digest('scope:$scope');
  Json _route(String host, String owner) => {
    'host': _digest('host:$host'),
    'owner': owner,
  };
  String _key(String host) => 'offline-owner:$host';
  final _blocked = <String>{};
  RetainedAccess? _access;
  bool _checking = false;
  static const _denied = 'rejected-v1';
  final _rejected = <String>{};
  final _revisions = <String, int>{};
  int _revision(String host) => _revisions[host] ?? 0;

  // Deny all previously issued readers synchronously. The durable marker
  // replaces only the route, never the encrypted records or receipts.
  Future<void> reject(String host) {
    if (!supported) return Future.value();
    _access?.close();
    _rejected.add(host);
    _revisions[host] = _revision(host) + 1;
    return _serial(() async {
      final key = _key(host);
      try {
        final route = await _rejectionRoute(host);
        await io.save(key, route);
        _require(await io.read(key) == route);
        if (route != _denied) await _rememberRejected(host);
      } catch (_) {
        // If replacing the pointer failed, at least remove the old grant.
        await io.save(key, null);
        _require(await io.read(key) == null);
        rethrow;
      } finally {
        if (io is PreviewTransport) {
          try {
            await _call({'op': 'previewForget', 'host': _digest('host:$host')});
          } catch (_) {
            // The route stays locked even when cache eviction fails.
          }
        }
      }
    });
  }

  Future<void> bind(String host, String scope) {
    final revision = _revision(host);
    return _serial(() async {
      if (!supported) return;
      final owner = _owner(scope);
      _access?.close();
      _require(revision == _revision(host));
      _blocked.add(host);
      final key = _key(host);
      final prior = await io.read(key);
      if (prior != owner) {
        await io.save(key, null);
        _require(await io.read(key) == null && revision == _revision(host));
        await _switchAccount(host, prior, owner);
        _require(revision == _revision(host));
        await io.save(key, owner);
        _require(await io.read(key) == owner);
      }
      if (prior?.startsWith(_detached) == true) {
        try {
          await _unlinkIndex(host);
        } catch (_) {
          // The changed per-host marker already invalidated the old row.
        }
      }
      if (io is PreviewTransport) {
        try {
          await _call({..._route(host, owner), 'op': 'previewBind'});
        } catch (_) {
          // Optional cache failure must not lock the offline archive.
        }
      }
      _require(revision == _revision(host));
      _rejected.remove(host);
      _blocked.remove(host);
    });
  }

  Future<void> forget(String host) => _serial(() async {
    if (!supported) return;
    _access?.close();
    _blocked.add(host);
    _revisions[host] = _revision(host) + 1;
    final previous = await io.read(_key(host));
    await io.save(_key(host), null);
    _require(await io.read(_key(host)) == null);
    if (io is DeviceVerification) {
      await _recordAccounts(host, []);
      await _unlinkIndex(host);
    } else if (previous?.startsWith(_detached) == true) {
      await _unlinkIndex(host);
    }
    _rejected.remove(host);
    _require(
      await _call({'op': 'forget', 'host': _digest('host:$host')}) == true,
    );
  });
  Future<OfflineShelf?> shelf(String host, {String? scope}) =>
      _serial(() async {
        if (!supported) return null;
        if (_rejected.contains(host)) throw OfflineAccessDenied();
        if (_blocked.contains(host)) return null;
        final revision = _revision(host);
        final owner = await io.read(_key(host));
        if (_isDenied(owner) || revision != _revision(host)) {
          throw OfflineAccessDenied();
        }
        if (owner == null || owner.startsWith(_detached)) return null;
        _require(
          RegExp(r'^[a-f0-9]{64}$').hasMatch(owner) &&
              (scope == null || owner == _owner(scope)),
        );
        return OfflineShelf._(this, host, owner);
      });
}

class StagedStorage {
  StagedStorage._(this._shelf, this._revision, this.bytes, this.count);
  final OfflineShelf _shelf;
  final String _revision;
  final int bytes, count;
}

class OfflineShelf {
  final RetainedAccess? _access;
  bool get retained => _access != null;
  bool get unlocked => _access?.active == true;
  final RetainedAccount? _account;
  OfflineShelf._(
    this.library,
    this.host,
    this._owner, [
    this._access,
    this._account,
  ]) : _revision = library._revision(host);
  final int _revision;
  final OfflineLibrary library;
  final String host, _owner;
  Json get _route => library._route(host, _owner);
  void _checkAccess() {
    if (_revision != library._revision(host) ||
        library._rejected.contains(host)) {
      throw OfflineAccessDenied();
    }
    if (_access != null) {
      _require(unlocked);
    } else {
      _require(!library._blocked.contains(host));
    }
  }

  Map<String, String?> get _routeCheck => {
    library._key(host): _account?._route ?? _owner,
    if (_account?._accounts != null) _accountsKey(host): _account!._accounts,
  };

  Future<void> _guard() async {
    _checkAccess();
    for (final field in _routeCheck.entries) {
      final stored = await library.io.read(field.key);
      _checkAccess();
      _require(stored == field.value);
    }
  }

  Future<Object?> _call(String op, [Json args = const {}]) async {
    await _guard();
    final data = await library._call({..._route, 'op': op, ...args});
    await _guard();
    return data;
  }

  Future<List<OfflineEntry>> _list() async {
    final records = await _call('list') as List;
    final result = <OfflineEntry>[];
    for (final record in records) {
      final id = record['id'] as String, size = record['bytes'] as int;
      _require(RegExp(r'^[a-f0-9]{64}$').hasMatch(id) && size >= 0);
      try {
        result.add(OfflineEntry(id, record['header'] as String, size));
      } catch (_) {
        result.add(OfflineEntry.damaged(id, size));
      }
    }
    return result..sort((a, b) => b.updated.compareTo(a.updated));
  }

  Future<StagedStorage> staging() => library._serial(() async {
    final raw = await _call('storage');
    _require(
      raw is Map &&
          raw['bytes'] is int &&
          raw['bytes'] >= 0 &&
          raw['count'] is int &&
          raw['count'] >= 0 &&
          _hash.hasMatch(str(raw['revision'])),
    );
    final data = raw as Map;
    return StagedStorage._(
      this,
      data['revision'],
      data['bytes'],
      data['count'],
    );
  });

  Future<void> discardStaging(StagedStorage snapshot) => library._serial(
    () async {
      _require(identical(snapshot._shelf, this) && snapshot.count > 0);
      _require(
        await _call('discardStaging', {'revision': snapshot._revision}) == true,
      );
    },
  );

  // Keep history-only APIs separate. Sync, retention, and accounting should
  // never treat the existence of a draft as a saved conversation.
  Future<List<OfflineEntry>> list() => library._serial(_list);

  void _validateEditor(String scope, String binding, String title, String app) {
    final [String computer, String identity] = jsonDecode(scope) as List;
    final [String gateway, String user] = jsonDecode(identity) as List;
    final values = jsonDecode(binding) as List;
    final [String provider, String origin, String chat] =
        jsonDecode(values.first) as List;
    _require(
      values.length == 7 &&
          _hash.hasMatch(str(values[1])) &&
          computer == host &&
          gateway.isNotEmpty &&
          user.isNotEmpty &&
          library._owner(scope) == _owner &&
          title.trim().isNotEmpty &&
          app.isNotEmpty &&
          provider.isNotEmpty &&
          origin.isNotEmpty &&
          chat.isNotEmpty,
    );
  }

  OfflineEntry _location(dynamic row) {
    final [String key, String title, String project, String app] =
        jsonDecode(row['description']) as List;
    final [String scope, String binding] = jsonDecode(key) as List;
    final int updated = row['updated'], bits = row['bits'];
    _validateEditor(scope, binding, title, app);
    _require(
      key == jsonEncode([scope, binding]) &&
          _digest(key) == row['session'] &&
          updated > 0 &&
          updated <= 8640000000000000 &&
          bits > 0 &&
          bits <= 31,
    );
    return OfflineEntry._local(
      _digest('session:$binding'),
      jsonEncode({'scope': scope, 'binding': binding}),
      title,
      project,
      app,
      updated,
      bits,
    );
  }

  Future<({Map<String, OfflineEntry> rows, bool incomplete})>
  _locations() async {
    final io = library.io;
    final items = <String, OfflineEntry>{};
    var incomplete = false;
    if (io is DraftDirectoryPort) {
      await _guard();
      try {
        final raw = await (io as DraftDirectoryPort).draftDirectory(_owner);
        final seen = <String>{};
        for (final row in raw) {
          try {
            final item = _location(row);
            if (!seen.add(item.id)) {
              items.remove(item.id);
              incomplete = true;
            } else {
              items[item.id] = item;
            }
          } catch (_) {
            incomplete = true;
          }
        }
      } catch (_) {
        incomplete = true;
      }
      await _guard();
    }
    return (rows: items, incomplete: incomplete);
  }

  Future<({List<OfflineEntry> entries, bool incomplete})> directory() =>
      library._serial(_directory);
  Future<({List<OfflineEntry> entries, bool incomplete})> _directory() async {
    final history = await _list();
    final local = await _locations();
    final result = <OfflineEntry>[];
    for (final copy in history) {
      final note = copy.damaged ? null : local.rows.remove(copy.id);
      result.add(
        note == null
            ? copy
            : OfflineEntry._from(
                copy.id,
                copy.header,
                copy.size,
                jsonDecode(copy.header),
                note.draftBits,
              ),
      );
    }
    result.addAll(local.rows.values);
    result.sort((a, b) => b.updated.compareTo(a.updated));
    return (entries: result, incomplete: local.incomplete);
  }

  // A disconnected reader only has an owner digest. Resolve it from an
  // authenticated directory header, without opening the message or draft.
  String? _readingScope(OfflineEntry entry) {
    if (entry.damaged) return null;
    try {
      final header = jsonDecode(entry.header) as Json;
      final String scope = header['scope'], binding = header['binding'];
      if (binding.isEmpty ||
          _digest('session:$binding') != entry.id ||
          library._owner(scope) != _owner) {
        return null;
      }
      final [String computer, String identity] = jsonDecode(scope) as List;
      final [String gateway, String user] = jsonDecode(identity) as List;
      if (computer == host &&
          gateway.isNotEmpty &&
          user.isNotEmpty &&
          jsonEncode([computer, identity]) == scope) {
        return scope;
      }
    } catch (_) {
      // Another header may still be usable.
    }
    return null;
  }

  Future<DisplayPreferences> readingPreferences(List<OfflineEntry> entries) =>
      library._serial(() async {
        await _guard();
        final scope = entries
            .map(_readingScope)
            .whereType<String>()
            .firstOrNull;
        if (scope == null) return DisplayPreferences.fallback;
        var result = DisplayPreferences.fallback;
        try {
          final raw = await library.io
              .read(preferenceKey(scope))
              .timeout(const Duration(seconds: 2));
          final p = DisplayPreferences.decode(raw);
          result = DisplayPreferences(
            startup: 'empty',
            delta: false,
            theme: p.theme,
            fontSize: p.fontSize,
            wrapCode: p.wrapCode,
            expandInput: p.expandInput,
            expandOutput: p.expandOutput,
          );
        } catch (_) {
          // Optional style data must not make a local copy unreadable.
        }
        await _guard();
        return result;
      });

  // Summarize the header inventory only. Avoid reading, decoding or retaining
  // message bodies and attachments for a settings page.
  Future<ArchiveUsage> usage(String scope) => library._serial(() async {
    _require(library._owner(scope) == _owner);
    final seen = <String>{};
    var history = 0, bytes = 0, damaged = 0;
    for (final entry in await _list()) {
      _require(seen.add(entry.id) && entry.size <= 9007199254740991 - bytes);
      bytes += entry.size;
      if (entry.damaged) {
        damaged++;
        continue;
      }
      final header = jsonDecode(entry.header) as Json;
      final binding = header['binding'];
      _require(
        header['scope'] == scope &&
            binding is String &&
            binding.isNotEmpty &&
            _digest('session:$binding') == entry.id,
      );
      if (entry.count > 0) history++;
    }
    return ArchiveUsage(history, bytes, damaged);
  });
  Future<SavedChat> read(OfflineEntry entry) => library._serial(() async {
    _require(!entry.draftOnly);
    final raw = await _call('get', {'id': entry.id});
    _require(
      raw is Map &&
          raw['header'] == entry.header &&
          raw['body'] is Uint8List &&
          !entry.damaged,
    );
    final data = raw as Map;
    final body = jsonDecode(utf8.decode(data['body'] as Uint8List));
    _require(
      body is List &&
          body.length == entry.count &&
          body.every((v) => v is Json && str(v['key']).isNotEmpty),
    );
    return SavedChat(entry, rows(body));
  });
  Future<void> remove(List<OfflineEntry> selection) =>
      library._serial(() async {
        _require(selection.every((entry) => !entry.draftOnly));
        final live = {for (final record in await _list()) record.id: record};
        for (final record in selection) {
          final item = live[record.id];
          _require(
            item != null &&
                item.header == record.header &&
                item.size == record.size,
          );
        }
        for (final record in selection) {
          _require(await _call('drop', {'id': record.id}) == true);
        }
      });

  Future<LocalDraft> _draft(OfflineEntry entry) async {
    _require(!entry.damaged);
    if (entry.draftOnly) {
      final location = (await _locations()).rows[entry.id];
      _require(location != null && location.header == entry.header);
    } else {
      _require((await _list()).any((e) => e.header == entry.header));
    }
    final draft = await _readFields(entry);
    _require(!entry.draftOnly || draft.occupied);
    return draft;
  }

  Future<LocalDraft> _readFields(OfflineEntry entry) async {
    await _guard();
    final fields = jsonDecode(entry.header) as Json;
    final scope = fields['scope'], binding = fields['binding'];
    _require(
      scope is String &&
          binding is String &&
          library._owner(scope) == _owner &&
          _digest('session:$binding') == entry.id &&
          (jsonDecode(scope) as List).first == host,
    );
    final key = jsonEncode([scope, binding]);
    final source = <String, String?>{};
    Future<String?> read(String type) async =>
        source[type] = await library.io.read('$type:$key');
    final text = await read('draft') ?? '';
    final files = DraftAttachment.restore(await read('files'));
    final options = Composition.restore(await read('composition'));
    final quotes = DraftQuotes.restore(await read('quotes'));
    final pending = await library.io.read('pending:$key');
    final box = Outbox.restore(await read('outbox'));
    final cursor = await library.cursors.read(key, text);
    await _guard();
    return LocalDraft._(
      entry,
      key,
      text,
      (pending ?? '').isNotEmpty,
      [
        if (quotes.items.isNotEmpty) '文字引用 · ${quotes.items.length} 段',
        if (options.mode == 'plan') '计划模式',
        for (final skill in options.skills) '技能 · ${skill.name}',
        for (final file in files) '附件或引用 · ${file.name}',
      ],
      box,
      quotes,
      files.isEmpty && options.skills.isEmpty && options.mode != 'plan',
      source,
      cursor,
    );
  }

  Future<LocalDraft> draft(OfflineEntry entry) =>
      library._serial(() => _draft(entry));
  Future<LocalDraft> changeMail(
    LocalDraft original,
    String? text, {
    OfflineEdit? edit,
    LocalMessage? item,
    required bool Function() disconnected,
  }) => library._serial(() async {
    _require(disconnected() && !original.locked);
    final live = await _draft(original.entry);
    _require(
      disconnected() &&
          !live.locked &&
          original._key == live._key &&
          original.box.raw == live.box.raw &&
          jsonEncode(original._source) == jsonEncode(live._source),
    );
    if (item == null) _require(text != null && live.canStore(text));
    final next = item == null
        ? original.box.add(live.quotes.message(text!))
        : original.box.amend(item, text);
    _checkAccess();
    if (edit != null) edit._verify(this, original);
    await original.box.replace(
      library.io,
      live._key,
      next,
      source: item == null ? live._source : null,
      offlineEdit: edit?._raw,
      clearEdit: edit != null && item == null,
      route: _routeCheck,
    );
    if (item == null) await library.cursors.write(live._key, '', null);
    _require(disconnected());
    // A successful removal of the final item also removes its locator.
    // Re-read exactly the just-verified binding, even in that case.
    return original.entry.draftOnly
        ? _readFields(original.entry)
        : _draft(original.entry);
  });
  Future<void> saveDraft(
    LocalDraft original,
    String text, {
    TextSelection? selection,
    OfflineEdit? edit,
    required bool Function() disconnected,
  }) => library._serial(() async {
    _require(disconnected() && text.length <= 100000 && !original.locked);
    final live = await _draft(original.entry);
    _require(
      disconnected() &&
          !live.locked &&
          live._key == original._key &&
          live.text == original.text,
    );
    _checkAccess();
    if (edit != null) edit._verify(this, original);
    final key = 'draft:${live._key}';
    _require(
      await library.io.replaceDraft(
        {
          ..._routeCheck,
          key: live._source['draft'],
          'pending:${live._key}': null,
          if (edit != null) ...edit._expected,
        },
        {key: text.isEmpty ? null : text, if (edit != null) edit._name: null},
      ),
    );
    await library.cursors.write(
      live._key,
      text,
      DraftCursor.position(text, selection),
    );
    _require((await library.io.read(key) ?? '') == text && disconnected());
    await _guard();
  });

  static Json _record(Json message, {bool archived = false}) {
    return {
      for (final k in [
        'key',
        'role',
        'title',
        'kind',
        'phase',
        'text',
        'output',
        'version',
      ])
        if (message[k] is String) k: message[k],
      // Derive the marker before stripping event metadata. Never copy an
      // untrusted marker from a gateway or persist child identifiers.
      if (message['kind'] == 'subAgentActivity' &&
          (!archived || savedNoticeFlag(message) != null))
        'agentNotice': archived
            ? savedNoticeFlag(message)
            : pureAgentNotice(message),
      if (message['truncated'] == true) 'truncated': true,
      if (rows(message['attachments']).isNotEmpty)
        'attachments': [
          for (final file in rows(message['attachments']))
            <String, dynamic>{'name': str(file['name'])},
        ],
    };
  }

  static Json _stepRecord(
    Json row,
    Set<String> keys,
    OfflineTransfer? transfer,
  ) {
    final key = str(row['key']);
    _require(key.isNotEmpty && keys.add(key));
    final result = {
      ..._record(row),
      for (final k in ['status', 'toolName'])
        if (row[k] is String) k: row[k],
      for (final k in ['activityInputLength', 'activityOutputOffset'])
        if (row[k] is int) k: row[k],
    };
    transfer?._attach(result);
    return result;
  }

  Future<OfflineEntry?> existing(Snapshot s) async {
    final id = _digest('session:${s.binding}');
    return (await list()).where((e) => e.id == id).singleOrNull;
  }

  // A tail can only be extended where the recent page overlaps the saved
  // suffix. Never infer deletions or replace an expanded body with a preview.
  Future<bool> append(
    Snapshot s,
    List<Json> page,
    OfflineEntry previous, {
    required String scope,
    required bool Function() current,
  }) async {
    _require(
      current() &&
          previous.id == _digest('session:${s.binding}') &&
          !previous.damaged &&
          page.isNotEmpty,
    );
    final old = (await read(previous)).messages;
    _require(current() && old.isNotEmpty);
    final tail = page.indexWhere((m) => m['key'] == old.last['key']);
    _require(tail >= 0);
    final seen = <String>{};
    _require(page.every((m) => str(m['key']).isNotEmpty && seen.add(m['key'])));
    for (var i = 0; i <= tail && i < old.length; i++) {
      final left = old[old.length - 1 - i], right = _record(page[tail - i]);
      if (right['truncated'] == true &&
          left['truncated'] != true &&
          RegExp(r'^[a-f0-9]{24}$').hasMatch(str(left['version'])) &&
          left['version'] == right['version']) {
        right.remove('truncated');
        right['text'] = left['text'];
      }
      // Older archives omitted the top-level phase. Compare their original
      // fields without inferring a result or rewriting the saved record.
      if (!left.containsKey('phase')) right.remove('phase');
      if (savedNoticeFlag(left) == null) right.remove('agentNotice');
      _require(jsonEncode(_record(left, archived: true)) == jsonEncode(right));
    }
    if (tail == page.length - 1) return false;
    await _store(
      s,
      [...old, ...page.skip(tail + 1)],
      scope: scope,
      earlier: previous.earlier,
      current: current,
      expected: previous,
      retained: old,
    );
    return true;
  }

  Future<void> store(
    Snapshot s,
    List<Json> messages, {
    required String scope,
    required bool earlier,
    required bool Function() current,
    OfflineTransfer? transfer,
    bool insertOnly = false,
    Map<String, List<Json>> processes = const {},
  }) => _store(
    s,
    messages,
    scope: scope,
    earlier: earlier,
    current: current,
    transfer: transfer,
    insertOnly: insertOnly,
    processes: processes,
  );

  Future<void> _store(
    Snapshot s,
    List<Json> messages, {
    required String scope,
    required bool earlier,
    OfflineEntry? expected,
    Map<String, List<Json>> processes = const {},
    bool insertOnly = false,
    List<Json> retained = const [],
    OfflineTransfer? transfer,
    required bool Function() current,
  }) => library._serial(() async {
    _require(
      current() &&
          library._owner(scope) == _owner &&
          s.meta['temporary'] != true &&
          s.meta['attachedParent'] == null &&
          s.meta['readable'] != false &&
          s.wire['readable'] != false &&
          s.meta['loadingHistory'] != true &&
          s.account.isNotEmpty &&
          messages.isNotEmpty &&
          messages.length <= 100000,
    );
    final id = _digest('session:${s.binding}');
    if (transfer != null && transfer._state != null) {
      _require(
        transfer.s.binding == s.binding && identical(this, transfer.shelf),
      );
      await transfer._same();
    }
    if (insertOnly) {
      _require((await _list()).every((e) => e.id != id));
    }
    if (expected != null) {
      final prior = (await _list()).where((e) => e.id == id).singleOrNull;
      _require(
        current() &&
            prior != null &&
            prior.header == expected.header &&
            prior.size == expected.size,
      );
    }
    final keys = <String>{};
    final records = <Json>[];
    for (final message in messages) {
      final key = str(message['key']);
      _require(key.isNotEmpty && keys.add(key));
      final record = _record(message);
      if (records.length < retained.length) {
        _require(
          expected != null && identical(retained[records.length], message),
        );
        for (final step in rows(message['steps'])) {
          final id = str(step['key']);
          _require(id.isNotEmpty && keys.add(id));
        }
        records.add(message);
      } else {
        transfer?._attach(record);
        final children = processes[key];
        if (children != null) {
          _require(
            children.length == message['processCount'] && children.isNotEmpty,
          );
          record['steps'] = [
            for (final child in children) _stepRecord(child, keys, transfer),
          ];
        }
        records.add(record);
      }
    }
    _require(keys.length <= 100000);
    final body = utf8.encode(jsonEncode(records));
    if (body.length > archiveLimit) throw StateError('单条会话超过 16 MiB，未替换已有记录');
    final random = Random.secure();
    final header = jsonEncode({
      'revision': base64Url.encode(
        List.generate(16, (_) => random.nextInt(256)),
      ),
      'version': 1,
      'scope': scope,
      'binding': s.binding,
      'canQuote': s.writable,
      'id': id,
      'app': s.chat.entry.name,
      'title': s.chat.title,
      'project': s.chat.project,
      'updated': DateTime.now().millisecondsSinceEpoch,
      'count': records.length,
      'earlier': earlier,
      'partial': records.any(
        (row) =>
            row['truncated'] == true ||
            rows(row['steps']).any((step) => step['truncated'] == true),
      ),
    });
    await _guard();
    _require(current());
    final ok = await library._call({
      ..._route,
      'op': 'put',
      'id': id,
      'header': header,
      'body': body,
      if (insertOnly) 'insertOnly': true,
      'replaceParts': expected == null && !insertOnly,
      'versions': [
        for (final record in records.expand((r) => [r, ...rows(r['steps'])]))
          for (final file in rows(record['attachments']))
            if (file['digest'] != null) file['digest'],
      ],
    });
    await _guard();
    _require(ok == true && current());
  });
}
