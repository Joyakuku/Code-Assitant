part of 'workbench.dart';

// Signals never contain a page. Only a new authenticated read may publish it.
class _ReadySignal {
  Completer<void>? _wake;
  StreamSubscription<void>? _stream;
  Object? denial;
  bool closed = false;
  bool _pending = false;

  void _failed(Object error) {
    if (error is GatewayIdentityRejected ||
        error is GatewayHttpFailure && error.denied) {
      denial = error;
      _signal();
    }
  }

  void listen(Transport io, Chat chat) {
    try {
      _stream = io
          .updates([
            {
              'kind': 'session',
              ...chat.entry.spec,
              'host': chat.entry.host,
              'id': chat.id,
            },
          ])
          .listen((_) => _signal(), onError: _failed, cancelOnError: true);
    } catch (failure) {
      // Unsupported subscriptions retain the bounded passive retry.
      _failed(failure);
    }
  }

  void _signal() {
    final wake = _wake;
    if (wake == null || wake.isCompleted) {
      // A change during the in-flight read must wake the next wait, too.
      _pending = true;
    } else {
      wake.complete();
    }
  }

  Future<void> wait(int ms) async {
    if (closed || denial != null) return;
    if (_pending) {
      _pending = false;
      return;
    }
    final wake = _wake = Completer<void>();
    final timer = Timer(Duration(milliseconds: ms), _signal);
    try {
      await wake.future;
    } finally {
      timer.cancel();
      _wake = null;
    }
  }

  void close() {
    closed = true;
    _signal();
    unawaited(_stream?.cancel().catchError((Object _) {}));
    _stream = null;
  }
}

// One foreground recovery owns a single finite budget. A network signal
// spends one opportunity, not the remaining service checks.
final class _ResumeBudget {
  _ResumeBudget({this.used = 0, this.woke = false, this.pending});
  final int used;
  final bool woke;
  ({HistoryScan scan, Json request, String? login})? pending;

  _ResumeBudget next({bool wake = false}) =>
      _ResumeBudget(used: used + 1, woke: woke || wake, pending: pending);
}

typedef _ResumeOpportunity = ({
  Duration? delay,
  ForegroundNetworkWake? network,
  _ResumeBudget next,
  bool park,
});

/// One delay per interrupted foreground read. A temporarily inactive
/// Activity defers the same opportunity until focus returns.
final class _WarmRetry {
  _WarmRetry(this.delay, this.run, {this.network});
  final Duration? delay;
  final ForegroundNetworkWake? network;
  final void Function() run;
  Timer? _timer;
  StreamSubscription<void>? _watch;
  bool _due = false;
  void cancel() {
    _timer?.cancel();
    unawaited(_watch?.cancel().catchError((Object _) {}));
    _watch = null;
    _due = false;
  }

  void start() {
    cancel();
    if (network case final source?) {
      // Long outages do not create an endless poll. Only the first Android
      // network-ready event can spend a foreground opportunity.
      _watch = source.networkReady
          .take(1)
          .listen(
            (_) => _ready(),
            onError: (Object _) => cancel(),
            cancelOnError: true,
          );
    } else {
      _timer = Timer(delay!, _ready);
    }
  }

  void _ready() {
    _due = true;
    focus();
  }

  void focus() {
    if (!_due || !WidgetsBindingState.foreground) return;
    _due = false;
    run();
  }
}

extension SessionResume on Workbench {
  void readerDrawer(bool open) {
    if (open) {
      _resumeRetry?.cancel();
    } else {
      _resumeRetry?.start();
    }
  }

  // Only an absent default route can depend on a future Android callback.
  // A restarted gateway has the same route, so keep one bounded slow tier.
  // Delays are measured from the end of each attempt. No overlapping probes.
  static const _serviceDelays = [
    1400,
    3500,
    4500,
    7000,
    9000,
    10000,
    15000,
    20000,
    30000,
    45000,
  ];
  static const _offlineDelays = [1400, 3500, 4500, 10000];

