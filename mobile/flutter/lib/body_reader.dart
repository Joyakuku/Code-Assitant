import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'gateway.dart';
import 'history_scan.dart';
import 'passive_scope.dart';
import 'reading.dart';
import 'reply_files.dart';
import 'reply_layout.dart';
import 'transport.dart';

part 'body_tail.dart';

final _stamp = RegExp(r'^[a-f0-9]{24}$');
final _key = RegExp(r'^[a-f0-9]{24}-(?:[0-9]+|error)$');

bool _allowed(Snapshot s) =>
    (s.wire['bodyWindow'] == null
        ? s.wire['sourceVersion'] == null ||
              _stamp.hasMatch(str(s.wire['sourceVersion']))
        : s.wire['bodyWindow'] == 65536 &&
              _stamp.hasMatch(str(s.wire['sourceVersion']))) &&
    s.wire['pending'] != true &&
    s.wire['reset'] != true &&
    s.wire['scanReset'] != true &&
    s.wire['notModified'] != true &&
    s.wire['indexOnly'] != true &&
    s.wire['gaps'] != true &&
    s.wire['hasNewer'] != true &&
    s.wire['readable'] != false &&
    s.meta['readable'] != false &&
    s.access['readable'] != false &&
    s.meta['loadingHistory'] != true &&
    s.meta['archived'] != true &&
    s.meta['preview'] != true &&
    (s.meta['attachedParent'] != null || safeDetail(s, s.wire));

String? _identity(Snapshot s, Json row) {
  // Older gateways omit the window advertisement. Use only the same
  // key/version proof supported by their original detail endpoint.
  final legacy = s.wire['bodyWindow'] == null;
  if (row['truncated'] != true ||
      !_allowed(s) ||
      (legacy
          ? str(row['key']).isEmpty || str(row['key']).length > 256
          : !_key.hasMatch(str(row['key']))) ||
      (!legacy || row['detailCursor'] != null) &&
          row['detailCursor'] != row['key'] ||
      !_stamp.hasMatch(str(row['version'])) ||
      str(row['text']).isEmpty ||
      !legacy && str(row['turnId']).isEmpty ||
      row['interaction'] == 'response' ||
      !['assistant', 'user', 'error'].contains(row['role']) ||
      [
        'loading',
        'placeholder',
        'plan',
        'contextCompaction',
      ].contains(row['kind']) ||
      row['processCursor'] != null) {
    return null;
  }
  return jsonEncode([
    s.binding,
    s.wire['bodyWindow'],
    s.wire['sourceVersion'],
    s.meta['attachedParent'],
    s.meta['temporary'],
    row['key'],
    row['version'],
    row['turnId'],
    row['turnStatus'],
    row['role'],
    row['kind'],
    row['phase'],
    row['interaction'],
    row['text'],
    row['attachments'],
  ]);
}

bool _matches(Snapshot s, String id, String key) {
  final row = rows(s.wire['rows']).where((e) => e['key'] == key).singleOrNull;
  return row != null && _identity(s, row) == id;
}

// The gateway advertises bodyWindow only on pages containing a truncated
// row. A short tail can still name a versioned source for an exact range.
bool _historical(Snapshot s, Json row) =>
    _stamp.hasMatch(str(s.wire['sourceVersion'])) &&
    _key.hasMatch(str(row['key'])) &&
    row['detailCursor'] == row['key'] &&
    str(row['turnId']).isNotEmpty;

bool _represented(Snapshot s, String id, Json row) {
  final key = row['key'];
  if (_matches(s, id, key)) return true;
  return _historical(s, row) &&
      _identity(s, row) == id &&
      !rows(s.wire['rows']).any((r) => r['key'] == key);
}

