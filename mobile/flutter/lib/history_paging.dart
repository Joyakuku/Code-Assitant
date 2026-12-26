part of 'workbench.dart';

/// A history failure affects a cursor, not the selected host or submission
/// authority. Keep the old display mounted while a verified window catches up.
final class _HistoryRetry {
  _HistoryRetry(this.gap, this.cursor, {this.more = false});
  final bool more;
  final String? gap;
  final String cursor;
  Timer? timer;
}

extension HistoryPaging on Workbench {
  bool get historyPaused => _history != null;
  String get historyPrompt => !historyPaused
      ? ''
      : _history!.more
      ? '点按继续找回阅读位置'
      : '历史暂不可用，点按重试';
  bool get inlineHistoryError => historyPaused && error == _historyMessage;
  static const _historyMessage = '无法加载更早的消息';

  void _clearHistoryRetry() {
    _history?.timer?.cancel();
    if (inlineHistoryError) error = '';
    _history = null;
  }

  void _historyFailed(
    Object failure,
    String cursor, {
    String? gap,
    bool retry = true,
  }) {
    _clearHistoryRetry();
    final issue = _history = _HistoryRetry(gap, cursor);
    if (error.isEmpty) error = _historyMessage;
    if (failure is PrivateRouteChanged) {
      _readInterrupted(failure);
      return;
    }
    final changed = failure is GatewayHttpFailure && failure.cursorChanged;
    if (!retry ||
        failure is HistoryScanStopped ||
        !(changed || transientReadFailure(failure)) ||
        failure is GatewayHttpFailure &&
            const {429, 501}.contains(failure.status)) {
      return;
    }
    final epoch = _displayEpoch;
    issue.timer = Timer(const Duration(milliseconds: 500), () {
      if (identical(issue, _history) &&
          epoch == _displayEpoch &&
          !runtime.hidden &&
          WidgetsBindingState.foreground) {
        unawaited(retryHistory(recheck: changed));
      }
    });
  }

  /// Only release the inert rows after locating the user's latest position.
  /// The old position need not be used if they explicitly chose the live tail.
  void _joinHistory({bool tail = false}) {
    final local = launchReading;
    if (!joiningWindow || local == null) return;
    final mark = local.moved ? local.currentMark : local.mark;
    final actual = mark?.resolve(messages, earlier: before.isNotEmpty);
    if (!tail && actual == null) return;
    location = tail ? null : actual;
    _lastBookmark = location?.encoded;
    unawaited(bookmarks.save(draftKey, _lastBookmark));
    _joiningWindow = false;
    _clearHistoryRetry();
    session.local = null;
    resumeTiming?.call(Stage.historyReady);
    scheduleScreen();
  }

  void showLatestHistory() {
    if (!joiningWindow || !historyPaused) return;
    _joinHistory(tail: true);
    _historyChanged();
  }

  Future<void> retryHistory({bool recheck = false}) async {
    final issue = _history;
    if (issue == null ||
        !connected ||
        reading ||
        suspended ||
        pickerPaused ||
        view == null ||
        !WidgetsBindingState.foreground) {
      return;
    }
    if (!joiningWindow && issue.gap == null && before != issue.cursor) {
      _clearHistoryRetry();
      _historyChanged();
      return;
    }
    issue.timer?.cancel();
    final ticket = generation, epoch = _displayEpoch;
    bool current() =>
        ticket == generation &&
        epoch == _displayEpoch &&
        connected &&
        !suspended &&
        !pickerPaused;
    if (recheck) {
      await refresh(directory: false, full: true);
      if (!current() || !identical(issue, _history)) return;
    }
    final hold = joiningWindow;
    final seen = <String>{};
    do {
      final gap = issue.gap;
      if (gap != null && !session.timeline.gaps.contains(gap)) {
        _clearHistoryRetry();
        _historyChanged();
        return;
      }
      final key = gap ?? before;
      if (key.isEmpty || !seen.add(key)) break;
      await older(gap: gap, retry: false);
      if (!current() ||
          !hold ||
          !joiningWindow ||
          !identical(issue, _history)) {
        return;
      }
    } while (seen.length < Workbench._automaticPages);
  }

  Future<String> _restoreHistory(
    Chat chat,
    Snapshot fresh,
    String cursor,
    ReadingPosition mark,
    ReadingPosition? Function() activeMark,
    List<Json> merged,
    Set<String> keys,
    List<(Json, List<Json>)> restored,
    bool Function() current,
  ) async {
    final seen = <String>{};
    while (cursor.isNotEmpty &&
        seen.length < Workbench._automaticPages &&
        seen.add(cursor) &&
        activeMark() == mark &&
        !keys.contains(mark.key) &&
        mark.resolve(merged, earlier: true) == null) {
      try {
        final wire = await api.page(
          chat,
          'mode=older&limit=50&before=${encode(cursor)}',
          current: current,
          prose: fresh.separateProse,
        );
        if (!current()) break;
        final history = _olderRows(wire, fresh, cursor, keys);
        restored.add((wire, history));
        merged.insertAll(0, history);
        cursor = str(wire['before']);
      } catch (failure) {
        if (!current()) break;
        if (failure is GatewayIdentityRejected ||
            failure is GatewayHttpFailure && failure.denied ||
            failure is ReadingRevoked) {
          rethrow;
        }
        // The latest page, editor and pending receipt were all verified.
        // The old page is optional and has its own bounded retry.
        if (activeMark() != null) _historyFailed(failure, cursor);
        break;
      }
    }
    final latest = activeMark();
    if (current() &&
        latest != null &&
        !historyPaused &&
        cursor.isNotEmpty &&
        latest.resolve(merged, earlier: true) == null) {
      // Reaching the bounded page budget is not permission to jump to the
      // live tail. Allow another bounded chunk only at the reader's request.
      _history = _HistoryRetry(null, cursor, more: true);
    }
    return cursor;
  }

