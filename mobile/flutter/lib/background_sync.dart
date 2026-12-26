part of 'workbench.dart';

/// The foreground subscriber only prepares the native host. Background work
/// uses a new transport epoch, after the UI has surrendered every write grant.
final class _BackgroundSync {
  _BackgroundSync(this.w, this.platform) {
    platform.listen((id, reason) {
      if (id != _candidate) return;
      _end(reason == 'user' ? '上次后台保持已手动停止' : '上次后台保持受系统或网络限制');
      // A visible Activity can be paused long enough for an unclaimed
      // service grant to expire. A user stop must remain final for this run.
      _prepareOnFocus = reason == 'limited' && w.connected && !w.runtime.hidden;
      if (reason == 'route' && w.connected && !w.runtime.hidden) {
        w._readInterrupted(const PrivateRouteChanged());
      }
    });
  }
  final Workbench w;
  final BackgroundHost platform;
  String _status = '', _statusScope = '';
  String get status => _statusScope == w.scope ? _status : '';
  set status(String value) {
    _status = value;
    _statusScope = w.scope;
  }

  TaskSnapshot? _prepared;
  static int _next = 0;
  int? _candidate;
  String _mode = 'off';
  int _epoch = 0;
  bool handingOff = false;
  bool _prepareOnFocus = false;
  StreamSubscription<void>? _subscription;
  Timer? _retry;
  _PassiveRun? _run;
  void _cancelWatch() {
    _epoch++;
    _retry?.cancel();
    _subscription?.cancel();
    _subscription = null;
  }

  void _disarm() {
    final id = _candidate;
    _candidate = null;
    if (id != null) unawaited(platform.stop(id));
  }

  void reset() {
    _prepareOnFocus = false;
    _cancelWatch();
    _disarm();
    _mode = 'off';
    _prepared = null;
    _run?.close();
    _run = null;
  }

  void dispose() {
    reset();
    platform.listen(null);
  }

  void focusReturned() {
    if (_prepareOnFocus &&
        WidgetsBindingState.foreground &&
        !w.onlineActionsPaused) {
      prepare();
    }
  }

  void prepare() {
    if (w.savingPreferences ||
        !w.connected ||
        w.runtime.hidden ||
        w.pickerPaused) {
      return;
    }
    final mode = w.preferencesInvalid || !w.api.supportsBackground
        ? 'off'
        : w.preferences.background;
    if (_mode == mode && (mode != 'always' || _candidate != null)) return;
    reset();
    _mode = mode;
    if (mode == 'off') return;
    final epoch = _epoch;
    bool current() =>
        epoch == _epoch && !w._disposed && w.connected && !w.runtime.hidden;
    Future<void> arm() async {
      if (!current() || _candidate != null) return;
      final id = _candidate = ++_next;
      if (!await platform.arm(w.host, mode, id) &&
          current() &&
          _candidate == id) {
        _candidate = null;
        _prepareOnFocus = mode == 'always';
        status = '系统暂不允许后台保持';
      }
    }

    if (mode == 'always') {
      unawaited(arm());
      return;
    }
    // Turning off task notifications must not stop the activity observer.
    bool busy = false, dirty = false;
    int watchEpoch = 0;
    int failures = 0;
    Future<void> update() async {
      if (!current()) return;
      if (busy) {
        dirty = true;
        return;
      }
      busy = true;
      final watcher = watchEpoch;
      try {
        do {
          dirty = false;
          final state = TaskSnapshot.parse(
            await w.io.request('/api/mobile/tasks'),
          );
          if (!current() || watcher != watchEpoch) return;
          failures = 0;
          _prepared = state;
          if (state.running > 0) {
            await arm();
          } else {
            _disarm();
          }
        } while (current() && dirty);
      } catch (error) {
        if (!current() || watcher != watchEpoch) return;
        _disarm();
        if (error is GatewayHttpFailure && error.denied) {
          w._accessDenied();
        } else if (++failures <= 2) {
          _retry?.cancel();
          _retry = Timer(Duration(seconds: 2 * failures), update);
        }
      } finally {
        busy = false;
      }
    }

    void watch() {
      if (!current()) return;
      final watcher = ++watchEpoch;
      void lost([Object? error]) {
        if (!current() || watcher != watchEpoch) return;
        watchEpoch++;
        _disarm();
        if (error is GatewayHttpFailure && error.denied) {
          w._accessDenied();
          return;
        }
        // Rejoin only while visible. No timer survives the standby boundary.
        _retry?.cancel();
        _retry = Timer(const Duration(seconds: 15), watch);
      }

      try {
        _subscription = w.io
            .updates([
              {'kind': 'tasks'},
            ])
            .listen(
              (_) => unawaited(update()),
              onDone: lost,
              onError: lost,
              cancelOnError: true,
            );
      } catch (error) {
        lost(error);
      }
    }

    watch();
  }