// Never look up operations, copy text, or advance a paging cursor from a
// display entry. A newer source can keep a versioned row while its grants change.
String? displayBodyKey(Snapshot s, Json row) {
  if (_identity(s, row) == null ||
      !_historical(s, row) ||
      isProcess(row) ||
      ![null, '', 'commentary', 'final_answer'].contains(row['phase']) ||
      row['role'] != 'assistant' && row['role'] != 'user') {
    return null;
  }
  return sha256
      .convert(
        utf8.encode(
          jsonEncode([
            s.binding,
            s.meta['attachedParent'],
            s.meta['temporary'],
            row['key'],
            row['version'],
            row['turnId'],
            row['kind'],
            row['phase'],
            row['role'],
            row['interaction'],
            row['text'],
            row['attachments'],
          ]),
        ),
      )
      .toString();
}

typedef BodyDisplay = ({String text, ReplyLayout layout});

class CheckedBody {
  CheckedBody(
    this.text,
    this.complete,
    this.files, {
    this.length,
    this.textOnly = false,
  });
  late final int points = text.runes.length;
  late final String digest = sha256.convert(utf8.encode(text)).toString();
  final bool textOnly;
  final int? length;
  final String text;
  final bool complete;
  final Map<ReplyFile, Json> files;
}

// Recent rows are also evidence for delivery, archive overlap and file access.
// Keep them byte-for-byte intact. Only presentation and search use this index.
class BodyShelf {
  final _saved = <String, CheckedBody>{};
  final _display = <String, BodyDisplay>{};
  final _streamed = <String>{};
  final _wholeDisplay = <String>{};
  bool presentedComplete(Snapshot s, Json row) =>
      complete(s, row) || _wholeDisplay.contains(displayBodyKey(s, row));

  // Completeness proves that the viewport has reached a verified final
  // offset. A windowed body is still re-read on explicit copy or quote.
  bool complete(Snapshot s, Json row) =>
      lookup(s, row)?.complete == true || _streamed.contains(_identity(s, row));
  void finishWindow(String id) {
    _streamed.add(id);
    while (_streamed.length > 16) {
      _streamed.remove(_streamed.first);
    }
  }

  BodyDisplay? display(Snapshot s, Json row) =>
      _display.isEmpty ? null : _display[displayBodyKey(s, row)];
  void rememberDisplay(
    Snapshot s,
    Json row,
    BodyDisplay display, {
    bool whole = false,
  }) {
    final key = displayBodyKey(s, row);
    if (key == null || !display.text.startsWith(str(row['text']))) return;
    _display[key] = display;
    if (whole) {
      _wholeDisplay.add(key);
    } else {
      _wholeDisplay.remove(key);
    }
    while (_display.length > 16 ||
        _display.values.fold<int>(0, (n, e) => n + e.text.length) > 2000000) {
      _wholeDisplay.remove(_display.keys.first);
      _display.remove(_display.keys.first);
    }
  }

  int _epoch = 0;
  int get epoch => _epoch;
  void clear() {
    _epoch++;
    _saved.clear();
    _display.clear();
    _streamed.clear();
    _wholeDisplay.clear();
  }

  // Only a validated recent delta can attest that a completed message is
  // unchanged. Never transfer partial reads, file grants or live jobs.
  void acceptUnchanged(Snapshot previous, Snapshot fresh) {
    if (_saved.isEmpty ||
        previous.binding != fresh.binding ||
        previous.meta['temporary'] != fresh.meta['temporary'] ||
        !samePayload(
          previous.meta['attachedParent'],
          fresh.meta['attachedParent'],
        ) ||
        previous.wire['sourceVersion'] == fresh.wire['sourceVersion']) {
      return;
    }
    final same = (fresh.wire['unchanged'] as List).toSet();
    for (final row in rows(fresh.wire['rows'])) {
      if (!same.contains(row['key']) ||
          row['turnStatus'] != 'completed' ||
          !_emptyList(row['attachments']) ||
          !_emptyList(row['files'])) {
        continue;
      }
      final prior = rows(
        previous.wire['rows'],
      ).where((old) => old['key'] == row['key']).singleOrNull;
      final key = displayBodyKey(fresh, row);
      if (prior == null ||
          key == null ||
          key != displayBodyKey(previous, prior)) {
        continue;
      }
      final oldId = _identity(previous, prior);
      final body = _saved[oldId];
      if (body != null &&
          body.complete &&
          body.textOnly &&
          body.files.isEmpty) {
        _saved.remove(oldId);
        _keep(_identity(fresh, row)!, body);
      }
    }
  }