  _ResumeOpportunity? _resumeOpportunity(
    Object failure,
    _ResumeBudget budget,
    String? owner,
  ) {
    final attempt = budget.used;
    final route = interruptedNetwork(failure);
    if (launchReading is! WarmReading &&
            (owner == null || !route && _resume?.binding == null) ||
        _disposed ||
        suspended ||
        runtime.hidden ||
        attempt >= _serviceDelays.length ||
        budget.pending?.scan.permits() == false ||
        failure is HistoryScanStopped ||
        !transientReadFailure(failure) ||
        failure is GatewayHttpFailure &&
            const {429, 501, 505, 511}.contains(failure.status)) {
      return null;
    }
    // A validated Android route may precede tsnet or the gateway. After
    // that single wake even another route loss uses the remaining slow
    // checks. Repeated Android callbacks cannot refresh either budget.
    final offline =
        !budget.woke &&
        failure is PrivateFailure &&
        failure.noRoute &&
        io is ForegroundNetworkWake;
    if (offline && attempt >= _offlineDelays.length) {
      return (
        delay: null,
        network: io as ForegroundNetworkWake,
        next: budget.next(wake: true),
        park: false,
      );
    }
    final ms = offline
        ? _offlineDelays[attempt]
        : failure is TimeoutException && attempt == 0
        ? 3000
        : _serviceDelays[attempt];
    final delay = Duration(milliseconds: ms);
    if (budget.pending?.scan.permits(delay) == false) return null;
    return (
      delay: delay,
      network: null,
      next: budget.next(),
      park: failure is GatewayHttpFailure,
    );
  }

  void _scheduleResumeRetry(_ResumeOpportunity opportunity, String? owner) {
    final local = launchReading;
    final ticket = connection, intent = runtime.intent, computer = host;
    _resumeRetry?.cancel();
    _resumeRetry = _WarmRetry(opportunity.delay, () {
      _resumeRetry = null;
      if (_disposed ||
          suspended ||
          connected ||
          runtime.hidden ||
          phase.isNotEmpty ||
          picking ||
          opportunity.next.pending?.scan.permits() == false ||
          ticket != connection ||
          intent != runtime.intent ||
          computer != host ||
          !identical(launchReading, local)) {
        return;
      }
      if (local is WarmReading && _resume == null) {
        _resume = (
          scope: local.scope,
          chat: local.chat,
          binding: local.binding,
          questions: null,
        );
      }
      unawaited(
        _connect(
          'https://$computer',
          resuming: true,
          startupOwner: _resume?.binding == null ? owner : null,
          budget: opportunity.next,
        ),
      );
    }, network: opportunity.network)..start();
  }

  Chat? _resumeTarget(String key, List enabled) {
    final parts = jsonDecode(key);
    if (parts is! List || parts.length != 3) throw ReadingRevoked();
    final id = str(parts[0]);
    if (Entry.wslId(id)) return null;
    if (!RegExp(r'^(codex|deepseek)(:[a-f0-9]{32})?$').hasMatch(id) ||
        enabled.where((v) => v == id).length != 1) {
      throw GatewayIdentityRejected(AuthFailure.entry);
    }
    // Until full discovery, expose no create capability from an old grant.
    final target = Entry(
      id,
      id.startsWith('deepseek')
          ? 'DeepSeek'
          : id == 'codex'
          ? 'Codex'
          : 'Codex CLI',
      false,
    );
    final chat = Chat(target, {'id': parts[2]});
    if (chat.key != key || !validThread(target, chat.id)) {
      throw ReadingRevoked();
    }
    return chat;
  }

  Future<T> _whenReady<T>(
    Chat chat,
    T value,
    bool Function(T) ready,
    Future<T> Function() read,
    bool Function() current,
  ) async {
    if (ready(value)) return value;
    resumeTiming?.call(Stage.historyWait);
    if (!current()) throw StateError('恢复已取消');
    final signal = _waitingHistory = _ReadySignal();
    if (api.discoveredTopics.contains('session')) signal.listen(io, chat);
    try {
      for (final delay in const [140, 320, 640, 1200]) {
        await signal.wait(delay);
        if (!current() || signal.closed) throw StateError('恢复已取消');
        if (signal.denial case final failure?) throw failure;
        value = await read();
        if (!current() || signal.closed) throw StateError('恢复已取消');
        if (signal.denial case final failure?) throw failure;
        if (ready(value)) return value;
      }
      throw TimeoutException('历史仍在准备');
    } finally {
      signal.close();
      if (identical(_waitingHistory, signal)) _waitingHistory = null;
    }
  }

