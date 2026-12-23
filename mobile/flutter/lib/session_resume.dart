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

extension SessionResume on Workbench {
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
  ) async {
    final local = launchReading;
    final held = local is WarmReading && local.binding == binding && useDelta
        ? local.retained
        : const <String, Json>{};
    final anchor =
        (local?.moved == true ? local?.currentMark : local?.mark)?.key ?? '';
    final request = <String, dynamic>{
      'entry': target.entry.id,
      'host': target.entry.host,
      'id': target.id,
      'gatewayId': api.gatewayId,
      'identity': jsonDecode(api.identity)[1],
      'binding': sha256.convert(utf8.encode(binding)).toString(),
      'known': [for (final r in held.values) "${r['key']}:${r['version']}"],
      'anchor': anchor.length <= 128 ? anchor : '',
      'limit': 50,
      if (api.supportsContinuity && target.entry.id == 'codex') 'continuity': 1,
    };
    final epoch = generation;
    bool current() =>
        ticket == connection &&
        epoch == generation &&
        !_disposed &&
        !suspended &&
        _resume?.binding == binding;
    Future<Json> read() async {
      final result = await io.request('/api/session/resume', request);
      if (!current()) throw StateError('恢复已取消');
      if (result['entry'] != target.entry.id ||
          result['host'] != target.entry.host ||
          !const ['ready', 'preparing', 'missing'].contains(result['status'])) {
        throw ReadingRevoked();
      }
      return result;
    }

    mark(Stage.resumeRead);
    var result = await _whenReady(
      target,
      await read(),
      (r) => r['status'] != 'preparing' || r['reason'] == 'reload',
      read,
      current,
    );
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
      final page = await api.page(member, 'mode=recent&limit=50');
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
      final full = await api.page(chat, 'mode=recent&limit=50');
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
      return merged;
    }
    if (held.isEmpty || !current()) throw ReadingRevoked();
    timing.network.recordResume(held.length, 0);
    mark(Stage.deltaRepair);
    final full = await api.page(chat, 'mode=recent&limit=50');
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

  Future<void> requestDirectory({bool forAlert = false}) async {
    final chat = selected;
    if (!connected || !forAlert && !_targeted || suspended || pickerPaused) {
      return;
    }
    final active = _discovering;
    if (active != null) return active;
    final task = _completeSidebar(api, generation, entry, chat);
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
      _sidebarChanged();
      if (current() && _rails.isNotEmpty && chat != null) {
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