  // Only a complete plain body with no attachment metadata can keep its
  // original checked identity. Everything else is reduced to a display value.
  BodyShelf displayCopy(Snapshot s, ReplyFiles index) {
    final result = BodyShelf();
    for (final row in rows(s.wire['rows'])) {
      if (row['truncated'] != true) continue;
      final body = lookup(s, row);
      if (body == null || !body.complete) {
        final retained = display(s, row);
        if (retained != null) {
          result.rememberDisplay(
            s,
            row,
            retained,
            whole: presentedComplete(s, row),
          );
        }
        continue;
      }
      if (body.textOnly &&
          body.files.isEmpty &&
          _emptyList(row['attachments']) &&
          _emptyList(row['files']) &&
          index.files(row).isEmpty &&
          displayBodyKey(s, row) != null) {
        result._keep(_identity(s, row)!, body);
      }
      // A newer session revision invalidates the checked page even if this
      // reply didn't change. Keep an independent, inert display fallback.
      final layout = ReplyLinks(index, row, body.text, body.files).display(row);
      result.rememberDisplay(s, row, (
        text: body.text,
        layout: layout,
      ), whole: true);
    }
    return result;
  }

  void resumeText(BodyShelf previous, Snapshot fresh) {
    previous.retain(fresh);
    _saved.addAll(previous._saved);
    _display.addAll(previous._display);
    _wholeDisplay.addAll(previous._wholeDisplay);
  }

  void retain(Snapshot s, [List<Json>? messages]) {
    final live = messages ?? rows(s.wire['rows']);
    if (_display.isNotEmpty) {
      final keys = live.map((row) => displayBodyKey(s, row)).toSet();
      _display.removeWhere((key, _) => !keys.contains(key));
      _wholeDisplay.retainAll(_display.keys);
    }
    if (_saved.isEmpty && _streamed.isEmpty) return;
    final ids = live.map((e) => _identity(s, e)).toSet();
    _streamed.retainAll(ids.whereType<String>());
    _saved.removeWhere((key, _) => !ids.contains(key));
  }

  CheckedBody? lookup(Snapshot s, Json row) => _saved[_identity(s, row)];
  List<Json> searchable(Snapshot s, List<Json> messages) => [
    for (final row in messages)
      if (lookup(s, row) case final body? when body.complete)
        {...row, 'text': body.text}
      else
        row,
  ];
  void _keep(String id, CheckedBody body) {
    _saved.remove(id);
    _saved[id] = body;
    while (_saved.length > 16 ||
        _saved.values.fold<int>(0, (n, e) => n + e.text.length) > 2000000) {
      _saved.remove(_saved.keys.first);
    }
  }
}

extension BodyReading on Reading {
  static final _windowBodies = Expando<BodyShelf>();
  BodyShelf get bodies => auxiliary == null
      ? side?.bodies ?? w.bodies
      : _windowBodies[auxiliary!] ??= BodyShelf();
  String? get bodyIdentity {
    final id = _identity(snapshot, root);
    if (id == null ||
        mainChat && snapshot.meta["attachedParent"] != null ||
        !current ||
        mainChat && !RegExp(r'^[a-f0-9]{64}$').hasMatch(snapshot.account) ||
        !_represented(snapshot, id, root)) {
      return null;
    }
    return id;
  }
}

class BodyInterrupted implements Exception {}

class BodyLimit implements Exception {}

class WindowedBody extends BodyLimit {
  WindowedBody(this.initial);
  final List<Json> initial;
}

class BodyCancelled implements Exception {}