  bool handoff() {
    final id = _candidate;
    if (id == null && _mode == 'smart') {
      final last = _prepared;
      status = last == null || !last.complete ? '上次任务范围未确认，已暂停' : '上次后台已待机';
    }
    if (id == null ||
        !w.connected ||
        w.preferencesInvalid ||
        w.savingPreferences ||
        w.pickerPaused ||
        !w.api.supportsBackground ||
        w.preferences.background != _mode) {
      return false;
    }
    _cancelWatch();
    final run = _run = _PassiveRun(w, _mode, id, (message) {
      if (_candidate == id) _end(message);
    });
    run._previous = _prepared;
    // Capture targets before disconnect invalidates their online owners.
    final ready = platform.start(w.host, _mode, id);
    handingOff = true;
    try {
      unawaited(w.disconnect(pause: true));
    } finally {
      handingOff = false;
    }
    try {
      final io = w.io;
      if (io is PrivateTransport) {
        io.asBackgroundReader(() => unawaited(run.begin(ready)));
      } else {
        unawaited(run.begin(ready));
      }
    } catch (_) {
      _end('连接已中断，返回时继续同步');
    }
    return true;
  }

  void foreground() {
    if (_run != null) _end(_run!.received ? '上次后台已收到更新' : '上次后台未确认更新');
  }

  void _end(String message) {
    final active = _run != null;
    if (active &&
        w._passiveSave?.isActive == true &&
        w.launchReading is WarmReading) {
      w._savePassive(w.launchReading! as WarmReading, finalPage: true);
    }
    status = message;
    reset();
    if (active) {
      w._closing = w._parkTransport().catchError((Object _) => w.io.close());
    }
  }
}

final class _PassiveRun {
  _PassiveRun(this.w, this.mode, int generation, this.end)
    : api = w.api,
      owner = w.scope,
      root = w.view?.chat,
      binding = w.view?.binding {
    final reader = w.openedSide;
    if (reader != null &&
        reader.current &&
        !reader.invalid &&
        reader.view != null &&
        reader.space.root.binding == binding &&
        w.view?.canListSides == true) {
      side = reader;
    }
    if (w.preferences.alerts &&
        w.alerts != null &&
        api.discoveredTopics.contains('notifications')) {
      final entries = w.visibleEntries;
      alerts = AlertFeed(
        api,
        w.alerts!,
        w.host,
        owner,
        () => entries,
        (_) {},
        timing: w.timing,
        backgroundGeneration: generation,
        reject: _reject,
      );
    }
  }
  final Workbench w;
  final Gateway api;
  final String mode, owner;
  final Chat? root;
  final String? binding;
  final void Function(String) end;
  SideReader? side;
  AlertFeed? alerts;
  StreamSubscription<Set<int>>? _events;
  Timer? _deadline, _retry;
  bool closed = false, received = false, _busy = false;
  final _dirty = <int>{};
  int _attempts = 0;
  final _verified = <bool, String>{};
  bool _pendingFinal = false;
  TaskSnapshot? _previous;
  bool get current =>
      !closed &&
      !w._disposed &&
      w.suspended &&
      w.runtime.hidden &&
      identical(w.api, api) &&
      w.scope == owner;
  void _reject() {
    if (!current) return;
    _removeSide();
    w._accessDenied();
  }

