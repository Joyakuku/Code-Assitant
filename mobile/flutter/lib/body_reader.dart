import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'gateway.dart';
import 'passive_scope.dart';
import 'reading.dart';
import 'reply_files.dart';
import 'reply_layout.dart';
import 'transport.dart';

part 'body_tail.dart';

final _stamp = RegExp(r'^[a-f0-9]{24}$');
final _key = RegExp(r'^[a-f0-9]{24}-(?:[0-9]+|error)$');

bool _allowed(Snapshot s) =>
    _stamp.hasMatch(str(s.wire['sourceVersion'])) &&
    s.wire['bodyWindow'] == 65536 &&
    s.wire['pending'] != true &&
    s.wire['reset'] != true &&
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
  if (row['truncated'] != true ||
      !_allowed(s) ||
      !_key.hasMatch(str(row['key'])) ||
      row['detailCursor'] != row['key'] ||
      !_stamp.hasMatch(str(row['version'])) ||
      str(row['text']).isEmpty ||
      str(row['turnId']).isEmpty ||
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

// Never look up operations, copy text, or advance a paging cursor from a
// display entry. A newer source can keep a versioned row while its grants change.
String? displayBodyKey(Snapshot s, Json row) {
  if (_identity(s, row) == null ||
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
            row['turnStatus'],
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
  BodyDisplay? display(Snapshot s, Json row) =>
      _display.isEmpty ? null : _display[displayBodyKey(s, row)];
  void rememberDisplay(Snapshot s, Json row, BodyDisplay display) {
    final key = displayBodyKey(s, row);
    if (key == null || !display.text.startsWith(str(row['text']))) return;
    _display[key] = display;
    while (_display.length > 16 ||
        _display.values.fold<int>(0, (n, e) => n + e.text.length) > 2000000) {
      _display.remove(_display.keys.first);
    }
  }

  int _epoch = 0;
  int get epoch => _epoch;
  void clear() {
    _epoch++;
    _saved.clear();
    _display.clear();
  }

  // Only a validated recent delta can attest that a completed message is
  // unchanged. Never transfer partial reads, file grants or live jobs.
  void acceptUnchanged(Snapshot previous, Snapshot fresh) {
    if (_saved.isEmpty ||
        previous.binding != fresh.binding ||
        previous.meta['attachedParent'] != null ||
        fresh.meta['attachedParent'] != null ||
        previous.wire['sourceVersion'] == fresh.wire['sourceVersion']) {
      return;
    }
    final same = (fresh.wire['unchanged'] as List).toSet();
    for (final row in rows(fresh.wire['rows'])) {
      if (!same.contains(row['key']) ||
          row['turnStatus'] != 'completed' ||
          !_plainTail(fresh, row)) {
        continue;
      }
      final oldId = _identity(previous, row);
      final body = _saved[oldId];
      if (oldId != null &&
          body != null &&
          body.complete &&
          body.textOnly &&
          body.files.isEmpty &&
          _matches(previous, oldId, row['key'])) {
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
        if (retained != null) result.rememberDisplay(s, row, retained);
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
      result.rememberDisplay(s, row, (text: body.text, layout: layout));
    }
    return result;
  }

  void resumeText(BodyShelf previous, Snapshot fresh) {
    previous.retain(fresh);
    _saved.addAll(previous._saved);
    _display.addAll(previous._display);
  }

  void retain(Snapshot s) {
    if (_display.isNotEmpty) {
      final keys = rows(
        s.wire['rows'],
      ).map((row) => displayBodyKey(s, row)).toSet();
      _display.removeWhere((key, _) => !keys.contains(key));
    }
    if (_saved.isEmpty) return;
    final ids = rows(s.wire['rows']).map((e) => _identity(s, e)).toSet();
    _saved.removeWhere((key, _) => !ids.contains(key));
  }

  CheckedBody? lookup(Snapshot s, Json row) => _saved[_identity(s, row)];
  List<Json> searchable(Snapshot s, List<Json> messages) => [
    for (final row in messages)
      if (lookup(s, row) case final body?) {...row, 'text': body.text} else row,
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
  BodyShelf get bodies => side?.bodies ?? w.bodies;
  String? get bodyIdentity {
    final id = _identity(snapshot, root);
    if (id == null ||
        auxiliary != null ||
        mainChat && snapshot.meta["attachedParent"] != null ||
        !current ||
        mainChat && !RegExp(r'^[a-f0-9]{64}$').hasMatch(snapshot.account) ||
        !_matches(snapshot, id, root['key'])) {
      return null;
    }
    return id;
  }
}

class BodyInterrupted implements Exception {}

class BodyLimit implements Exception {}

class BodyCancelled implements Exception {}

bool _transient(Object e) =>
    e is TimeoutException ||
    e is SocketException ||
    e is HttpException &&
        RegExp(r'^网关请求失败 \((408|429|502|503|504)\)$').hasMatch(e.message);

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
        _matches(live, id!, source.root['key']);
  }

  void _reset() {
    _pages.clear();
    offset = 0;
    total = null;
    _files = 0;
  }

  Future<CheckedBody> load(bool Function() active) async {
    void guard() {
      if (!active() || !current) throw BodyCancelled();
    }

    Future<void> checkSource() async {
      guard();
      final fresh = await source.verifySource();
      guard();
      if (!_matches(fresh, id!, source.root['key'])) {
        throw StateError('正文版本已变化');
      }
    }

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
        if (_pages.length >= 32) throw BodyLimit();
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
          if (!_transient(e)) rethrow;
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
            if (!_transient(second)) rethrow;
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
        final text = str(page['text']);
        final list = page['files'];
        if (page['truncated'] == true ||
            page['gaps'] == true ||
            page['notModified'] == true ||
            page['indexOnly'] == true ||
            page['next'] != null && page['next'] is! int ||
            page['offset'] is! int ||
            list != null &&
                (list is! List || rows(list).length != list.length) ||
            offset == 0 && !text.startsWith(str(source.root['text'])) ||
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
        total = page['bodyLength'];
        _files += rows(list).length;
        if (total! > 262144 || _files > 512) throw BodyLimit();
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
      source.bodies._display.remove(
        displayBodyKey(source.snapshot, source.root),
      );
      source.bodies._keep(id!, result);
      _reset();
      return result;
    } on BodyInterrupted {
      rethrow;
    } catch (e) {
      _reset();
      if (current && e is! BodyCancelled) {
        source.bodies._saved.remove(id);
        if (!_transient(e)) {
          source.bodies._display.remove(
            displayBodyKey(source.snapshot, source.root),
          );
        }
      }
      rethrow;
    }
  }
}
