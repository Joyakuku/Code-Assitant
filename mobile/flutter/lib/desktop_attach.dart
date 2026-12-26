part of 'workbench.dart';

// A detached desktop follower has no runtime. Keep that field in the regular
// binding so passive reading never authorizes attachment or draft migration.
extension AttachmentIdentity on Snapshot {
  String? get attachmentIdentity {
    final wsl = chat.entry.wsl;
    if ((wsl
            ? !chat.entry.matchesWsl(meta) ||
                  !chat.entry.matchesWsl(chat.row) ||
                  !str(meta['cwd']).startsWith('/')
            : chat.entry.id != 'codex' ||
                  chat.entry.host != 'local' ||
                  access['source'] != 'desktop' ||
                  ![null, 'desktop'].contains(access['runtime']) ||
                  chat.row['host'] != 'local' ||
                  chat.row['origin'] != null &&
                      chat.row['origin'] != 'desktop') ||
        !RegExp(
          r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$',
        ).hasMatch(chat.id) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(account) ||
        str(meta['cwd']).trim().isEmpty ||
        meta['cwd'] != chat.row['cwd'] ||
        [meta, chat.row].any(
          (r) =>
              r['temporary'] == true ||
              r['archived'] == true ||
              r['sideChat'] == true ||
              r['attachedParent'] != null ||
              r['attachedParentId'] != null ||
              r['parentId'] != null,
        )) {
      return null;
    }
    return jsonEncode([
      chat.key,
      account,
      for (final r in [meta, chat.row])
        for (final k in [
          'cwd',
          'owner',
          'provider',
          'auth',
          'modelProvider',
          'origin',
        ])
          r[k],
    ]);
  }

  // Only the last binding component may change during passive recovery.
  // Keep draft keys, grants and action proofs scoped to the full binding.
  bool _desktopReadingTransition(String prior) {
    if (chat.entry.wsl ||
        attachmentIdentity == null ||
        !access.containsKey('runtime') ||
        meta['origin'] != null && meta['origin'] != 'desktop' ||
        [wire, meta, chat.row].any(
          (m) =>
              m['readable'] == false ||
              m['available'] == false ||
              m['temporary'] == true ||
              m['attachedParent'] != null ||
              m['sideChat'] == true ||
              m['archived'] == true ||
              m['preview'] == true,
        ) ||
        wire['reset'] == true ||
        wire['pending'] == true ||
        access['readable'] == false ||
        meta['connected'] != (access['runtime'] == 'desktop')) {
      return false;
    }
    final other = jsonDecode(binding) as List;
    other.last = access['runtime'] == null ? 'desktop' : null;
    return jsonEncode(other) == prior;
  }

  bool attachedDesktopOf(Snapshot prior) =>
      !chat.entry.wsl &&
      prior.canAttachSession &&
      attachmentIdentity == prior.attachmentIdentity &&
      _desktopReadingTransition(prior.binding) &&
      access['runtime'] == 'desktop' &&
      meta['connecting'] != true &&
      actionAllowed('read') &&
      writable;

  String get attachEpoch => str(obj(meta['actions'])['epoch']);
  String get desktopReadHint {
    if (chat.entry.id != 'codex' ||
        chat.entry.host != 'local' ||
        access['source'] != 'desktop' ||
        meta['connected'] != false) {
      return '';
    }
    final actions = obj(meta['actions']);
    if (actions['desktopLink'] == 'disconnected') {
      return '电脑网关尚未连接 Codex，请在设置的「应用管理」中检查接入。';
    }
    if (actions['reason'] == 'unverified' || account.isEmpty) {
      return '原会话归属尚未核实，可编辑草稿';
    }
    if (access['canReconnect'] == false || access['readOnly'] == true) {
      return '当前无连接权限，可编辑草稿';
    }
    return '';
  }

  // Only a current, versioned local Desktop grant supports the send gesture.
  bool get connectOnSend =>
      !chat.entry.wsl &&
      canAttachSession &&
      RegExp(r'^[a-f0-9]{64}$').hasMatch(attachEpoch) &&
      actionAllowed('read') &&
      access['runtime'] == null &&
      !chat.readOnly;