  // A short list alone cannot prove deletion. Inspect the original row before
  // normal filtering so a denied, archived or moved member is never treated
  // as an inconclusive miss. No direct history read without a positive match.
  Future<({List<Chat> chats, bool more})> _restoreDirectory(
    Entry entry,
    String id, {
    bool exact = false,
  }) async {
    if (!validThread(entry, id)) throw ReadingRevoked();
    final offset = exact && !entry.deep ? 9900 : 0;
    final member = exact ? id : '';
    final data = await io.request(entry.listing(offset, '', member));
    final target = rows(
      data['sessions'],
    ).where((row) => row['id'] == id).toList();
    if (target.isNotEmpty) {
      final visible = api.decodeDirectory(entry, {
        'sessions': target,
        'complete': true,
      }, member: id);
      if (visible.chats.length != 1) throw ReadingRevoked();
    }
    if (data['pending'] == true || data['complete'] == false) {
      throw TimeoutException('目录仍在核对');
    }
    return api.decodeDirectory(entry, data, offset: offset, member: member);
  }

  Future<Snapshot?> _readResume(
    Chat target,
    String binding,
    int ticket,
    void Function(Stage) mark,
    _ResumeBudget budget,
  ) async {
    final local = launchReading;
    final held = local is WarmReading && local.binding == binding && useDelta
        ? local.retained
        : const <String, Json>{};
    final anchor =
        (local?.moved == true ? local?.currentMark : local?.mark)?.key ?? '';
    final scanEnabled = target.entry.deep && api.supportsResumeScan;
    final pending = budget.pending;
    final request = <String, dynamic>{
      'entry': target.entry.id,
      'host': target.entry.host,
      'id': target.id,
      'gatewayId': api.gatewayId,
      'identity': jsonDecode(api.identity)[1],
      'binding': sha256.convert(utf8.encode(binding)).toString(),
      'known': [for (final r in held.values) "${r['key']}:${r['version']}"],
      // Local scrolling is independent of the immutable server scan scope.
      'anchor':
          pending?.request['anchor'] ??
          (anchor.length <= 128 &&
                  !(api.separateProse(target) && anchor.startsWith('process-'))
              ? anchor
              : ''),
      'limit': 50,
      if (scanEnabled) 'scanWindow': 1,
      if (api.supportsContinuity && target.entry.id == 'codex') 'continuity': 1,
    };
    if (pending != null &&
        (!scanEnabled || jsonEncode(pending.request) != jsonEncode(request))) {
      throw HistoryScanStopped();
    }
    final epoch = generation;
    final login = api.resumeLogin;
    bool current() =>
        ticket == connection &&
        epoch == generation &&
        !_disposed &&
        !suspended &&
        (!scanEnabled || login == api.resumeLogin) &&
        _resume?.binding == binding;
    Future<Json> window(String? scan) async {
      final Json result;
      try {
        result = await io.request(
          '/api/session/resume',
          scan == null ? request : {...request, 'scan': scan},
        );
      } on GatewayHttpFailure catch (error) {
        if (current() && error.cursorChanged) {
          return {
            'entry': target.entry.id,
            'host': target.entry.host,
            'status': 'preparing',
            'reason': 'reload',
          };
        }
        if (!current() ||
            error.denied ||
            error.status != 409 && !(scan != null && error.status == 503) ||
            !transientReadFailure(error)) {
          rethrow;
        }
        // A known desktop outage can use the existing event-driven wait
        // without rebuilding a healthy private network or authentication.
        return {
          'entry': target.entry.id,
          'host': target.entry.host,
          'status': 'preparing',
          'reason': 'unavailable',
        };
      }
      if (!current()) throw StateError('恢复已取消');
      if (result['entry'] != target.entry.id ||
          result['host'] != target.entry.host ||
          !const ['ready', 'preparing', 'missing'].contains(result['status'])) {
        throw ReadingRevoked();
      }
      return result;
    }

    final windows = scanEnabled ? pending?.scan ?? HistoryScan() : null;
    Future<Json> read() => windows == null
        ? window(null)
        : windows.read(window, current: current, resume: true);
    mark(Stage.resumeRead);
    Json result;
    try {
      result = await _whenReady(
        target,
        await read(),
        (r) => r['status'] != 'preparing' || r['reason'] == 'reload',
        read,
        current,
      );
    } catch (_) {
      // Keep only a genuine continuation, never turn an ordinary directory
      // outage into a 45-second cap on the service recovery schedule.
      if (windows != null && windows.started && current()) {
        budget.pending = (scan: windows, request: request, login: login);
      }
      rethrow;
    }
    budget.pending = null;
    if (!current()) throw StateError('恢复已取消');
    final recheck =
        result['status'] == 'missing' ||
        result['status'] == 'preparing' && result['reason'] == 'reload';
    if (recheck) {
      switch (result['reason']) {
        case 'deleted':
          return null;
        case 'revoked':
        case 'conflict':
          throw ReadingRevoked();
        case null:
        case 'absent':
        case 'reload':
          break;
        default:
          throw ReadingRevoked();
      }
      // Legacy missing conflated a delayed directory and a rejected delta.
      // Require fresh positive evidence for this exact member and full page.
      final directory = await _restoreDirectory(
        target.entry,
        target.id,
        exact: true,
      );
      final member = directory.chats.singleOrNull;
      if (!current()) throw StateError('恢复已取消');
      if (member == null) throw TimeoutException('目录仍在核对');
      if (member.key != target.key) throw ReadingRevoked();
      final page = await api.page(
        member,
        'mode=recent&limit=50',
        current: current,
      );
      result = {'member': member.row, 'page': page};
      if (!current()) throw StateError('恢复已取消');
    }
    final row = obj(result['member']);
    final chat = api
        .decodeDirectory(target.entry, {
          'sessions': [row],
          'complete': true,
        }, member: target.id)
        .chats
        .singleOrNull;
    if (chat == null || chat.key != target.key) throw ReadingRevoked();
    mark(Stage.targetVerified);
    mark(Stage.authenticated);
    mark(Stage.listed);
    Snapshot verify(Json wire) {
      if (wire['pending'] == true || wire['reset'] == true) {
        throw TimeoutException('历史仍在准备');
      }
      if (wire['rows'] is! List) throw ReadingRevoked();
      final fresh = Snapshot(chat, wire);
      if (!fresh.actionAllowed('read') ||
          fresh.binding != binding &&
              !fresh._desktopReadingTransition(binding) ||
          fresh.meta['id'] != chat.id ||
          fresh.meta['loadingHistory'] == true ||
          fresh.meta['available'] == false ||
          fresh.meta['archived'] == true ||
          fresh.meta['temporary'] == true ||
          fresh.meta['sideChat'] == true ||
          fresh.meta['attachedParent'] != null ||
          fresh.meta['attachedParentId'] != null ||
          fresh.meta['parentId'] != null ||
          fresh.meta['orphanedSideChat'] == true ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(fresh.account)) {
        throw ReadingRevoked();
      }
      checkReading(fresh, null);
      return fresh;
    }

    final fresh = verify(obj(result['page']));
    if (recheck) {
      return RecentDelta.resume(fresh, const {}) ?? (throw ReadingRevoked());
    }
    if (fresh.binding != binding) {
      // A runtime transition never inherits an old delta or editor scope.
      final full = await api.page(
        chat,
        'mode=recent&limit=50',
        current: current,
      );
      if (!current()) throw StateError('恢复已取消');
      final replaced = verify(full);
      if (fresh.binding != replaced.binding) throw ReadingRevoked();
      return RecentDelta.resume(replaced, const {}) ?? (throw ReadingRevoked());
    }
    final merged = RecentDelta.resume(fresh, held);
    if (merged != null) {
      timing.network.recordResume(
        held.length,
        (merged.wire['unchanged'] as List).length,
      );
      if (held.isNotEmpty && (merged.wire['unchanged'] as List).isNotEmpty) {
        mark(Stage.deltaHit);
      }
      if (merged.separateProse != api.separateProse(chat)) {
        // /session/resume proves the member but cannot negotiate prose.
        // Verify even an apparently all-public tail before using its older
        // cursor. A process may first appear on an earlier page.
        final projected = await api.refreshPage(
          chat,
          useDelta ? merged : null,
          current,
          retained: held,
          observe: true,
        );
        if (!current()) throw StateError('恢复已取消');
        if (projected.binding != merged.binding) throw ReadingRevoked();
        return verify(projected.wire);
      }
      return merged;
    }
    if (held.isEmpty || !current()) throw ReadingRevoked();
    timing.network.recordResume(held.length, 0);
    mark(Stage.deltaRepair);
    final full = await api.page(chat, 'mode=recent&limit=50', current: current);
    if (!current()) throw StateError('恢复已取消');
    return RecentDelta.resume(verify(full), const {}) ??
        (throw ReadingRevoked());
  }