  void close() {
    closed = true;
    _deadline?.cancel();
    _retry?.cancel();
    _events?.cancel();
    alerts?.close();
  }

  Json _spec(Chat chat, {String? parent}) => {
    'kind': 'session',
    ...chat.entry.spec,
    'host': chat.entry.host,
    'id': chat.id,
    'background': true,
    'parent': ?parent,
  };
  late List<Json> specs = <Json>[
    {'kind': 'tasks'},
    if (root != null &&
        w.launchReading is WarmReading &&
        validThread(root!.entry, root!.id) &&
        !root!.entry.wsl)
      _spec(root!),
    if (side != null &&
        root?.entry.wsl == false &&
        w.launchReading is WarmReading)
      _spec(side!.thread.chat, parent: side!.thread.parent.id),
    if (alerts != null) {'kind': 'notifications'},
  ];

  Future<void> begin(Future<bool> ready) async {
    try {
      final granted = await ready.timeout(const Duration(seconds: 4));
      if (!current) return;
      if (!granted) {
        end('系统限制，已暂停');
        return;
      }
      _watch();
    } catch (_) {
      if (current) end('系统限制，已暂停');
    }
  }

  void _watch() {
    if (!current) return;
    if (_events != null) return;
    final transport = api.io;
    final stream = transport is FrameTransport
        ? (transport as FrameTransport).observedUpdates(specs, () {})
        : transport.updates(specs).map((_) => specs.asMap().keys.toSet());
    _events = stream.listen(
      _changed,
      onError: _failure,
      onDone: () => _failure(null),
      cancelOnError: true,
    );
  }

  void _failure(Object? error) {
    if (!current) return;
    if (error is GatewayIdentityRejected &&
        error.reason == AuthFailure.version) {
      end(error.message);
      return;
    }
    if (error is GatewayIdentityRejected ||
        error is GatewayHttpFailure && error.denied) {
      _reject();
      return;
    }
    if (_retry?.isActive == true) return;
    _events?.cancel();
    _events = null;
    _dirty.clear();
    if (_deadline != null || ++_attempts > 2) {
      end('连接中断，返回时补齐');
      return;
    }
    _retry = Timer(Duration(seconds: _attempts * 2), () {
      if (!current) return;
      try {
        _watch();
      } catch (error) {
        _failure(error);
      }
    });
  }

  void _changed(Set<int> changed) {
    if (!current || changed.isEmpty) return;
    _dirty.addAll(changed);
    if (!_busy) unawaited(_drain());
  }

  Future<void> _drain() async {
    _busy = true;
    try {
      while (current && _dirty.isNotEmpty) {
        final batch = {..._dirty};
        _dirty.clear();
        await _sync(batch);
        _attempts = 0;
      }
    } catch (error) {
      _failure(error);
    } finally {
      _busy = false;
    }
  }

  Future<TaskSnapshot> _tasks() async {
    final next = TaskSnapshot.parse(await api.io.request('/api/mobile/tasks'));
    final previous = _previous;
    if (!current ||
        previous != null &&
            (next.stream != previous.stream ||
                next.revision < previous.revision)) {
      if (current) end('任务来源已变化，返回时重新核验');
      throw StateError('任务来源已变化');
    }
    return _previous = next;
  }