  bool get canAttachSession =>
      attachmentIdentity != null &&
      meta['connected'] == false &&
      access['canReconnect'] == true &&
      (chat.entry.wsl
          ? chat.row['connected'] == false &&
                [access, obj(chat.row['access'])].every(
                  (r) =>
                      r['canReconnect'] == true &&
                      r['canSend'] == false &&
                      r['readOnly'] == true,
                )
          : !meta.containsKey('actions')
          ? access['canSend'] == true
          : actionAllowed('attach') && attachEpoch.isNotEmpty) &&
      meta['notFullyIdle'] != true &&
      !['active', 'awaiting'].contains(meta['connectionState']) &&
      [
        meta['queue'],
        meta['queued'],
      ].every((q) => q == null || q is List && q.isEmpty) &&
      ['idle', 'notLoaded'].contains(meta['status']) &&
      meta['requests'] is List &&
      (meta['requests'] as List).isEmpty &&
      meta['running'] != true &&
      (meta['submissions'] == null ||
          meta['submissions'] is List &&
              (meta['submissions'] as List).every(
                (item) =>
                    item is Json &&
                    !const {
                      'pending',
                      'queued',
                      'unknown',
                      'sending',
                    }.contains(item['status']),
              )) &&
      chat.row['running'] != true &&
      ![
        'active',
        'running',
        'inProgress',
        'awaiting',
      ].contains(chat.row['status']) &&
      ![meta, chat.row, wire].any(
        (r) =>
            r['readOnly'] == true ||
            r['readable'] == false ||
            r['available'] == false ||
            r['loadingHistory'] == true ||
            r['activating'] == true ||
            r['connecting'] == true ||
            r['preview'] == true,
      ) &&
      (chat.entry.wsl ||
          ![
            access,
            obj(chat.row['access']),
          ].any((r) => r['readOnly'] == true)) &&
      obj(chat.row['access'])['canReconnect'] != false;
}

extension SessionAttach on Workbench {
  bool get attachingSession => _attaching == generation;

  bool get plainDesktopDraft =>
      files.isEmpty &&
      quotes.items.isEmpty &&
      composition.encoded == null &&
      !outbox.occupied &&
      draft.trim().isNotEmpty &&
      draft.length <= 100000;

  Future<bool> sendFromComposer(Snapshot original) async {
    if (!canSubmit || view?.proof != original.proof) return false;
    if (!original.connectOnSend) return act(original, 'send');
    final ticket = generation, text = draft, key = draftKey;
    if (!plainDesktopDraft || picking || reading) return false;
    final nextTicket = ticket + 1;
    try {
      await attachSession(original, ticket, forSend: true);
    } on StateError catch (e) {
      if (ticket == generation && view?.binding == original.binding) {
        _reportComposerError(e.message);
        if (pending.isEmpty) await refresh();
      } else if (generation == nextTicket &&
          view?.chat.key == original.chat.key) {
        _reportComposerError(e.message);
      }
      return false;
    }
    final live = view;
    if (generation != nextTicket ||
        live == null ||
        !live.attachedDesktopOf(original) ||
        live.attachEpoch != original.attachEpoch ||
        !live.canSend ||
        !canSubmit ||
        !plainDesktopDraft ||
        draft != text) {
      if (generation == nextTicket && live?.chat.key == original.chat.key) {
        _reportComposerError('会话或草稿已变化，未发送，请核对当前输入');
      }
      return false;
    }
    final accepted = await act(live, 'send');
    // The detached editor and live editor have different storage keys.
    try {
      if (accepted &&
          generation == nextTicket &&
          draftKey != key &&
          await io.read('draft:$key') == text &&
          generation == nextTicket) {
        await io.save('draft:$key', null);
      }
    } catch (_) {
      if (generation == nextTicket) {
        _reportComposerError('消息已提交，旧草稿未能清理');
      }
    }
    return accepted;
  }

  Future<bool> _settleAttachment(
    Snapshot fresh,
    String marker,
    bool Function() current,
  ) async {
    // Only a verified, versioned read can settle a legacy activation marker.
    // This key is separate from send, approval and queue receipts.
    if (!marker.startsWith('attach:') ||
        fresh.chat.entry.wsl ||
        fresh.attachmentIdentity == null ||
        !current() ||
        !(fresh.connectOnSend ||
            fresh.writable &&
                fresh.access['runtime'] == 'desktop' &&
                fresh.actionAllowed('read') &&
                RegExp(r'^[a-f0-9]{64}$').hasMatch(fresh.attachEpoch))) {
      return false;
    }
    final key = _attachKey(fresh);
    if (await io.read(key) != marker || !current()) return false;
    await io.save(key, null);
    return current();
  }

  String _attachKey(Snapshot s) =>
      '${s.chat.entry.wsl ? 'wsl' : 'desktop'}-attach:${jsonEncode([scope, s.attachmentIdentity])}';

