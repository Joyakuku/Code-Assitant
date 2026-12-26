part of 'workbench.dart';

extension QueueActions on Workbench {
  bool get readyDraft =>
      !outbox.occupied &&
      !projectBusy &&
      !busy &&
      pending.isEmpty &&
      quotes.fits(draft) &&
      (draft.trim().isNotEmpty ||
          quotes.items.isNotEmpty ||
          files.isNotEmpty) &&
      view != null &&
      attachmentsReady(view!, files);
  bool get canCheckMessage =>
      (view?.deep != true || pending.startsWith('send:')) &&
      pendingAction == PendingAction.send;

  Future<MessageQueue> loadQueue(
    Snapshot snapshot,
    int ticket, {
    String receipt = "",
    bool Function()? observing,
  }) async {
    if (!snapshot.rootWriter) throw QueueTargetChanged();
    final Snapshot fresh;
    try {
      fresh = await verifyTarget(snapshot, ticket);
    } on StateError {
      throw QueueTargetChanged();
    }
    if (!fresh.rootWriter) throw QueueTargetChanged();
    if (observing?.call() == false) {
      throw StateError('目标已变化');
    }
    final path = fresh.chat.route('message-management');
    final response = await io.request(
      receipt.isEmpty ? path : '$path&id=${encode(receipt)}',
    );
    if (ticket != generation ||
        view?.binding != snapshot.binding ||
        view?.rootWriter != true ||
        observing?.call() == false) {
      throw StateError('队列已变化');
    }
    return MessageQueue(fresh, response);
  }

  Future<void> changeQueue(
    Snapshot s,
    int ticket,
    MessageQueue previous,
    QueueItem item,
    String op, {
    String? text,
    String? editId,
  }) => projectMutation(() async {
    if (!recovery.compose) throw StateError('在线聊天操作已关闭');
    final body = previous.change(op, item, text: text, editId: editId);
    final page = await loadQueue(s, ticket);
    if (page.fingerprint != previous.fingerprint) throw StateError('队列已变化，请刷新');
    final key = draftKey, marker = 'change:${uuid.v4()}';
    await io.save('pending:$key', marker);
    if (!projectWriteCurrent ||
        ticket != generation ||
        view?.binding != s.binding ||
        view?.rootWriter != true) {
      if (await io.read('pending:$key') == marker) {
        await io.save('pending:$key', null);
      }
      throw StateError('会话已变化');
    }
    try {
      final result = await io.request(s.chat.route('message-management'), body);
      if (!projectWriteCurrent) throw StateError('队列操作待核对');
      final next = MessageQueue(s, result);
      if (!previous.confirms(next, body)) throw StateError('结果待核对');
      await io.save('pending:$key', null);
    } catch (_) {
      if (ticket == generation) pending = marker;
      throw StateError('队列操作待核对，请刷新后检查。不会重发');
    }
  });

  // Queue inspection is separate from the composer action, which may clear
  // a delivered draft. Only an explicitly confirmed second read can unlock.
  Future<String> reviewLocalMessage(
    Snapshot shown,
    int ticket,
    String marker,
    bool Function() visible, {
    String? ignoreStatus,
  }) async {
    final key = draftKey;
    void guard() {
      if (!visible() ||
          !connected ||
          suspended ||
          pickerPaused ||
          !canCheckMessage ||
          pending != marker ||
          ticket != generation ||
          draftKey != key ||
          view?.binding != shown.binding ||
          view?.rootWriter != true) {
        throw StateError('发送记录或会话已变化');
      }
    }

    guard();
    if (busy || projectBusy) throw StateError('正在核对其他操作');
    busy = true;
    _notifyQueue();
    try {
      final id = marker.split(':').last;
      final result = await loadQueue(
        shown,
        ticket,
        receipt: id,
        observing: visible,
      );
      guard();
      final status = result.receiptStatus(id);
      if (await io.read('pending:$key') != marker) throw StateError('记录已变化');
      guard();
      if (ignoreStatus != null) {
        if (status != ignoreStatus) throw StateError('回执已变化');
        await _removePending(shown, ticket, marker);
      }
      return status;
    } finally {
      busy = false;
      _notifyQueue();
    }
  }

  bool _nextMatches(NextDraft next) =>
      session.editor.next == next &&
      next.text.isNotEmpty &&
      view != null &&
      recovery.compose &&
      pending.isEmpty &&
      draft.isEmpty &&
      files.isEmpty &&
      quotes.items.isEmpty;

  // A rejected or manually unlocked message retains its options. Removing
  // the plan chip stores an explicit default even in a plan-mode session.
  bool canUseNextDraft(NextDraft next) =>
      !busy &&
      !projectBusy &&
      _nextMatches(next) &&
      composition.skills.isEmpty &&
      !composition.plan(view!);

  Future<void> useNextDraft(NextDraft next) async {
    if (canUseNextDraft(next)) await _adoptNext(next);
  }

  Future<void> _adoptNext(NextDraft next) {
    final text = next.text, selection = next.selection;
    session.editor.next = NextDraft();
    return edit(text, selection: selection);
  }

  Future<String> checkMessage() async {
    final document = session.editor, revision = document.revision;
    if (!canCheckMessage || busy || projectBusy || view == null) {
      throw StateError('无法查询此回执');
    }
    final ticket = generation, s = view!, key = draftKey, marker = pending;
    final mode = marker.split(':').first, id = marker.split(':').last;
    void guard() {
      if (generation != ticket ||
          !connected ||
          suspended ||
          pickerPaused ||
          draftKey != key ||
          pending != marker ||
          view?.binding != s.binding) {
        throw StateError('会话已变化');
      }
    }

    busy = true;
    _notifyQueue();
    try {
      final fresh = await verifyTarget(s, ticket);
      guard();
      String status;
      if (mode == 'send') {
        final data = await io.request(deliveryPath(fresh, id, api.gatewayId));
        if (data['account'] != fresh.account ||
            data['deliveryVersion'] != 1 ||
            data.containsKey('id') && data['id'] != id) {
          throw StateError('回执身份已变化');
        }
        status = str(data['status']);
      } else {
        final data = await io.request(
          "${fresh.chat.route('message-management')}&id=$id",
        );
        status = messageReceipt(fresh, data, id);
      }
      guard();
      if (await io.read('pending:$key') != marker) throw StateError('原发送记录已变化');
      guard();
      var cleared = false;
      if (acceptedMessage.contains(status)) {
        cleared = await _clearSent(key, ticket, revision);
        guard();
      } else if (!rejectedMessage.contains(status)) {
        return status == 'notFound' ? '未找到回执，仍可能已送达' : '结果仍待核对';
      }
      await io.save('pending:$key', null);
      guard();
      pending = '';
      if (cleared &&
          session.editor == document &&
          composition.encoded == null &&
          _nextMatches(document.next)) {
        await _adoptNext(document.next);
      }
      return acceptedMessage.contains(status) ? '网关已接收消息' : '网关没有继续投递，已保留草稿';
    } finally {
      busy = false;
      _notifyQueue();
      if (ticket == generation) await refresh();
    }
  }
}

String deliveryPath(Snapshot s, String id, String gatewayId) =>
    "${s.chat.route('delivery')}&id=$id&account=${s.account}&gatewayId=${encode(gatewayId)}";