  Future<void> _sync(Set<int> batch) async {
    final enabled = await api.authenticate();
    if (!current) return;
    if (root != null && !enabled.contains(root!.entry.id)) {
      _reject();
      return;
    }
    if (!api.supportsBackground) {
      end('网关未提供完整任务状态');
      return;
    }
    final state = batch.contains(0) || _previous == null
        ? await _tasks()
        : _previous!;
    if (!current) return;
    final decision = state.decide(mode, granted: true);
    final unknown = decision == BackgroundDecision.restricted;
    final finishing = decision != BackgroundDecision.observe;
    if (!finishing) {
      _deadline?.cancel();
      _deadline = null;
    }
    if (finishing) {
      // Deadline is a ceiling, never a sleep. An absent final revision is
      // explicitly left to foreground reconciliation.
      _deadline ??= Timer(const Duration(seconds: 6), () {
        if (current) end('收尾未完成，返回时补齐');
      });
    }
    final notify = alerts;
    if (notify != null && (finishing || batch.contains(specs.length - 1))) {
      await notify.refresh();
      if (!current) return;
    }
    final verify = decision == BackgroundDecision.finish || unknown;
    _pendingFinal = false;
    var complete = root == null || specs.any((s) => s['kind'] == 'session');
    if (decision != BackgroundDecision.standby) {
      for (final (index, spec) in specs.indexed) {
        if (spec['kind'] != 'session' || !verify && !batch.contains(index)) {
          continue;
        }
        if (!await _receive(spec.containsKey('parent'), verify)) {
          complete = false;
        }
        if (!current) return;
      }
    }
    if (side == null && specs.any((s) => s.containsKey('parent'))) {
      // Indexes are private to a subscription. A revoked child must leave
      // the observer set, including when the main conversation stays active.
      final previous = _events;
      _events = null;
      // cancel() detaches the consumer synchronously. Socket cleanup may
      // complete much later and must not stall the remaining task observer.
      unawaited(previous?.cancel().catchError((Object _) {}));
      _dirty.clear();
      specs = specs.where((s) => !s.containsKey('parent')).toList();
      _watch();
      return;
    }
    if (!finishing) return;
    final confirmed = await _tasks();
    if (!current) return;
    if (confirmed.revision != state.revision ||
        confirmed.running != 0 ||
        confirmed.complete != state.complete ||
        confirmed.waiting != state.waiting ||
        _dirty.contains(0)) {
      if (confirmed.running > 0) {
        _deadline?.cancel();
        _deadline = null;
      }
      _dirty.addAll(specs.asMap().keys);
      return;
    }
    // A completion may lead the final history update. Keep the existing
    // subscription until another edge or the single deadline, without polling.
    if (_pendingFinal || _dirty.isNotEmpty) return;
    end(
      unknown
          ? '任务范围未确认，已暂停'
          : complete
          ? '上次后台任务已待机'
          : '最后更新待前台补齐',
    );
  }