  Future<void> attachSession(
    Snapshot original,
    int ticket, {
    bool forSend = false,
  }) => projectMutation(() async {
    final initialText = draft;
    bool adopted = false;
    bool current() =>
        projectWriteCurrent &&
        recovery.compose &&
        generation == ticket &&
        entry == original.chat.entry &&
        selected?.key == original.chat.key &&
        pending.isEmpty &&
        (!forSend || draft == initialText && plainDesktopDraft) &&
        view?.binding == original.binding &&
        view?.canAttachSession == true &&
        view?.attachEpoch == original.attachEpoch &&
        view?.attachmentIdentity == original.attachmentIdentity;
    void check(bool ok) {
      if (!ok || !current()) throw StateError('原会话或权限已变化，请刷新后再试');
    }

    check(original.canAttachSession && !reading && !picking);
    _attaching = ticket;
    final key = _attachKey(original), marker = 'attach:${uuid.v4()}';
    final originalDraft =
        !original.chat.entry.wsl && files.isEmpty && composition.encoded == null
        ? draft
        : '';
    final originalBinding = original.attachmentIdentity;
    bool sent = false, activationReturned = false;
    bool marked = false;
    try {
      // Let an already running passive read finish. It cannot supply the
      // confirmation or the activation proof, both are rechecked below.
      if (refreshing == ticket) {
        final epoch = _displayEpoch;
        _attachAfterRefresh = Completer<void>();
        await _attachAfterRefresh!.future;
        check(epoch == _displayEpoch && !reading && !picking);
      }
      check(await io.read(key) == null);
      check(await io.read('pending:$draftKey') == null);
      Future<bool> needsActivation() async {
        final fresh = await verifyTarget(
          original,
          ticket,
          writable: false,
          allowAttachedDesktop: true,
        );
        check(true);
        // The original owner can publish while the confirmation is open.
        // In that case finish the ordinary membership and editor checks below.
        if (fresh.attachedDesktopOf(original)) return false;
        check(
          fresh.canAttachSession &&
              fresh.attachEpoch == original.attachEpoch &&
              fresh.attachmentIdentity == originalBinding,
        );
        return true;
      }

      if (await needsActivation()) {
        await io.save(key, marker);
        marked = true;
        check(await io.read(key) == marker);
        if (await needsActivation()) {
          check((await api.authenticate()).contains(original.chat.entry.id));
          sent = true;
          final receipt = await io.request(original.chat.route('reconnect'), {
            'activate': true,
            if (!original.chat.entry.wsl && original.attachEpoch.isNotEmpty)
              'epoch': original.attachEpoch,
          });
          activationReturned = true;
          check(receipt['ok'] == true && receipt['connected'] == true);
        }
      }
      check((await api.authenticate()).contains(original.chat.entry.id));
      final member = await api.member(
        original.chat.entry,
        original.chat.id,
        offset: directoryOffset,
      );
      check(
        member != null && member.key == original.chat.key && !member.readOnly,
      );
      final next = await api.recent(member!);
      checkReading(next, null);
      check(
        next.attachmentIdentity == originalBinding &&
            next.writable &&
            next.access['runtime'] ==
                (original.chat.entry.wsl ? 'wsl' : 'desktop') &&
            (!original.chat.entry.wsl ||
                next.binding == original.binding &&
                    member.row['connected'] == true &&
                    obj(member.row['access'])['canSend'] == true),
      );
      if (!sent || forSend) check(next.attachedDesktopOf(original));
      if (forSend) {
        check(next.canSend && next.attachEpoch == original.attachEpoch);
      }
      check(await io.read(key) == (marked ? marker : null));
      if (marked) {
        await io.save(key, null);
        marked = false;
        check(true);
      }
      // Invalidate all detached reader scopes before loading the live binding.
      // Never merge pending actions, options or attachments across runtimes.
      _attaching = null;
      final newTicket = ticket + 1;
      await _open(member, attached: next);
      if (generation != newTicket ||
          view?.binding != next.binding ||
          view?.attachmentIdentity != originalBinding ||
          !view!.writable) {
        if (generation == newTicket) {
          _cancel();
          error = '原会话已变化，请重新选择';
          watch();
        }
        return;
      }
      if (originalDraft.isNotEmpty &&
          draft.isEmpty &&
          pending.isEmpty &&
          files.isEmpty &&
          composition.skills.isEmpty &&
          composition.mode == null &&
          quotes.items.isEmpty &&
          !outbox.occupied) {
        await edit(originalDraft);
        adopted = true;
      }
      if (forSend && !adopted) {
        throw StateError('已有桌面草稿，未发送，请核对当前输入');
      }
    } catch (failure) {
      // A later read may be rejected after a successful activation. Only
      // the activation's own rejection can prove that it was not submitted.
      final rejected =
          !activationReturned &&
          failure is GatewayHttpFailure &&
          !transientReadFailure(failure) &&
          const {400, 401, 403, 404, 409}.contains(failure.status);
      if (marked && (!sent || rejected && !original.chat.entry.wsl)) {
        try {
          if (await io.read(key) == marker) await io.save(key, null);
          marked = false;
        } catch (_) {}
      }
      if (marked && generation == ticket) pending = marker;
      if (forSend && generation == ticket + 1 && failure is StateError) rethrow;
      if (rejected) {
        throw StateError(
          failure.denied ? '未发送，请核对当前登录和访问权限' : '桌面会话状态已变化，消息未发送，可重新发送',
        );
      }
      throw StateError(sent ? '连接结果待核对，请在电脑上检查原会话' : '未连接，请刷新并核对原会话');
    } finally {
      if (_attaching == ticket) _attaching = null;
    }
  });
}