  void _prefetchEditor(WarmReading local) {
    final port = io;
    if (port is! PrivateTransport) return;
    final key = local.editorKey;
    _editorOwner = key;
    _editorBatch = () async {
      try {
        port.flushEdits();
        await _editorWrites;
        await Future.wait([cursors.drain(key), bookmarks.drain(key)]);
        if (!identical(launchReading, local) || _editorOwner != key) {
          return null;
        }
        return Map<String, String?>.of(
          await port.readEditor([
            for (final prefix in [
              'draft',
              'cursor',
              'quotes',
              'outbox',
              'pending',
              'composition',
              'files',
              'reading',
            ])
              '$prefix:$key',
          ]),
        );
      } catch (_) {
        return null;
      }
    }();
  }

  void rail(Object owner, bool mounted) {
    if (!mounted) {
      _rails.remove(owner);
      return;
    }
    _rails.add(owner);
    unawaited(requestDirectory());
  }

  Future<void> requestDirectory({
    bool forAlert = false,
    bool refreshApps = false,
  }) async {
    final chat = selected;
    if (!connected ||
        !forAlert && !refreshApps && !_targeted ||
        suspended ||
        pickerPaused) {
      return;
    }
    final active = _discovering;
    if (active != null) return active;
    final task = _completeSidebar(api, generation, entry, chat, refreshApps);
    _discovering = task;
    try {
      await task;
    } finally {
      if (identical(_discovering, task)) _discovering = null;
    }
  }