  Future<bool> _receive(bool child, bool verify) async {
    final local = w.launchReading;
    final reader = child ? side : null;
    if (child && (reader == null || reader.closed || reader.invalid)) {
      return true;
    }
    final chat = reader?.thread.chat ?? root;
    if (local is! WarmReading ||
        local.scope != owner ||
        local.binding != binding ||
        chat == null ||
        child && !identical(w.openedSide, reader)) {
      return false;
    }
    final params =
        'background=1${reader == null ? '' : '&parent=${encode(reader.thread.parent.id)}'}';
    try {
      Future<String> watch() async {
        final data = await api.io.request(
          '${chat.route('sync')}&mode=watch&$params',
        );
        if (data['readable'] == false) throw ReadingRevoked();
        return data['pendingFinal'] == true ||
                data['pending'] == true ||
                data['reset'] == true ||
                data['scanReset'] == true
            ? ''
            : str(data['version']);
      }

      final known = _verified[child];
      if (verify && known != null && await watch() == known) return current;
      if (!current) return false;
      _verified.remove(child);
      final wire = await api.page(
        chat,
        'mode=recent&limit=50&$params',
        current: () =>
            current &&
            w.launchReading == local &&
            (reader == null ||
                !reader.invalid && identical(w.openedSide, reader)),
      );
      if (!current ||
          w.launchReading != local ||
          wire['pending'] == true ||
          wire['reset'] == true) {
        return false;
      }
      final meta = obj(wire[chat.entry.deep ? 'session' : 'meta']);
      if (meta['id'] != chat.id ||
          !chat.entry.deep &&
              meta['host'] != null &&
              meta['host'] != chat.entry.host) {
        throw ReadingRevoked();
      }
      final page = Snapshot(chat, wire);
      checkReading(page, null);
      if (page.meta['loadingHistory'] == true) return false;
      if (page.binding != (reader?.binding ?? binding) ||
          page.meta['available'] == false ||
          page.meta['archived'] == true ||
          page.meta['id'] != chat.id) {
        throw ReadingRevoked();
      }
      if (reader != null) {
        try {
          SideView(reader.thread, page);
        } on StateError {
          throw ReadingRevoked();
        }
      } else if (page.meta['attachedParent'] != null ||
          page.meta['sideChat'] == true ||
          page.meta['temporary'] == true ||
          page.meta['orphanedSideChat'] == true) {
        throw ReadingRevoked();
      }
      final data = TimelineWindow.page(wire);
      if (data.isEmpty ||
          data.length > 100 ||
          wire['hasNewer'] == true ||
          wire['gaps'] == true) {
        return false;
      }
      var full = true;
      // Only finish the current public answer. Never fetch media or a tool
      // payload in background. Existing complete text stays mounted meanwhile.
      final last = data.lastIndexWhere(LaunchReading.publicRow);
      if (last >= 0 && data[last]['truncated'] == true) {
        full = false;
        if (!page.active && wire['pendingFinal'] != true) {
          final item = data[last];
          final text = StringBuffer();
          int? length;
          var offset = 0;
          while (current && offset < 524288) {
            final part = await readBodyPage(
              api,
              page,
              item,
              offset,
              length,
              background: true,
              backgroundParent: reader?.thread.parent.id,
            );
            if (!current) return false;
            length = part['bodyLength'];
            if (length! > 524288) break;
            text.write(part['text']);
            if (part['next'] == null) {
              if (!text.toString().startsWith(str(item['text']))) break;
              data[last] = {
                ...item,
                'text': text.toString(),
                'truncated': false,
              }..remove('textRef');
              full = true;
              break;
            }
            offset = part['next'];
          }
        }
      }
      if (!current ||
          w.launchReading != local ||
          child &&
              (reader != side ||
                  reader!.closed ||
                  reader.invalid ||
                  !identical(w.openedSide, reader))) {
        return false;
      }
      final old =
          reader?.session.timeline ??
          TimelineWindow(local.mountedRows ?? local.rows, local.mountedGaps);
      final anchor = reader == null
          ? (local.moved ? local.currentMark : local.mark)?.key
          : reader.session.protectedKey;
      var next = _displayPage(
        old,
        data,
        reader?.pausedRows,
        anchor,
        generating:
            reader == null && (page.active || wire['pendingFinal'] == true),
      );
      if (next == null) return false;
      if (reader == null) {
        if (full && wire['noPendingRequests'] == true && next.gaps.isEmpty) {
          next = _foldCompleted(page, data, next, local, anchor);
        }
        if (!page.canListSides && side != null) _removeSide();
        local.retained = RecentDelta.retain(page, LaunchReading.publicRow);
        final changed =
            !samePayload(old.items, next.items) ||
            !setEquals(old.gaps, next.gaps);
        if (changed) {
          final prior = {for (final row in old.items) row['key']: row};
          for (final row in next.items) {
            if (!samePayload(prior[row['key']], row)) {
              local.resized.add(str(row['key']));
            }
          }
          local.newTail =
              local.newTail ||
              old.items.lastOrNull?['key'] != next.items.lastOrNull?['key'] ||
              old.items.lastOrNull?['text'] != next.items.lastOrNull?['text'];
          local.resized.retainAll(
            next.items.map((row) => str(row['key'])).toSet(),
          );
          local.mountedRows = next.items;
          local.mountedGaps = next.gaps;
          local.revision++;
        }
        if (changed || !page.active && w._passiveSave?.isActive == true) {
          w._savePassive(
            local,
            finalPage: !page.active && wire['pendingFinal'] != true,
          );
        }
      } else {
        reader.session.timeline = next;
        reader.pausedRows
          ..clear()
          ..addEntries(
            next.items
                .where(LaunchReading.publicRow)
                .map((row) => MapEntry(str(row['key']), row)),
          );
      }
      received = true;
      final version = str(wire['sourceVersion']);
      if (wire['pendingFinal'] == true || page.active) {
        _pendingFinal = verify;
        return false;
      }
      if (version.isEmpty ||
          !full ||
          next.gaps.isNotEmpty ||
          last < 0 ||
          data[last]['text'] is! String ||
          data[last]['textRef'] != null) {
        return false;
      }
      _verified[child] = version;
      if (!verify) return true;
      if (await watch() == version) return current;
      _pendingFinal = true;
      return false;
    } catch (failure) {
      if (!current) return false;
      if (failure is GatewayHttpFailure &&
          failure.status == 409 &&
          !failure.denied) {
        _verified.remove(child);
        return false;
      }
      if (failure is ReadingRevoked ||
          failure is GatewayHttpFailure &&
              (failure.denied || const [404, 410].contains(failure.status))) {
        if (failure is GatewayHttpFailure &&
            failure.denied &&
            !failure.sessionDenied) {
          _reject();
        } else if (reader != null) {
          _removeSide();
        } else {
          _removeSide();
          w._forgetScreen(w.host);
          w._resume = null;
          w.accessRevision++;
          end('会话权限已变化，返回时重新核验');
        }
        return false;
      }
      rethrow;
    }
  }

