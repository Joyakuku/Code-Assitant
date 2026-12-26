import 'dart:convert';
import 'body_reader.dart';
import 'gateway.dart';
import 'transport.dart';

// Only display refreshes opt in. Controls always re-read an unconditional
// snapshot. No message content, paths or attachment names enter the URL.
class ReadingRevoked extends StateError {
  ReadingRevoked([this.changedBinding]) : super('会话或权限已变化');
  final Snapshot? changedBinding;
}

void checkReading(Snapshot fresh, Snapshot? previous) {
  if (!fresh.actionAllowed('read') ||
      fresh.meta['readable'] == false ||
      fresh.wire['readable'] == false ||
      fresh.access['readable'] == false ||
      previous != null &&
          (fresh.meta['temporary'] != previous.meta['temporary'] ||
              jsonEncode(fresh.meta['attachedParent']) !=
                  jsonEncode(previous.meta['attachedParent']))) {
    throw ReadingRevoked();
  }
  if (previous != null && previous.binding != fresh.binding) {
    // Never merge a delta across bindings. Only the main reader can decide
    // whether to start a new passive read of a detached desktop session.
    throw ReadingRevoked(fresh);
  }
}

class RecentDelta {
  RecentDelta._(this.previous, this.held);
  final Snapshot previous;
  final Map<String, Json> held;
  static final _key = RegExp(
    r'^(?:[a-f0-9]{24}-(?:[0-9]+|error)|process-[a-f0-9]{24})$',
  );
  static final _version = RegExp(r'^[a-f0-9]{24}$');
  static bool _valid(Json row) =>
      _key.hasMatch(str(row['key'])) &&
      _version.hasMatch(str(row['version'])) &&
      str(row['turnId']).isNotEmpty &&
      str(row['role']).isNotEmpty &&
      !row.containsKey('textRef');
  static RecentDelta? prepare(Chat chat, Snapshot? previous) {
    if (previous == null ||
        previous.chat.key != chat.key ||
        previous.account.isEmpty ||
        previous.wire['gaps'] == true ||
        previous.wire['hasNewer'] == true ||
        previous.meta['readable'] == false ||
        previous.wire['readable'] == false) {
      return null;
    }
    final page = rows(previous.wire['rows']);
    if (page.isEmpty ||
        page.length > 100 ||
        page.length != (previous.wire['rows'] as List).length) {
      return null;
    }
    final held = <String, Json>{};
    for (final row in page) {
      if (!_valid(row) || held.containsKey(row['key'])) return null;
      held[row['key']] = row;
    }
    return RecentDelta._(previous, held);
  }

  // Resume still returns the legacy mixed index. The new page must supply
  // every cursor, process, event and grant. Only scalar public messages are
  // eligible for a fresh key + version + type check in the new index.
  static RecentDelta? _public(
    Chat chat,
    Snapshot previous,
    Map<String, Json> retained,
  ) {
    if (previous.chat.key != chat.key ||
        previous.account.isEmpty ||
        previous.wire['readable'] == false ||
        previous.meta['readable'] == false ||
        previous.meta['loadingHistory'] == true ||
        previous.wire['gaps'] == true ||
        previous.wire['hasNewer'] == true) {
      return null;
    }
    bool message(Json row) =>
        (row['role'] == 'assistant' || row['role'] == 'user') &&
        row['kind'] != 'processPage' &&
        row['interaction'] != 'response' &&
        row['processCursor'] == null &&
        !str(row['key']).startsWith('process-');
    final held = {...retain(previous, message)};
    if (retained.isNotEmpty) {
      // A warm commentary can be absent entirely from the mixed page.
      // Never let a warm row override a newly observed row with the same ID.
      final seen = rows(previous.wire['rows']).map((r) => r['key']).toSet();
      for (final row in retained.values) {
        if (held.length >= 100) break;
        if (!seen.contains(row['key']) && message(row) && _valid(row)) {
          held[row['key']] = row;
        }
      }
    }
    return held.isEmpty ? null : RecentDelta._(previous, held);
  }