/// Owns a continuous, versioned prefix. A retry can only request the exact
/// next code-point offset. No partially checked file grants are published.
class BodyRead {
  BodyRead(this.source) : id = source.bodyIdentity, epoch = source.bodies.epoch;
  final Reading source;
  final String? id;
  final int epoch;
  final _pages = <Json>[];
  int offset = 0;
  int? total;
  int _files = 0;
  String get _text => _pages.map((p) => p['text']).join();
  bool get current {
    final live = source.liveSnapshot;
    return id != null &&
        source.current &&
        !source.w.suspended &&
        !source.w.pickerPaused &&
        live != null &&
        epoch == source.bodies.epoch &&
        _represented(live, id!, source.root);
  }

  void _reset() {
    _pages.clear();
    offset = 0;
    total = null;
    _files = 0;
  }

  Future<void> verify(bool Function() active) async {
    void guard() {
      if (!active() || !current) throw BodyCancelled();
    }

    guard();
    final fresh = await source.verifySource();
    guard();
    final key = source.root['key'];
    if (_matches(fresh, id!, key)) return;
    // The tail cannot authorize a missing historical row. Prove an exact
    // single-row range instead. Never fall back on a conflicting version.
    if (rows(fresh.wire['rows']).any((r) => r['key'] == key) ||
        !_historical(fresh, source.root) ||
        !_allowed(fresh)) {
      throw StateError('正文版本已变化');
    }
    final value = encode(key);
    final page = await source.w.api.page(
      fresh.chat,
      'mode=range&start=$value&end=$value&limit=1',
      prose: fresh.separateProse,
    );
    guard();
    final range = obj(page['range']);
    final exact = rows(page['rows']).singleOrNull;
    final candidate = Snapshot(fresh.chat, page);
    source.side?.thread.validate(obj(page['meta']));
    if (candidate.binding != fresh.binding ||
        candidate.wire['bodyWindow'] != 65536 ||
        candidate.meta['available'] == false ||
        page['available'] == false ||
        obj(page['access'])['readable'] == false ||
        page['draftAccountIdentity'] != null &&
            page['draftAccountIdentity'] != fresh.account ||
        !samePayload(
          candidate.meta['attachedParent'],
          fresh.meta['attachedParent'],
        ) ||
        candidate.meta['temporary'] != fresh.meta['temporary'] ||
        range['complete'] != true ||
        range['start'] != key ||
        range['end'] != key ||
        !_allowed(candidate) ||
        page['sourceVersion'] != fresh.wire['sourceVersion'] ||
        page['rows'] is! List ||
        page['rows'].length != 1 ||
        exact == null ||
        _identity(fresh, exact) != id) {
      throw StateError('无法核对历史正文');
    }
  }

  void checkPage(Json page, int start) {
    final text = str(page['text']);
    final list = page['files'];
    if (page['truncated'] == true ||
        page['gaps'] == true ||
        page['notModified'] == true ||
        page['indexOnly'] == true ||
        page['next'] != null && page['next'] is! int ||
        page['offset'] is! int ||
        list != null && (list is! List || rows(list).length != list.length) ||
        start == 0 && !text.startsWith(str(source.root['text'])) ||
        page['role'] != null && page['role'] != source.root['role'] ||
        [page, obj(page['meta']), obj(page['session'])].any(
          (m) =>
              m['readable'] == false ||
              obj(m['access'])['readable'] == false ||
              m['archived'] == true ||
              m['available'] == false ||
              ['owner', 'provider', 'auth', 'cwd'].any(
                (k) =>
                    m[k] != null &&
                    jsonEncode(m[k]) != jsonEncode(source.snapshot.meta[k]),
              ),
        )) {
      throw StateError('无法核对正文');
    }
  }

  Future<Json> readWindowPage(
    int start,
    int length,
    bool Function() active,
  ) async {
    await verify(active);
    final page = await readBodyPage(
      source.w.api,
      source.snapshot,
      source.root,
      start,
      length,
    );
    if (!active() || !current) throw BodyCancelled();
    checkPage(page, start);
    await verify(active);
    return page;
  }