  void _removeSide() {
    final reader = side;
    if (reader == null) return;
    _verified.remove(true);
    reader.invalid = true;
    reader.pausedRows.clear();
    reader.messages = const [];
    side = null;
  }

  // Use the verified page for the same turn rules as the foreground. Only
  // remove rows from the sanitized display and save its disclosure label.
  TimelineWindow _foldCompleted(
    Snapshot page,
    List<Json> data,
    TimelineWindow display,
    WarmReading local,
    String? anchor,
  ) {
    final choices = TurnChoices()..restore(page.binding, local.open);
    final layout = choices.project(page, data, collectAnswers(data));
    final last = data.last['turnId'];
    final entry = layout.headers.entries
        .where((e) => e.key['turnId'] == last)
        .singleOrNull;
    if (entry == null || entry.value.open || entry.value.count == 0) {
      return display;
    }
    final key = entry.key['key'];
    bool hidden(String? id) => identical(layout.hiddenBy[id], entry.key);
    if (hidden(anchor) ||
        !display.items.any((r) => r['key'] == key && r['slot'] != true)) {
      return display;
    }
    return TimelineWindow([
      for (final row in display.items)
        if (row['key'] == key)
          {...row, 'summary': entry.value.summary}
        else if (!hidden(str(row['key'])))
          row,
    ]);
  }

