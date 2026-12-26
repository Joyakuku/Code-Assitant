part of 'workbench.dart';

/// One ordered projection, split only where adjacency has not been proved.
/// Gaps name the first row on the right. They never enter the message list,
/// the editor, a file manifest or the set of server-issued message IDs.
final class TimelineWindow {
  const TimelineWindow(this.items, [this.gaps = const {}]);
  final List<Json> items;
  final Set<String> gaps;

  static const maxRows = 300;
  static const maxBytes = 4 * mib;
  static const _retainRows = 225;
  static final _sizes = Expando<int>();
  // Warm rows can contain measured layout objects. Never serialize them
  // or allocate another full copy of a large text merely to budget it.
  static int _estimate(Object? value) {
    if (value is String) return 24 + 2 * value.length;
    if (value is List) {
      return value.fold<int>(32, (sum, v) => sum + _estimate(v));
    }
    if (value is Map) {
      return value.values.fold<int>(
        64 + 32 * value.length,
        (sum, v) => sum + _estimate(v),
      );
    }
    return value == null || value is num || value is bool ? 8 : 256;
  }

  static int _cost(Json row) => _sizes[row] ??= _estimate(row);

  static Set<String> _keys(List<Json> page) {
    final keys = page.map((m) => str(m['key'])).toSet();
    if (keys.contains('') || keys.length != page.length) {
      throw StateError('消息游标重复或缺失');
    }
    return keys;
  }

  /// A prepended question or process summary before the actual cursor is
  /// context, not proof that all intervening messages have been delivered.
  static List<Json> page(Json wire) {
    final raw = wire['rows'];
    if (raw is! List ||
        wire['pending'] == true ||
        wire['reset'] == true ||
        wire['scanReset'] == true ||
        wire['indexOnly'] == true) {
      throw StateError('最近页尚未核实');
    }
    final result = rows(raw);
    if (result.length != raw.length) throw StateError('消息格式不完整');
    _keys(result);
    final head = result.indexWhere((r) => r['key'] == wire['before']);
    if (head > 0) result.removeRange(0, head);
    return result;
  }

  /// The gateway may repeat the original input and process summaries for a
  /// turn cut by the quota. They are visible context, each with an unproven
  /// boundary. Only the actual older page can establish adjacency.
  TimelineWindow withContext(Json wire) {
    if (items.isEmpty || items.first['key'] != wire['before']) return this;
    final raw = rows(wire['rows']);
    final cut = raw.indexWhere((r) => r['key'] == wire['before']);
    if (cut <= 0 ||
        raw.first['role'] != 'user' ||
        raw.first['originalQuestion'] != true ||
        str(raw.first['turnId']).isEmpty) {
      return this;
    }
    final context = raw.take(cut).toList();
    if (context.any((r) => r['turnId'] != items.first['turnId']) ||
        context.skip(1).any((r) => r['kind'] != 'processPage')) {
      return this;
    }
    return TimelineWindow(
      [...context, ...items],
      {
        ...gaps,
        for (final r in context.skip(1)) str(r['key']),
        str(items.first['key']),
      },
    );
  }

  /// A complete ordered page replaces only its covered suffix. A burst may
  /// roll every key out of the recent response while the reader is above it.
  ({TimelineWindow window, bool keptHead}) recent(
    List<Json> page, {
    required bool more,
    required String? anchor,
  }) {
    final keys = _keys(page);
    if (items.isEmpty) return (window: TimelineWindow(page), keptHead: false);
    if (page.isEmpty) {
      if (more) throw StateError('最近页缺少边界');
      return (window: TimelineWindow(page), keptHead: false);
    }
    final old = {for (final row in items) row['key']: row};
    for (var i = 0; i < page.length; i++) {
      final held = old[page[i]['key']];
      if (held != null && samePayload(held, page[i])) page[i] = held;
    }
    final first = str(page.first['key']);
    final cut = items.indexWhere((row) => keys.contains(row['key']));
    final aligned = cut >= 0 && items[cut]['key'] == first;
    final disjoint =
        cut < 0 && more && anchor != null && old.containsKey(anchor);
    final end = disjoint ? items.length : cut;
    if (end <= 0 || !more && !aligned) {
      return (window: TimelineWindow(page), keptHead: false);
    }
    final prefix = items.take(end);
    final bounds = {
      for (final row in prefix)
        if (gaps.contains(row['key'])) str(row['key']),
      if (disjoint || !aligned || gaps.contains(first)) first,
    };
    return (
      window: TimelineWindow([...prefix, ...page], bounds),
      keptHead: true,
    );
  }