  // Never load the entire transcript on a foreground reconnect. Each batch
  // follows the server cursor and stops if the user's reading intent changes.
  Future<bool> seekBookmark({
    bool automatic = false,
    bool Function()? stillHere,
  }) async {
    final mark = location, ticket = generation, binding = view?.binding;
    if (mark == null ||
        binding == null ||
        !connected ||
        reading ||
        seeking ||
        pickerPaused ||
        suspended ||
        before.isEmpty ||
        messages.any((r) => r['key'] == mark.key)) {
      return false;
    }
    final token = Object();
    _seeking = token;
    final cursors = <String>{};
    bool valid() =>
        _seeking == token &&
        (stillHere?.call() ?? true) &&
        ticket == generation &&
        connected &&
        !pickerPaused &&
        !suspended &&
        view?.binding == binding &&
        location == mark;
    try {
      while (valid() &&
          before.isNotEmpty &&
          cursors.length < (automatic ? Workbench._automaticPages : 10) &&
          cursors.add(before)) {
        final previous = before;
        await older();
        if (!valid() || previous == before) return false;
        final point = readableLocation;
        if (point != null) return locate(ticket, point, reveal: false);
        if (messages.any((r) => r['key'] == mark.key)) return false;
      }
      return false;
    } finally {
      if (_seeking == token) cancelSeek();
    }
  }

  List<Json> _olderRows(
    Json wire,
    Snapshot snapshot,
    String cursor,
    Set<String> known,
  ) {
    final meta = obj(wire['session'] ?? wire['meta']);
    final account =
        wire['draftAccountIdentity'] ?? meta['draftAccountIdentity'];
    if (account != null && account != snapshot.account ||
        meta['id'] != null && meta['id'] != snapshot.chat.id ||
        wire['readable'] == false ||
        meta['readable'] == false ||
        obj(meta['access'])['readable'] == false ||
        meta['attachedParent'] != null ||
        meta['temporary'] == true ||
        wire['attachedParent'] != null ||
        wire['temporary'] == true ||
        ['cwd', 'owner', 'provider', 'auth', 'modelProvider'].any(
          (field) =>
              meta.containsKey(field) && meta[field] != snapshot.meta[field],
        )) {
      // An explicit identity or access conflict must invalidate a restoring
      // reader. A bad cursor alone can still be retried on the same account.
      throw ReadingRevoked();
    }
    final raw = wire['rows'];
    if (wire['reset'] == true ||
        wire['pending'] == true ||
        wire['before'] == cursor ||
        raw is! List) {
      throw StateError('分页已变化');
    }
    final page = rows(raw);
    final keys = page.map((row) => str(row['key'])).toSet();
    if (keys.contains('') || keys.length != raw.length) {
      throw StateError('分页已变化');
    }
    return page.where((r) => known.add(r['key'])).toList();
  }

  Future<void> older({String? gap, bool retry = true}) async {
    final snapshot = view;
    if (snapshot == null ||
        selected == null ||
        !connected ||
        reading ||
        suspended ||
        pickerPaused ||
        (gap == null ? before.isEmpty : !session.timeline.gaps.contains(gap))) {
      return;
    }
    final mark = timing.start(Stage.older);
    final t = generation, cursor = gap ?? before, epoch = _displayEpoch;
    final base = session.timeline;
    bool current() =>
        t == generation &&
        epoch == _displayEpoch &&
        connected &&
        !suspended &&
        !pickerPaused &&
        view?.binding == snapshot.binding &&
        identical(base, session.timeline) &&
        (gap != null || before == cursor);
    reading = true;
    _historyChanged();
    try {
      final wire = await api.page(
        selected!,
        'mode=older&limit=50&before=${encode(cursor)}',
        current: current,
        prose: snapshot.separateProse,
      );
      if (!current()) return;
      final page = _olderRows(
        wire,
        snapshot,
        cursor,
        gap == null ? messages.map((r) => str(r['key'])).toSet() : <String>{},
      );
      final cursorBefore = str(wire['before']);
      final next = gap == null
          ? base.prepend(page)
          : base.fill(gap, page, more: cursorBefore.isNotEmpty);
      before = session.commit(
        next,
        gap == null ? cursorBefore : before,
        incoming: page.firstOrNull?['key'],
      );
      _updateReading(snapshot, wire, page);
      mark(Stage.history);
      if (joiningWindow) {
        _joinHistory();
      } else if (_history?.gap == gap) {
        _clearHistoryRetry();
      }
    } catch (failure) {
      final active = current();
      mark(active ? Stage.failed : Stage.cancelled);
      if (!active) return;
      if (failure is GatewayHttpFailure && failure.sessionDenied ||
          failure is ReadingRevoked) {
        _withdrawSession();
      } else if (failure is GatewayIdentityRejected ||
          failure is GatewayHttpFailure && failure.denied) {
        _accessDenied(
          failure is GatewayIdentityRejected ? failure.reason : null,
        );
      } else {
        _historyFailed(failure, cursor, gap: gap, retry: retry);
      }
    } finally {
      if (t == generation) {
        reading = false;
        _historyChanged();
      }
    }
  }
}