  Future<void> _completeSidebar(
    Gateway gateway,
    int ticket,
    Entry? active,
    Chat? chat,
    bool refreshApps,
  ) async {
    bool current() =>
        !_disposed &&
        connected &&
        !pickerPaused &&
        identical(api, gateway) &&
        generation == ticket &&
        entry == active &&
        selected?.key == chat?.key;
    try {
      final enabled = await gateway.authenticate(passive: true);
      if (!current()) return;
      final entries = await gateway.clients(enabled, current: current);
      if (!current()) return;
      // Keep object identity used by the mounted chat and update its metadata.
      if (active != null) {
        final index = entries.indexWhere((e) => e.id == active.id);
        if (index < 0) {
          _accessDenied();
          return;
        }
        active.update(entries[index]);
        entries[index] = active;
      }
      gateway.entries = entries;
      if (directoryError == '侧栏暂时无法更新') directoryError = '';
      _sidebarChanged();
      // Manual refresh also rechecks the active directory through refreshOnline.
      if (!refreshApps && current() && _rails.isNotEmpty && chat != null) {
        await _checkDirectory(chat.entry, chat, current, publish: true);
      }
    } catch (e) {
      if (!current()) return;
      if (e is GatewayIdentityRejected || e is GatewayHttpFailure && e.denied) {
        _accessDenied();
        return;
      }
      directoryError = '侧栏暂时无法更新';
      _sidebarChanged();
    }
  }
}
