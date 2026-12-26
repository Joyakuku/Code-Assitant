part of 'side_chat.dart';

extension SideQueue on SideReader {
  Future<MessageQueue> loadQueue(
    SideView shown, {
    String receipt = "",
    bool Function()? observing,
  }) async {
    final SideView fresh;
    try {
      fresh = await verify(shown);
    } on StateError {
      throw QueueTargetChanged();
    }
    if (!fresh.grant('queueVersion')) throw QueueTargetChanged();
    _check(observing?.call() != false);
    final page = await query(fresh, 'queue', receipt: receipt);
    _check(observing?.call() != false);
    return MessageQueue.side(fresh.snapshot, page);
  }

  Future<void> changeQueue(
    SideView shown,
    MessageQueue old,
    QueueItem item,
    String op, {
    String? text,
    String? editId,
  }) => w.projectMutation(() async {
    final change = old.change(op, item, text: text, editId: editId);
    final next = await loadQueue(shown);
    _check(old.fingerprint == next.fingerprint, '侧聊队列已变化，请刷新后核对');
    final grant = shown.control['queueVersion'];
    await space.dispatch(
      key,
      {'action': 'queue-change', 'id': uuid.v4()},
      () => current && view?.proof == shown.proof,
      () async {
        final data = await w.io.request(space.path, {
          ...scope(shown, grant),
          'action': 'queue-change',
          'change': change,
        });
        guard();
        _check(
          scoped(data, grant) && data['parentAccount'] == space.root.account,
        );
        _check(
          old.confirms(
            MessageQueue.side(shown.snapshot, obj(data['page'])),
            change,
          ),
        );
      },
    );
  });

  String pendingLabel(String marker) {
    try {
      final record = obj(jsonDecode(marker));
      if (_id.hasMatch(str(record['id']))) {
        switch (record['action']) {
          case 'model-choice':
            return '侧聊模型结果待核对';
          case 'reply-request':
            return '侧聊审批或回答待核对';
          case 'interrupt-turn':
            return '侧聊停止结果待确认';
          case 'queue-change':
            return '侧聊队列操作待核对';
          case 'send':
          case 'steer':
          case 'queue':
            return '侧聊发送结果待确认';
        }
      }
    } catch (_) {
      // Unsupported or older local records stay locked for manual review.
    }
    return '侧聊操作待核对';
  }

  bool canCheck(String marker) {
    try {
      final m = obj(jsonDecode(marker));
      return ['send', 'queue', 'steer'].contains(m['action']) &&
          _id.hasMatch(str(m['id'])) &&
          view?.grant('queueVersion') == true;
    } catch (_) {
      return false;
    }
  }

  String get draftHash => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            draft,
            if (quotes.items.isNotEmpty) quotes.encoded,
            for (final f in files) f.id,
          ]),
        ),
      )
      .toString();

  Future<String> reviewLocalMessage(
    SideView shown,
    String marker,
    bool Function() visible, {
    String? ignoreStatus,
  }) => w.projectMutation(() async {
    final originalKey = key;
    void validate() {
      guard();
      _check(
        visible() &&
            !w.suspended &&
            !w.pickerPaused &&
            !invalid &&
            canCheck(marker) &&
            key == originalKey &&
            view?.proof == shown.proof,
      );
    }

    validate();
    final id = str(obj(jsonDecode(marker))['id']);
    final result = await loadQueue(shown, receipt: id, observing: visible);
    validate();
    final status = result.receiptStatus(id);
    _check(await space.pending(originalKey) == marker);
    validate();
    if (ignoreStatus != null) {
      _check(status == ignoreStatus);
      await w.io.save('pending:$originalKey', null);
      if (thread.temporary) w.temporaryDrafts.remove('receipt:$originalKey');
    }
    return status;
  });

  Future<String> checkMessage(SideView shown, String marker) =>
      w.projectMutation(() async {
        _check(canCheck(marker) && await space.pending(key) == marker);
        final m = obj(jsonDecode(marker)), id = str(m['id']);
        final fresh = await verify(shown);
        final page = await query(fresh, 'queue', receipt: id);
        final receipts = _rows(page['receipts']);
        _check(receipts.length == 1 && receipts.single['id'] == id);
        final status = str(receipts.single['status']);
        _check(await space.pending(key) == marker);
        guard();
        if (acceptedMessage.contains(status)) {
          if (m['draftHash'] == draftHash ||
              thread.temporary &&
                  w.temporaryDrafts['receipt:$key'] == draftHash) {
            await clearDraft();
          }
        } else if (!rejectedMessage.contains(status)) {
          return '仍未确认送达，请稍后再查或在电脑上核对';
        }
        guard();
        _check(await space.pending(key) == marker);
        await w.io.save('pending:$key', null);
        return acceptedMessage.contains(status) ? '网关已接收这条侧聊消息' : '未继续投递，已保留草稿';
      });
}