  TimelineWindow prepend(List<Json> page) {
    _keys(page);
    final seen = {for (final row in items) row['key']};
    return TimelineWindow([
      for (final row in page)
        if (!seen.contains(row['key'])) row,
      ...items,
    ], gaps);
  }

  /// The server was asked for the contiguous page immediately before [right].
  /// Nothing on the left is removed just because it was absent in that page.
  TimelineWindow fill(String right, List<Json> page, {required bool more}) {
    final at = items.indexWhere((r) => r['key'] == right);
    if (!gaps.contains(right) || at <= 0 || page.isEmpty) {
      throw StateError('中间页已变化');
    }
    final keys = _keys(page);
    if (items.skip(at).any((row) => keys.contains(row['key']))) {
      throw StateError('中间页顺序已变化');
    }
    final join = page.indexWhere((r) => r['key'] == items[at - 1]['key']);
    final left = items.take(at).map((r) => r['key']).toSet();
    final additions = page.skip(join + 1);
    if (additions.any((r) => left.contains(r['key'])) || join < 0 && !more) {
      throw StateError('中间页边界尚未核实');
    }
    final bounds = {...gaps}..remove(right);
    if (join < 0) bounds.add(str(page.first['key']));
    final result = [...items.take(at), ...additions, ...items.skip(at)];
    if (join >= 0) {
      // A common key must still be the same logical row.
      final a = items[at - 1], b = page[join];
      if (a['turnId'] != b['turnId'] ||
          a['role'] != b['role'] ||
          a['kind'] != b['kind']) {
        throw StateError('消息归属已变化');
      }
      result[at - 1] = b;
    }
    return TimelineWindow(result, bounds);
  }

  static final _key = RegExp(
    r'^(?:[a-f0-9]{24}-(?:[0-9]+|error)|process-[a-f0-9]{24})$',
  );
  static final _stamp = RegExp(r'^[a-f0-9]{24}$');

  // Old servers have no revision on ranges. Keep the mounted copy in that
  // case. This check can never authorize a control or change the live scope.
  Future<({TimelineWindow window, Json wire, List<Json> page})?> recheck(
    Gateway api,
    Snapshot? previous,
    Snapshot next,
    String? anchor,
    bool Function() current,
  ) async {
    final stamp = next.wire['sourceVersion'];
    if (previous == null ||
        anchor == null ||
        !_key.hasMatch(anchor) ||
        next.deep ||
        next.account.isEmpty ||
        !_stamp.hasMatch(str(stamp)) ||
        previous.binding != next.binding ||
        previous.separateProse != next.separateProse ||
        previous.wire['sourceVersion'] == stamp ||
        next.wire['hasNewer'] == true ||
        next.wire['gaps'] == true) {
      return null;
    }
    final at = items.indexWhere((r) => r['key'] == anchor);
    if (at < 0 || !_stamp.hasMatch(str(items[at]['version']))) return null;
    final tail = rows(next.wire['rows']);
    if (tail.any((r) => r['key'] == anchor)) return null;
    // During live output do not re-read an old row for each changed tool.
    // A silent source edit or the transition to idle is a repair opportunity.
    if (next.active && previous.wire['version'] != next.wire['version']) {
      return null;
    }
    final Json wire;
    try {
      wire = await api.page(
        next.chat,
        'mode=range&start=$anchor&end=$anchor&limit=1',
        prose: next.separateProse,
      );
    } on GatewayHttpFailure catch (error) {
      if (error.denied) rethrow;
      return null;
    } on GatewayIdentityRejected {
      rethrow;
    } catch (_) {
      return null;
    }
    if (!current()) return null;
    final meta = obj(wire['meta']);
    if (wire['readable'] == false ||
        meta['readable'] == false ||
        obj(meta['access'])['readable'] == false ||
        meta['available'] == false ||
        meta['archived'] == true) {
      throw ReadingRevoked();
    }
    if (wire['sourceVersion'] != stamp ||
        wire['pending'] == true ||
        wire['scanReset'] == true ||
        wire['gaps'] == true ||
        wire['hasNewer'] == true ||
        meta['loadingHistory'] == true ||
        meta['id'] == null ||
        meta['draftAccountIdentity'] == null) {
      return null;
    }
    for (final k in [
      'id',
      'cwd',
      'owner',
      'provider',
      'auth',
      'modelProvider',
      'draftAccountIdentity',
      'attachedParent',
      'temporary',
      'sideChat',
    ]) {
      if (!samePayload(meta[k], next.meta[k])) throw ReadingRevoked();
    }
    if (meta['host'] != null && meta['host'] != next.chat.entry.host ||
        obj(meta['access'])['runtime'] != next.access['runtime']) {
      throw ReadingRevoked();
    }
    final range = obj(wire['range']);
    final raw = wire['rows'];
    if (raw is! List || raw.length != rows(raw).length) return null;
    final page = rows(raw);
    final replacement = page.singleOrNull;
    final deleted = wire['deleted'];
    final removed =
        wire['reset'] == true &&
        raw.isEmpty &&
        deleted is List &&
        deleted.length == 1 &&
        deleted.first == anchor &&
        range['complete'] == false &&
        range['start'] == null &&
        range['end'] == null;
    final old = items[at];
    if (!removed &&
        (wire['reset'] == true ||
            range['complete'] != true ||
            range['start'] != anchor ||
            range['end'] != anchor ||
            replacement == null ||
            replacement['key'] != anchor ||
            !_stamp.hasMatch(str(replacement['version'])) ||
            replacement['turnId'] != old['turnId'] ||
            replacement['kind'] != old['kind'] ||
            replacement['role'] != old['role'] ||
            replacement.containsKey('textRef') ||
            deleted is! List ||
            deleted.isNotEmpty)) {
      return null;
    }
    final result = [...items];
    final bounds = {...gaps};
    if (removed) {
      result.removeAt(at);
      if (bounds.remove(anchor) && at > 0 && at < result.length) {
        bounds.add(str(result[at]['key']));
      }
      if (result.isNotEmpty) bounds.remove(result.first['key']);
    } else {
      if (samePayload(old, replacement)) page[0] = old;
      result[at] = page.single;
    }
    return (window: TimelineWindow(result, bounds), wire: wire, page: page);
  }