  // Retain only scalar public display fields. Rows with attachments, tool
  // payloads or new, unknown fields must be sent again by the gateway.
  static Map<String, Json> retain(
    Snapshot previous,
    bool Function(Json) visible,
  ) {
    const display = {
      'id',
      'text',
      'status',
      'truncated',
      'key',
      'version',
      'turnId',
      'role',
      'kind',
      'phase',
      'interaction',
      'detailCursor',
      'processCursor',
      'order',
      'turnStatus',
      'turnCompletionKnown',
      'turnStartedAt',
      'turnCompletedAt',
      'timestamp',
      'originalQuestion',
      'model',
      'effort',
      'activityType',
    };
    const online = {
      'editable',
      'forkable',
      'editMessageId',
      'forkMessageId',
      'revertMessageId',
      'revertStepIndex',
    };
    final page = rows(previous.wire['rows']);
    if (page.length > 100 ||
        previous.wire['gaps'] == true ||
        previous.wire['hasNewer'] == true ||
        previous.meta['loadingHistory'] == true) {
      return const {};
    }
    final held = <String, Json>{};
    for (final row in page) {
      if (!visible(row) ||
          !_valid(row) ||
          row['text'] is! String ||
          row.keys.any((k) => !display.contains(k) && !online.contains(k)) ||
          row.values.any((v) => v is Map || v is List)) {
        continue;
      }
      if (held.containsKey(row['key'])) return const {};
      held[row['key']] = {
        for (final k in display)
          if (row.containsKey(k)) k: row[k],
      };
    }
    return held;
  }

  // Construct the merge context exclusively from the newly verified page.
  static Snapshot? resume(Snapshot fresh, Map<String, Json> held) {
    if (fresh.wire['rows'] is List &&
        fresh.wire['rows'].isEmpty &&
        fresh.wire['index'] is List &&
        fresh.wire['index'].isEmpty &&
        fresh.wire['unchanged'] is List &&
        fresh.wire['unchanged'].isEmpty &&
        fresh.wire['notModified'] != true &&
        fresh.wire['indexOnly'] != true &&
        fresh.wire['gaps'] != true &&
        fresh.wire['hasNewer'] != true) {
      return fresh;
    }
    if (rows(fresh.wire['rows']).any(
      (r) =>
          (r['role'] == 'user' || r['role'] == 'assistant') &&
          r['text'] is! String,
    )) {
      return null;
    }
    return RecentDelta._(fresh, held).merge(fresh.chat, fresh.wire);
  }

  String get query =>
      held.entries.map((e) => '&known=${e.key}:${e.value['version']}').join();

  static const _fixed = [
    'key',
    'version',
    'turnId',
    'role',
    'kind',
    'phase',
    'interaction',
    'processCursor',
    'detailCursor',
  ];
  static const _dynamic = [
    'order',
    'turnStatus',
    'turnCompletionKnown',
    'turnStartedAt',
    'turnCompletedAt',
    'timestamp',
    'activityType',
    'commandActions',
    'originalQuestion',
    'forkable',
    'editable',
    'editMessageId',
    'forkMessageId',
    'revertMessageId',
    'revertStepIndex',
    'model',
    'effort',
    'processCount',
    'reasoningCount',
    'processStats',
    'planRevision',
    'processAlert',
  ];
  // Avoid serializing every scalar in the index. Keep wire equality for
  // structured values and distinct numeric representations (1 vs 1.0).
  static bool _equal(Object? a, Object? b) =>
      identical(a, b) ||
      a is String && a == b ||
      (a is List && b is List ||
              a is Map && b is Map ||
              a is num && b is num) &&
          jsonEncode(a) == jsonEncode(b);