extension SideFiles on SideReader {
  bool get ready =>
      files.isEmpty ||
      view?.canUpload == true &&
          files.every((f) => !f.checking && f.reference == null);
  Future<void> clearDraft() async {
    await _save('');
    guard();
    _setCursor(null);
    await saveFiles([]);
    await _storeQuotes(const DraftQuotes.empty());
    draft = '';
  }

  Future<void> saveFiles(List<DraftAttachment> next) async {
    guard();
    DraftAttachment.validate(next);
    final value = next.isEmpty
        ? null
        : jsonEncode(next.map((f) => f.row).toList());
    if (thread.temporary) {
      if (value == null) {
        w.temporaryDrafts.remove('files:$key');
      } else {
        w.temporaryDrafts['files:$key'] = value;
      }
    } else {
      await w.io.save('files:$key', value);
    }
    guard();
    files = next;
  }

  Future<void> removeFile(DraftAttachment f) => w.projectMutation(() async {
    _check(files.contains(f) && await space.pending(key) == null);
    await saveFiles(files.where((it) => it != f).toList());
  });

  Future<void> upload(SideView shown, Document file) =>
      w.projectMutation(() async {
        _check(
          shown.canUpload &&
              validFileName(file.name) &&
              file.size > 0 &&
              file.size <= maxAttachment,
          '请选择名称有效且不超过 20 MiB 的非空文件',
        );
        final buffer = BytesBuilder(copy: false);
        await for (final block in blocks(file)) {
          guard();
          buffer.add(block);
        }
        final bytes = buffer.takeBytes();
        final pending = DraftAttachment.pending(file.name, bytes);
        _check(
          !files.any(
            (f) => f.checking && f.row['sha256'] == pending.row['sha256'],
          ),
          '此文件已上传，请先点按附件核对',
        );
        await _transfer(shown, pending, bytes);
      });

  Future<void> checkFile(SideView shown, DraftAttachment f) =>
      w.projectMutation(() => _transfer(shown, f, null));

  Future<void> _transfer(
    SideView shown,
    DraftAttachment f,
    Uint8List? bytes,
  ) async {
    final v = await verify(shown);
    _check(
      v.canUpload &&
          f.checking &&
          f.reference == null &&
          await space.pending(key) == null,
    );
    final binding =
        '${v.control['uploadVersion']}:${space.root.account}:${v.account}';
    final version = sha256
        .convert(utf8.encode(binding))
        .toString()
        .substring(0, 24);
    final path =
        "${thread.parent.route('draft-upload')}&version=$version&id=${f.id}&child=${thread.chat.id}&temporary=${thread.temporary}";
    if (bytes != null) await saveFiles([...files, f]);
    guard();
    _check(
      files.contains(f) &&
          view?.proof == v.proof &&
          (bytes == null || w.projectWriteCurrent),
    );
    try {
      final data = bytes == null
          ? await w.io.request(path)
          : await (w.io as BinaryTransport).upload(
              '$path&name=${encode(f.name)}',
              bytes,
            );
      guard();
      _check(
        data['version'] == version &&
            data['parentId'] == thread.parent.id &&
            data['host'] == thread.parent.entry.host &&
            data['temporary'] == thread.temporary &&
            data['child'] == thread.chat.id,
      );
      final ready = f.confirmed(data);
      await saveFiles([for (final it in files) it == f ? ready : it]);
    } catch (_) {
      throw StateError('附件结果待核对，请点按附件查询。不会自动重传');
    }
  }
}
