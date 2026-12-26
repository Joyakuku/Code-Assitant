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
  Timer? _backoff, _stable;
  // Exhausted fast retries leave only one slow opportunity per cooldown.
  static const _delays = [12, 12, 24, 48, 90];
  bool _blocked = false;
  bool _listing = false, _listAgain = false;
  StreamSubscription<void>? _stream;
  Set<String> _topics = const {};
  int _version = 0, _attempts = 0, _interval = 0;
  bool _checking = false, _coversAll = false, _session = false;
  bool _pendingCheck = false;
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
    _pendingCheck = false;
    _stream?.cancel();
    _stream = null;
    _merge?.cancel();
    _cooldown?.cancel();
    _directoryTimer?.cancel();
    _listAgain = false;
    _retry?.cancel();
    _stable?.cancel();
    _backoff?.cancel();
  }

  void close() {
    _cancel();
    _poll?.cancel();
  }

  // A failed read can leave a healthy subscription on its 20-second poll.
  // Spend one quick verification per interruption, never per incoming frame.
  void retryRead(Object failure) {
    if (!current ||
        _stream == null ||
        _blocked ||
        _backoff?.isActive == true ||
        _retry?.isActive == true ||
        failure is HistoryScanStopped ||
        !transientReadFailure(failure) ||
        failure is GatewayHttpFailure &&
            const [429, 501].contains(failure.status)) {
      return;
    }
    _scheduleCheck();
  }

  void _scheduleCheck() {
    _retry = Timer(const Duration(milliseconds: 250), () {
      if (!w.onlineActionsPaused) {
        unawaited(recheck());
        return;
      }
      _pendingCheck = true;
      verifyPending();
    });
  }

  // If the first opportunity races with an older auth, a page read or a
  // temporarily unfocused Activity, consume it once the reader is available.
  bool verifyPending() {
    if (!_pendingCheck ||
        _checking ||
        !current ||
        w.refreshing == ticket ||
        !WidgetsBindingState.foreground ||
        w._attaching == ticket) {
      return false;
    }
    _pendingCheck = false;
    if (!w.onlineActionsPaused) return false;
    unawaited(recheck());
    return true;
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
    final checkpoint = w.view?.wire['continuity'];
    // Entry.listing always requests scope=host. Opening the sidebar changes
    // how many local rows we read, not the origin or the live subscription.
    final directory = entry.id == 'codex' && topics.contains('local-list')
        ? 'local-list'
        : 'list';
    final specs = <Json>[
      if (topics.contains(directory)) {'kind': directory, ...entry.spec},
      if (session)
        {
          'kind': 'session',
          ...entry.spec,
          'host': entry.host,
          'id': target.id,
          if (entry.id == 'codex' &&
              w.api.supportsContinuity &&
              checkpoint is String &&
              RegExp(r'^[a-f0-9]{32}$').hasMatch(checkpoint))
            'continuity': checkpoint,
        },
    ];
    _session = session;
    _coversAll = topics.contains(directory) && (target == null || session);
    if (specs.isEmpty || _blocked) {
      syncInterval();
      return;
    }
    bool valid() => current && version == _version;
    int frames = 0;
    void observed() {
      if (!valid()) return;
      mark?.call(Stage.firstEvent);
      // A valid initial burst does not prove that a flapping stream recovered.
      if (++frames == 2 && _attempts != 0) {
        _stable = Timer(const Duration(seconds: 20), () {
          if (valid()) _attempts = 0;
        });
      }
    }

    void ended([Object? reason]) {
      if (!valid()) return;
      if (reason is GatewayHttpFailure && reason.sessionDenied && session) {
        w._withdrawSession();
        return;
      }
      if (reason is GatewayIdentityRejected ||
          reason is GatewayHttpFailure && reason.denied) {
        w._accessDenied();
        return;
      }
      _cancel();
      syncInterval();
      final http = reason is GatewayHttpFailure ? reason : null;
      final permanent =
          http != null && (!transientReadFailure(http) || http.status == 501);
      if (!permanent && chat != null && w.view != null) {
        w._pauseOnlineActions();
        if (reason is PrivateRouteChanged) w._routeRecovery.signal();
        if (!current) return;
      }
      if (_attempts < _delays.length) _attempts++;
      if (permanent) {
        _blocked = true;
      } else if (http?.status != 429 &&
          (_attempts == 1 || _attempts == 2 && frames >= 2)) {
        _scheduleCheck();
      } else {
        // Capacity and repeated EOFs must not trigger more HTTP traffic.
        // Let the next successful ordinary poll redial after this interval.
        final delay = _delays[_attempts - 1] * 1000;
        final jitter = identityHashCode(this) % 1500;
        _backoff = Timer(Duration(milliseconds: delay + jitter), () {
          _backoff = null;
        });
      }
    }

    // One failed source does not mean the HTTPS stream is gone. Recheck
    // its scope once per outage, leaving other subscriptions and heartbeats
    // alone. A real changed edge, not a heartbeat, re-arms that index.
    final unavailableSources = <int>{};
    void unavailable(Set<int> indexes) {
      if (!valid()) return;
      final failed = indexes.where(unavailableSources.add).toList();
      if (failed.isEmpty) return;
      if (failed.any((i) => specs[i]['kind'] == 'session')) {
        w._pauseOnlineActions();
        if (!valid()) return;
        if (_retry?.isActive != true && _backoff?.isActive != true) {
          _scheduleCheck();
        }
      } else if (chat == null) {
        if (_retry?.isActive != true) _scheduleCheck();
      } else {
        _scheduleDirectory();
      }
    }

    mark?.call(Stage.subscribed);
    try {
      final source = w.io;
      final indexed = source is FrameTransport;
      final changes = indexed
          ? (source as FrameTransport).observedUpdates(
              specs,
              observed,
              unavailable: unavailable,
            )
          : source.updates(specs).map((_) => specs.asMap().keys.toSet());
      _stream = changes.listen(
        (indexes) {
          if (!valid()) return;
          if (!indexed) observed();
          unavailableSources.removeAll(indexes);
          if (indexed && chat != null) {
            // Queue the list independently, even during a session burst.
            final kinds = indexes.map((i) => specs[i]['kind']);
            if (kinds.contains(directory)) _scheduleDirectory();
            if (!kinds.contains('session') ||
                w.onlineActionsPaused && _retry?.isActive == true) {
              return;
            }
          }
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
              if (!indexed) _scheduleDirectory();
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
        if (!valid()) return;
        if (e is PrivateRouteChanged) {
          w._readInterrupted(e);
        } else if (e is GatewayHttpFailure && e.sessionDenied && chat != null) {
          w._withdrawSession();
        } else if (e is GatewayHttpFailure && e.denied) {
          w._accessDenied();
        }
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
    final version = _version;
    _retry?.cancel();
    if (manual) {
      _attempts = 0;
      _blocked = false;
      _backoff?.cancel();
    }
    try {
      final writeEpoch = w._writeEpoch;
      Set<String> topics = const {};
      final enabled = await w.api.authenticate(
        updateSupport: (value) => topics = value,
        passive: true,
      );
      if (!current) return;
      if (!enabled.contains(entry.id)) {
        w._accessDenied();
        return;
      }
      if (version != _version) return;
      if (w.refreshing == ticket) {
        // A plain trailing refresh cannot lift a write pause. Wait for the
        // current read to finish, then verify the original target in full.
        if (w.onlineActionsPaused) {
          _pendingCheck = true;
          return;
        }
        w.dirty = true;
        w._directoryDirty = true;
        return;
      }
      // A heartbeat is not proof that the original reader can write. Only a
      // fresh auth + directory + page check after the last loss can unpause.
      var verified = false;
      await w.refresh(verified: () => verified = true);
      if (!current ||
          version != _version ||
          w.error.startsWith('更新失败') ||
          chat != null && w.view == null) {
        return;
      }
      if (verified && writeEpoch == w._writeEpoch) {
        final resuming = w.onlineActionsPaused;
        w._resumeOnlineActions(notify: true);
        if (!current) return;
        if (resuming) w._background?.focusReturned();
      }
      if (_blocked || _backoff?.isActive == true) return;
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
        w._readInterrupted(error);
      }
    } finally {
      _checking = false;
      verifyPending();
      syncInterval();
    }
  }
}
