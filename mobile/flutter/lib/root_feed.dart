part of 'workbench.dart';

/// One authenticated update connection per selected entry. A signal can only
/// request a normal read. It never carries messages or command results.
class _RootFeed {
  _RootFeed(this.w, this.ticket, this.entry, this.chat, this.mark);
  final Workbench w;
  final int ticket;
  final Entry entry;
  final Chat? chat;
  final void Function(Stage)? mark;
  Timer? _poll, _retry, _merge, _directoryTimer, _cooldown;
  bool _listing = false, _listAgain = false;
  StreamSubscription<void>? _stream;
  Set<String> _topics = const {};
  int _version = 0, _attempts = 0, _interval = 0;
  bool _checking = false, _coversAll = false, _session = false;
  bool get current =>
      identical(this, w._rootFeed) &&
      w.connected &&
      !w.pickerPaused &&
      !w.suspended &&
      w.generation == ticket &&
      entry == w.entry &&
      w.selected?.key == chat?.key;
  bool get streaming => _coversAll && _stream != null;

  void _cancel() {
    _version++;
    _stream?.cancel();
    _stream = null;
    _merge?.cancel();
    _cooldown?.cancel();
    _directoryTimer?.cancel();
    _listAgain = false;
    _retry?.cancel();
  }

  void close() {
    _cancel();
    _poll?.cancel();
  }

  void syncInterval() {
    if (!current) return;
    final seconds = streaming
        ? 20
        : w.view?.active == true
        ? 2
        : 10;
    if (_interval == seconds && _poll?.isActive == true) return;
    _interval = seconds;
    _poll?.cancel();
    _poll = Timer.periodic(Duration(seconds: seconds), (_) {
      if (!current || _checking || _retry?.isActive == true) return;
      unawaited(recheck());
    });
  }

  void start(Set<String> topics) {
    if (!current) return;
    _cancel();
    _topics = topics;
    final version = _version;
    final target = chat;
    final session =
        target != null &&
        topics.contains('session') &&
        validThread(entry, target.id) &&
        w.view?.chat.key == target.key &&
        w.view?.meta['temporary'] != true &&
        w.view?.meta['attachedParent'] == null;
    final specs = <Json>[
      if (topics.contains('list')) {'kind': 'list', ...entry.spec},
      if (session)
        {'kind': 'session', ...entry.spec, 'host': entry.host, 'id': target.id},
    ];
    _session = session;
    _coversAll = topics.contains('list') && (target == null || session);
    if (specs.isEmpty || _attempts > 1) {
      syncInterval();
      return;
    }
    bool valid() => current && version == _version;
    int frames = 0;
    void observed() {
      if (!valid()) return;
      mark?.call(Stage.firstEvent);
      if (++frames > 1) _attempts = 0;
    }

    void ended([Object? reason]) {
      if (!valid()) return;
      if (reason is GatewayHttpFailure && reason.denied) {
        w._accessDenied();
        return;
      }
      _cancel();
      final permanent =
          reason is GatewayHttpFailure &&
          const [400, 404, 405, 410, 422, 429, 501].contains(reason.status);
      _attempts = permanent ? 2 : _attempts + 1;
      syncInterval();
      if (_attempts == 1) {
        _retry = Timer(const Duration(milliseconds: 250), () => recheck());
      }
    }

    mark?.call(Stage.subscribed);
    try {
      final source = w.io;
      final changes = source is FrameTransport
          ? (source as FrameTransport).observedUpdates(specs, observed)
          : source.updates(specs);
      _stream = changes.listen(
        (_) {
          if (!valid()) return;
          if (source is! FrameTransport) observed();
          if (_merge?.isActive == true) return;
          // Respond quickly after a quiet spell without increasing sustained
          // traffic. Signals during a read still share one trailing refresh.
          const interval = Duration(milliseconds: 140);
          final fast =
              session &&
              w.view?.active == true &&
              _cooldown?.isActive != true &&
              w.refreshing != ticket;
          _merge = Timer(
            fast ? const Duration(milliseconds: 32) : interval,
            () {
              if (!valid()) return;
              if (session) _cooldown = Timer(interval, () {});
              if (chat == null) {
                unawaited(w.refresh());
                return;
              }
              unawaited(w.refresh(directory: false));
              _scheduleDirectory();
            },
          );
        },
        onError: ended,
        onDone: ended,
        cancelOnError: true,
      );
    } catch (error) {
      ended(error);
    }
    syncInterval();
  }

  // Session signals can arrive many times per second. Keep a single list
  // read in flight, with one trailing refresh. Reconnect still checks both
  // membership and identity synchronously before resubscribing.
  void _scheduleDirectory() {
    if (!current) return;
    if (_listing) {
      _listAgain = true;
      return;
    }
    if (_directoryTimer?.isActive == true) return;
    final version = _version, epoch = w._displayEpoch;
    bool valid() => current && version == _version && epoch == w._displayEpoch;
    _directoryTimer = Timer(const Duration(milliseconds: 450), () async {
      if (!valid()) return;
      _listing = true;
      try {
        await w._checkDirectory(entry, chat, valid, publish: true);
      } catch (e) {
        if (valid() && e is GatewayHttpFailure && e.denied) w._accessDenied();
      } finally {
        _listing = false;
        if (_listAgain) {
          _listAgain = false;
          _scheduleDirectory();
        }
      }
    });
  }

  /// A retry must verify identity, membership and the original binding.
  /// A stale callback must not disconnect a new owner of the same chat.
  Future<void> recheck({bool manual = false}) async {
    if (!current || _checking || w._attaching == ticket) return;
    _checking = true;
    _retry?.cancel();
    if (manual) _attempts = 0;
    try {
      Set<String> topics = const {};
      final enabled = await w.api.authenticate(
        updateSupport: (value) => topics = value,
      );
      if (!current) return;
      if (!enabled.contains(entry.id)) {
        w._accessDenied();
        return;
      }
      if (w.refreshing == ticket) {
        w.dirty = true;
        w._directoryDirty = true;
        return;
      }
      await w.refresh();
      if (!current ||
          w.error.startsWith('更新失败') ||
          chat != null && w.view == null) {
        return;
      }
      if (_stream == null ||
          !setEquals(topics, _topics) ||
          chat != null && topics.contains('session') && !_session) {
        start(topics);
      }
    } on GatewayIdentityRejected {
      if (current) w._accessDenied();
    } catch (error) {
      if (!current) return;
      if (error is GatewayHttpFailure && error.denied) {
        w._accessDenied();
      } else {
        w._readInterrupted();
      }
    } finally {
      _checking = false;
      syncInterval();
    }
  }
}