  Future<CheckedBody> load(bool Function() active) async {
    void guard() {
      if (!active() || !current) throw BodyCancelled();
    }

    Future<void> checkSource() => verify(active);

    guard();
    final known = source.bodies.lookup(source.snapshot, source.root);
    if (known != null && known.complete) return known;
    // A re-mounted row can resume a verified prefix without carrying links.
    if (known != null && known.length != null && _pages.isEmpty) {
      total = known.length;
      offset = known.points;
      _pages.add({
        'key': source.root['key'],
        'version': source.root['version'],
        'bodyLength': total,
        'text': known.text,
        'offset': 0,
        'next': offset,
      });
    }
    try {
      await checkSource();
      while (total == null || offset < total!) {
        if (_pages.length >= 32) {
          await checkSource();
          throw WindowedBody(List.of(_pages));
        }
        if (source.side != null && offset > 0) await checkSource();
        guard();
        Json page;
        try {
          page = await readBodyPage(
            source.w.api,
            source.snapshot,
            source.root,
            offset,
            total,
          );
        } catch (e) {
          guard();
          if (!transientReadFailure(e) ||
              e is HistoryScanStopped ||
              e is GatewayHttpFailure && const {429, 501}.contains(e.status)) {
            rethrow;
          }
          // Only retry an idempotent detail GET. Recheck the parent and
          // membership separately before retrying a side conversation.
          try {
            if (source.side != null) await checkSource();
            guard();
            page = await readBodyPage(
              source.w.api,
              source.snapshot,
              source.root,
              offset,
              total,
            );
          } catch (second) {
            guard();
            if (!transientReadFailure(second)) rethrow;
            if (_pages.isNotEmpty && _files == 0) {
              await checkSource();
              source.bodies._keep(
                id!,
                CheckedBody(_text, false, const {}, length: total),
              );
            } else {
              _reset();
            }
            throw BodyInterrupted();
          }
        }
        guard();
        checkPage(page, offset);
        final text = str(page['text']);
        final list = page['files'];
        total = page['bodyLength'];
        _files += rows(list).length;
        if (_files > 512) throw BodyLimit();
        if (total! > 262144) {
          await checkSource();
          throw WindowedBody([..._pages, page]);
        }
        _pages.add(page);
        offset += text.runes.length;
      }
      final completeText = _text;
      if (_files > 0) {
        for (final page in _pages) {
          if (rows(page['files']).isNotEmpty) {
            await prepareReferences(page, str(page['text']), grants: true);
            guard();
          }
        }
      }
      await prepareReferences(source.root, completeText, grants: _files > 0);
      await checkSource();
      final result = CheckedBody(
        completeText,
        true,
        _files == 0 ? const {} : bodyFiles(source, _pages),
        textOnly:
            _files == 0 &&
            _pages.every((page) => _emptyList(page['attachments'])),
      );
      final layout = ReplyLinks(
        source.replyFiles,
        source.root,
        result.text,
        result.files,
      ).display(source.root);
      source.bodies.rememberDisplay(source.snapshot, source.root, (
        text: result.text,
        layout: layout,
      ), whole: true);
      source.bodies._keep(id!, result);
      _reset();
      return result;
    } on BodyInterrupted {
      rethrow;
    } catch (e) {
      _reset();
      if (current && e is! BodyCancelled) {
        if (e is GatewayHttpFailure) {
          if (e.denied) {
            source.w.rejectHistoryRead(
              source.ticket,
              source.snapshot.binding,
              e,
            );
            if (e.sessionDenied && source.side != null) {
              source.side!.invalid = true;
            }
          } else if (e.cursorChanged && source.mainChat) {
            unawaited(source.w.refresh(directory: false, full: true));
          }
        }
        source.bodies._saved.remove(id);
        if (!transientReadFailure(e)) {
          final key = displayBodyKey(source.snapshot, source.root);
          source.bodies._display.remove(key);
          source.bodies._wholeDisplay.remove(key);
        }
      }
      rethrow;
    }
  }
}
