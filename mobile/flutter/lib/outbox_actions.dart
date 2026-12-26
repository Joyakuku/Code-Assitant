part of 'workbench.dart';

extension OutboxActions on Workbench {
  bool get canStoreMessage =>
      view?.writable == true &&
      recovery.compose &&
      pending.isEmpty &&
      files.isEmpty &&
      outbox.canAdd &&
      composition.skills.isEmpty &&
      !composition.plan(view!) &&
      !SlashInput(draft).reserved &&
      quotes.fits(draft) &&
      (draft.trim().isNotEmpty || quotes.items.isNotEmpty);
  void _mailGuard(int ticket, Outbox shown) {
    if (ticket != generation ||
        !connected ||
        suspended ||
        pickerPaused ||
        !recovery.compose ||
        view?.writable != true ||
        outbox != shown ||
        pending.isNotEmpty) {
      throw StateError('待发列表或会话已变化');
    }
  }

  Future<void> storeMessage(int ticket, Outbox shown) =>
      projectMutation(() async {
        _mailGuard(ticket, shown);
        if (!canStoreMessage) throw StateError('仅支持默认模式下的文字与引用');
        final key = draftKey, original = draft, quoted = quotes;
        final next = shown.add(messageText);
        final stored = await io.read('draft:$key');
        _mailGuard(ticket, shown);
        if ((stored ?? '') != original ||
            original != draft ||
            quoted != quotes ||
            !canStoreMessage) {
          throw StateError('草稿已变化');
        }
        await shown.replace(
          io,
          key,
          next,
          source: {
            'draft': stored,
            'quotes': quoted.encoded,
            'files': null,
            'composition': composition.encoded,
          },
        );
        _mailGuard(ticket, shown);
        outbox = next;
        if (draft == original) {
          draft = '';
          cursor = null;
          unawaited(cursors.write(key, '', null));
        }
        if (quotes == quoted) quotes = const DraftQuotes.empty();
      });

  bool canMoveToDraft(LocalMessage item) =>
      !outbox.damaged &&
      outbox.items.contains(item) &&
      item.state != MailState.checking &&
      outbox.items.first.state != MailState.checking &&
      draft.isEmpty &&
      session.editor.next.text.isEmpty &&
      quotes.items.isEmpty &&
      files.isEmpty &&
      composition.encoded == null &&
      pending.isEmpty;

  Future<void> moveToDraft(int ticket, Outbox shown, LocalMessage item) =>
      projectMutation(() async {
        void validate() {
          _mailGuard(ticket, shown);
          if (!canMoveToDraft(item)) throw StateError('草稿非空或待发记录已变化');
        }

        validate();
        final key = draftKey;
        final stored = await io.read('draft:$key');
        validate();
        final next = shown.amend(item, null);
        // Move in the same encrypted compare-and-swap as "存入待发". An
        // interrupted move cannot drop the draft or leave two send buttons.
        await shown.replace(
          io,
          key,
          next,
          source: {
            'draft': stored,
            'quotes': null,
            'files': null,
            'composition': null,
          },
          toDraft: item,
        );
        _mailGuard(ticket, shown);
        outbox = next;
        draft = item.text;
        cursor = null;
        unawaited(cursors.write(key, item.text, null));
      });

  Future<void> amendMail(
    int ticket,
    Outbox shown,
    LocalMessage item,
    String? text,
  ) => projectMutation(() async {
    _mailGuard(ticket, shown);
    final next = shown.amend(item, text);
    await shown.replace(io, draftKey, next);
    _mailGuard(ticket, shown);
    outbox = next;
  });

  // Persist the claim *before* POST. After a lost response even a notFound
  // lookup is not evidence of failure. Only the explicit check can settle it.
  Future<String> deliverMail(
    int ticket,
    Snapshot displayed,
    Outbox shown,
    LocalMessage item, {
    required bool checkOnly,
    required bool Function() visible,
  }) async {
    final result = await projectMutation(() async {
      var box = shown;
      void guard() {
        _mailGuard(ticket, box);
        if (!projectWriteCurrent ||
            !visible() ||
            view!.proof != displayed.proof) {
          throw StateError('会话或页面已变化');
        }
      }

      guard();
      if (box.items.first != item ||
          item.state != (checkOnly ? MailState.checking : MailState.pending) ||
          !checkOnly && !displayed.canSend) {
        throw StateError('当前无法提交此消息');
      }
      final key = draftKey;
      final fresh = await verifyTarget(displayed, ticket);
      guard();
      if (fresh.proof != displayed.proof || !checkOnly && !fresh.canSend) {
        throw StateError('发送权限已变化');
      }
      final path = deliveryPath(fresh, item.id, api.gatewayId);
      final receipt = await io.request(path);
      guard();
      if (receipt['account'] != fresh.account ||
          receipt['deliveryVersion'] != 1 ||
          receipt.containsKey('id') && receipt['id'] != item.id) {
        throw StateError('回执身份已变化');
      }
      Future<void> commit(Outbox next) async {
        guard();
        await box.replace(io, key, next);
        _mailGuard(ticket, box);
        outbox = box = next;
        guard();
      }

      var status = str(receipt['status']);
      if (!checkOnly) {
        if (status == 'notFound' && receipt['ready'] != true) {
          throw StateError('未确认可发送，请刷新后核对');
        }
        await commit(box.claim(item));
        guard();
        if (status == 'notFound') {
          try {
            final reply = await io.request(path, {
              'id': item.id,
              'sessionId': fresh.chat.id,
              'mode': 'send',
              'text': item.text,
              if (!fresh.deep) ...{
                'workMode': 'default',
                'skills': <String>[],
                'attachments': <String>[],
                'uiLocale': 'zh-CN',
              },
            });
            guard();
            if (reply['id'] != item.id) return '回执不匹配，未重发';
            status = str(reply['status']);
          } catch (_) {
            return '发送结果待核对，不会自动重发';
          }
        }
      }
      final accepted = acceptedMessage.contains(status);
      if (!accepted && !rejectedMessage.contains(status)) {
        return '结果仍待核对，不会自动重发';
      }
      await commit(box.settle(item.id, accepted: accepted));
      return accepted ? '网关已接收这条消息' : '网关未继续投递，请核对后重新存入';
    });
    if (ticket == generation) await refresh();
    return result;
  }
}