  /// Budget wire rows independently from the existing body and image caches.
  /// Shrink past the high watermark so each new row need not evict a page.
  TimelineWindow bounded(
    String? anchor, {
    String? incoming,
    bool pressure = false,
    int sourceRows = 0,
  }) {
    var bytes = 0;
    for (final row in items) {
      bytes += _cost(row);
    }
    // Older sources can return one non-indexed, indivisible page. Its
    // rows are already held by the live Snapshot. Keep search and selection
    // over those same objects without extending the budget for extra pages.
    final limit = sourceRows.clamp(maxRows, 1024);
    if (!pressure && items.length <= limit && bytes <= maxBytes) return this;
    final last = items.length - 1;
    if (last < 0) return this;
    final focus = items.indexWhere((r) => r['key'] == anchor);
    final edge = items.indexWhere((r) => r['key'] == incoming);
    final keep = <int>{};
    var used = 0;
    final count = pressure ? 100 : _retainRows;
    final target = pressure ? maxBytes ~/ 2 : maxBytes * 3 ~/ 4;
    if (items.length <= count && bytes <= target) return this;
    bool take(int i, {bool required = false}) {
      if (i < 0 || i > last) return false;
      if (keep.contains(i)) return true;
      final size = _cost(items[i]);
      if (!required && (keep.length >= count || used + size > target)) {
        return false;
      }
      used += size;
      keep.add(i);
      return true;
    }

    take(focus, required: true);
    take(last, required: true);
    take(edge, required: true);
    if (used > maxBytes) throw StateError('阅读窗口超出可用空间');
    // Do not cherry-pick small rows after a budget miss: each retained range
    // must be contiguous up to its last verified neighbour.
    final arms = [
      if (focus >= 0) ...[(focus, -1), (focus, 1)],
      (last, -1),
      if (edge >= 0) (edge, 1),
    ];
    for (int d = 1; arms.isNotEmpty && keep.length < count; d++) {
      arms.removeWhere((arm) => !take(arm.$1 + d * arm.$2));
    }
    final result = <Json>[];
    final bounds = <String>{};
    for (final i in keep.toList()..sort()) {
      final row = items[i];
      if (result.isNotEmpty &&
          (!keep.contains(i - 1) || gaps.contains(row['key']))) {
        bounds.add(str(row['key']));
      }
      result.add(row);
    }
    return TimelineWindow(result, bounds);
  }
}