  Snapshot? merge(Chat chat, Json wire) {
    final meta = obj(wire['session'] ?? wire['meta']);
    if (wire['readable'] == false ||
        meta['readable'] == false ||
        obj(meta['access'])['readable'] == false) {
      throw ReadingRevoked();
    }
    if (wire['reset'] == true ||
        wire['scanReset'] == true ||
        wire['pending'] == true) {
      return null;
    }
    final fresh = Snapshot(chat, wire);
    checkReading(fresh, previous);
    final raw = wire['unchanged'];
    if (wire['index'] is! List ||
        wire['rows'] is! List ||
        raw is! List ||
        wire['notModified'] == true ||
        wire['indexOnly'] == true ||
        wire['gaps'] == true ||
        wire['hasNewer'] == true ||
        wire['reset'] == true ||
        wire['pending'] == true ||
        raw.any((e) => e is! String)) {
      return null;
    }
    if (fresh.meta['loadingHistory'] == true) return null;
    final index = rows(wire['index']),
        changed = rows(wire['rows']),
        same = raw.toSet();
    if (index.isEmpty ||
        index.length > 100 ||
        index.length != wire['index'].length ||
        changed.length != wire['rows'].length ||
        same.length != raw.length ||
        index.length != changed.length + same.length) {
      return null;
    }
    final seen = <String>{}, output = <Json>[];
    int i = 0;
    num? lastOrder;
    for (final item in index) {
      final key = str(item['key']);
      if (!_valid(item) || !seen.add(key)) return null;
      final order = item['order'];
      if (order is! num ||
          !order.isFinite ||
          lastOrder != null && order <= lastOrder) {
        return null;
      }
      lastOrder = order;
      final reuse = same.contains(key);
      final source = reuse
          ? held[key]
          : i < changed.length
          ? changed[i++]
          : null;
      if (source == null ||
          !_valid(source) ||
          _fixed.any((k) => !_equal(source[k], item[k]))) {
        return null;
      }
      if (!reuse) {
        if (item.containsKey('status') && item['status'] != source['status']) {
          return null;
        }
        if (_dynamic.any((k) => !_equal(item[k], source[k]))) {
          return null;
        }
        output.add(source);
        continue;
      }
      if ([
        'originalQuestion',
        'forkable',
        'editable',
      ].any((k) => source.containsKey(k) && !item.containsKey(k))) {
        return null;
      }
      Json? copy;
      // A message can finish independently of the turn. Legacy indexes
      // omit status, so only replace it when the gateway supplies it.
      if (item.containsKey('status') && item['status'] != source['status']) {
        copy = {...source, 'status': item['status']};
      }
      for (final field in _dynamic) {
        final present = item.containsKey(field);
        // The assistant index always emits these two optional labels. A
        // missing label and an explicit null both render as no label. Every
        // capability field still compares presence as well as value.
        if ((field == 'model' || field == 'effort') &&
            item[field] == null &&
            source[field] == null) {
          continue;
        }
        if (present == source.containsKey(field) &&
            (!present || _equal(item[field], source[field]))) {
          continue;
        }
        copy ??= {...source};
        if (present) {
          copy[field] = item[field];
        } else {
          copy.remove(field);
        }
      }
      output.add(copy ?? source);
    }
    if (i != changed.length || !seen.containsAll(same)) return null;
    return Snapshot(chat, {...wire, 'rows': output});
  }
}

extension DisplayRefresh on Gateway {
  Future<Snapshot> refreshPage(
    Chat chat,
    Snapshot? previous,
    bool Function() current, {
    BodyShelf? bodies,
    Map<String, Json> retained = const {},
    bool observe = false,
  }) async {
    final observation =
        observe && supportsContinuity && chat.entry.id == 'codex'
        ? '&continuity=1'
        : '';
    final recentQuery = 'mode=recent&limit=50$observation';
    Future<Snapshot> complete() async =>
        Snapshot(chat, await page(chat, recentQuery, current: current));
    final sameProjection =
        previous == null || previous.separateProse == separateProse(chat);
    final plan = sameProjection
        ? RecentDelta.prepare(chat, previous)
        : RecentDelta._public(chat, previous, retained);
    if (plan == null) {
      final full = await complete();
      checkReading(full, previous);
      return full;
    }
    final tail = sameProjection ? BodyTail.offer(bodies, plan.previous) : null;
    final query = '$recentQuery${plan.query}';
    Json wire;
    bool requested = tail != null;
    try {
      wire = await page(chat, '$query${tail?.query ?? ''}', current: current);
    } on GatewayHttpFailure catch (e) {
      if (!current()) rethrow;
      if (e.cursorChanged) {
        // Only the old cursor was rejected. Recheck the exact same target
        // once without an index or body hint, leaving other readers alone.
        final full = await complete();
        if (!current()) throw StateError('已切换会话');
        checkReading(full, previous);
        return full;
      }
      // A rolled-back gateway may no longer support this optional read hint.
      if (!requested || e.status != 400 || e.denied) rethrow;
      requested = false;
      wire = await page(chat, query, current: current);
    }
    if (!current()) throw StateError('已切换会话');
    final merged = plan.merge(chat, wire);
    if (merged != null) {
      if (requested) tail!.accept(merged);
      if (sameProjection) bodies?.acceptUnchanged(plan.previous, merged);
      return merged;
    }
    // One ordinary read repairs an incomplete delta. Never merge partial
    // responses from the full-read fallback or use this path for writes.
    final full = await complete();
    checkReading(full, previous);
    if (!current() ||
        full.wire['notModified'] == true ||
        full.wire['indexOnly'] == true ||
        (full.wire['unchanged'] != null &&
            (full.wire['unchanged'] is! List ||
                full.wire['unchanged'].isNotEmpty)) ||
        rows(full.wire['rows']).any((r) => r.containsKey('textRef')) ||
        (full.wire['index'] is List &&
            full.wire['index'].length != rows(full.wire['rows']).length)) {
      throw StateError('无法核对消息索引');
    }
    return full;
  }
}