  // Filter before merging. Keep the last mounted copy of a partial body and
  // opaque process slots. No newly received online actions or grants survive.
  TimelineWindow? _displayPage(
    TimelineWindow old,
    List<Json> fresh,
    Map<String, Json>? slots,
    String? anchor, {
    required bool generating,
  }) {
    final previous = {
      for (final r in old.items)
        r['key']:
            slots?[r['key']] ??
            (slots == null
                ? r
                : {
                    'key': r['key'],
                    'role': r['role'],
                    'version': r['version'],
                    if (r['turnId'] != null) 'turnId': r['turnId'],
                    if (!LaunchReading.publicRow(r)) 'slot': true,
                    if (LaunchReading.publicRow(r)) 'text': str(r['text']),
                  }),
    };
    final safe = <Json>[];
    for (final row in fresh) {
      final prior = previous[row['key']];
      if (prior != null &&
          (prior['role'] != row['role'] ||
              prior['turnId'] != null && prior['turnId'] != row['turnId'])) {
        return null;
      }
      if (LaunchReading.publicRow(row) &&
          row['role'] == 'assistant' &&
          row['truncated'] == true &&
          row['text'] is String &&
          str(row['text']).isNotEmpty &&
          row['textRef'] == null &&
          prior?['slot'] != true &&
          (prior == null || str(row['text']).startsWith(str(prior['text'])))) {
        safe.add({
          'key': row['key'],
          'version': str(row['version']),
          'role': 'assistant',
          'text': row['text'],
          'partial': true,
          if (row['turnId'] is String) 'turnId': row['turnId'],
        });
        continue;
      }
      if (!LaunchReading.publicRow(row) ||
          row['text'] is! String ||
          row['truncated'] == true ||
          row['textRef'] != null) {
        if (prior != null) safe.add(prior);
        continue;
      }
      if (prior?['slot'] == true) return null;
      final partial =
          generating &&
          identical(row, fresh.last) &&
          row['role'] == 'assistant';
      if (prior != null &&
          prior['version'] == row['version'] &&
          prior['text'] == row['text'] &&
          (prior['partial'] == true) == partial) {
        safe.add(prior);
        continue;
      }
      safe.add({
        for (final k in const [
          'key',
          'version',
          'role',
          'turnId',
          'kind',
          'text',
          'timestamp',
          'order',
          'phase',
        ])
          if (row[k] is String || row[k] is num) k: row[k],
        if (partial) 'partial': true,
        if (prior?['expanded'] == true) 'expanded': true,
      });
    }
    if (safe.isEmpty) return null;
    // The background endpoint exposes a mixed index. Its process summaries
    // cannot prove that an already visible public commentary was deleted.
    // Keep only the mounted text beside its matching same-turn public anchor
    // until a new foreground prose index establishes the authoritative order.
    if (fresh.any(isProcess)) {
      final visible = {for (final row in safe) row['key']: row};
      // On the separate-prose page each public paragraph splits the tool
      // group. A passive mixed cursor covers all those paragraphs and steps.
      // Keep only already measured, inert slots at the same verified boundary.
      final covered = <String, int>{};
      if (slots == null) {
        for (int i = 1; i < fresh.length; i++) {
          final group = fresh[i], left = fresh[i - 1];
          final key = str(left['key']), prior = previous[key];
          if (isProcess(group) &&
              group['processCursor'] == group['key'] &&
              group['processCount'] is int &&
              group['turnId'] == left['turnId'] &&
              prior != null &&
              identical(prior, visible[key]) &&
              prior['slot'] != true &&
              str(prior['version']).isNotEmpty &&
              left['version'] == prior['version']) {
            covered[key] = group['processCount'];
          }
        }
      }
      final after = <String, List<Json>>{};
      Json? matched;
      for (final prior in previous.values) {
        final key = str(prior['key']);
        if (old.gaps.contains(key)) matched = null;
        if (visible.containsKey(key)) {
          matched = visible[key];
        } else if (matched != null &&
            str(prior['turnId']).isNotEmpty &&
            prior['turnId'] == matched['turnId']) {
          final boundary = str(matched['key']);
          final paragraph =
              prior['phase'] == 'commentary' &&
              prior['role'] == 'assistant' &&
              prior['slot'] != true;
          final slot =
              covered.containsKey(boundary) &&
              prior['slot'] == true &&
              prior['processCount'] is int &&
              prior['comments'] == null &&
              prior['text'] == '' &&
              str(prior['version']).isNotEmpty;
          if (paragraph || slot) (after[boundary] ??= []).add(prior);
        }
      }
      if (after.isNotEmpty) {
        for (int i = safe.length - 1; i >= 0; i--) {
          final key = safe[i]['key'];
          final held = after[key];
          if (held == null) continue;
          // A shorter group may have lost steps. Fall back to public text.
          if (covered[key] case final int count) {
            var remaining = count;
            for (final row in held) {
              remaining -= row['slot'] == true ? row['processCount'] as int : 1;
              if (remaining < 0) break;
            }
            if (remaining < 0) held.removeWhere((row) => row['slot'] == true);
          }
          safe.insertAll(i + 1, held);
        }
      }
    }
    final base = slots == null
        ? old
        : TimelineWindow(previous.values.toList(), old.gaps);
    final pivot = previous.containsKey(anchor)
        ? anchor
        : str(old.items.firstOrNull?['key']);
    // A passive page cannot prove deletion of a mounted history segment.
    return base.recent(safe, more: true, anchor: pivot).window.bounded(pivot);
  }
}
