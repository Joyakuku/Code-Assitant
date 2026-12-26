part of 'workbench.dart';

extension DraftFiles on Workbench {
  bool get canSubmit =>
      connected &&
      !onlineActionsPaused &&
      !suspended &&
      !pickerPaused &&
      !outbox.occupied &&
      !SlashInput(draft).reserved &&
      recovery.compose &&
      (view?.canSend == true ||
          view?.connectOnSend == true &&
              plainDesktopDraft &&
              !reading &&
              !picking) &&
      composition.available(view!) &&
      !projectBusy &&
      !busy &&
      pending.isEmpty &&
      quotes.fits(draft) &&
      (draft.trim().isNotEmpty ||
          quotes.items.isNotEmpty ||
          files.isNotEmpty) &&
      attachmentsReady(view!, files);

  Future<void> _saveFiles(
    List<DraftAttachment> next,
    int ticket,
    String key,
  ) async {
    if (ticket != generation || key != draftKey) throw StateError('对话已变化');
    DraftAttachment.validate(next);
    await io.save(
      'files:$key',
      next.isEmpty ? null : jsonEncode(next.map((f) => f.row).toList()),
    );
    if (ticket != generation || key != draftKey) throw StateError('对话已变化');
    _replaceFiles(next);
  }

  Future<void> removeFile(DraftAttachment file) => projectMutation(() async {
    if (!files.contains(file)) throw StateError('附件已变化');
    await _saveFiles(
      files.where((f) => f != file).toList(),
      generation,
      draftKey,
    );
  });

  Future<Snapshot> verifyTarget(
    Snapshot expected,
    int ticket, {
    bool writable = true,
    bool allowAttachedDesktop = false,
    bool Function()? active,
    void Function(Set<String>)? updateSupport,
  }) async {
    void verify(bool ok) {
      if (!ok ||
          active?.call() == false ||
          ticket != generation ||
          !connected ||
          view?.binding != expected.binding ||
          writable && view?.writable != true) {
        throw StateError('会话或权限已变化');
      }
    }

    verify(true);
    final chat = expected.chat;
    final enabled = await api.authenticate(updateSupport: updateSupport);
    verify(enabled.contains(chat.entry.id));
    final member = await api.member(
      chat.entry,
      chat.id,
      offset: directoryOffset,
    );
    verify(
      member != null &&
          (!writable || !member.readOnly) &&
          member.row['cwd'] == chat.row['cwd'],
    );
    final fresh = await api.recent(member!);
    verify(
      fresh.binding == expected.binding && (!writable || fresh.writable) ||
          allowAttachedDesktop &&
              !writable &&
              fresh.attachedDesktopOf(expected),
    );
    return fresh;
  }

  Future<void> attachReference(
    Snapshot s,
    String path,
    bool directory, {
    bool Function()? active,
  }) => projectMutation(() async {
    final ticket = generation, key = draftKey;
    void guard() {
      if (!connected ||
          ticket != generation ||
          key != draftKey ||
          view?.binding != s.binding ||
          !canReferenceProject(view!) ||
          active?.call() == false) {
        throw StateError('请核对原会话和项目权限');
      }
    }

    guard();
    if (!canReferenceProject(s) || !projectPath(path)) {
      throw StateError('此接入不支持项目引用');
    }
    if (!canReferenceProject(await verifyTarget(s, ticket))) {
      throw StateError('项目权限已变化');
    }
    guard();
    final data = await io.request(
      "${s.chat.route('workspace/info')}&path=${encode(path)}",
    );
    guard();
    final ref = DraftAttachment.project(path, directory, data);
    await _saveFiles([...files, ref], ticket, key);
  });

  Future<void> uploadAttachment(Snapshot s, Document file) =>
      projectMutation(() async {
        final ticket = generation, key = draftKey;
        if (!canUpload(s) ||
            !validFileName(file.name) ||
            file.size < 1 ||
            file.size > maxAttachment) {
          throw StateError('请选择文件名有效且不超过 20 MiB 的非空文件');
        }
        final data = BytesBuilder(copy: false);
        await for (final chunk in blocks(file)) {
          if (ticket != generation) throw StateError('会话已切换');
          data.add(chunk);
        }
        final bytes = data.takeBytes();
        final image = s.deep ? imageType(bytes) : null;
        if (s.deep && image == null) {
          throw StateError('请选择 PNG、JPEG、GIF 或 WebP 图片');
        }
        final intent = DraftAttachment.pending(
          file.name,
          bytes,
          expectedImage: image,
        );
        if (files.any(
          (f) => f.checking && f.row['sha256'] == intent.row['sha256'],
        )) {
          throw StateError('此文件已有待核对记录，请点击附件查询');
        }
        final fresh = await verifyTarget(s, ticket);
        if (!canUpload(fresh) ||
            fresh.meta['uploadVersion'] != s.meta['uploadVersion']) {
          throw StateError('附件授权已变化');
        }
        final path = intent.route(fresh, post: true);
        await _saveFiles([...files, intent], ticket, key);
        if (!projectWriteCurrent) throw StateError('提交前会话已变化');
        try {
          final result = await (io as BinaryTransport).upload(path, bytes);
          await _confirmFile(intent, result, ticket, key);
        } catch (_) {
          throw StateError('附件结果待核对，请点按附件查询。不会自动重传');
        }
      });

  Future<void> checkAttachment(DraftAttachment file) => projectMutation(
    () async {
      final ticket = generation, key = draftKey;
      if (!files.contains(file) || !file.checking) throw StateError('待核对附件已变化');
      final fresh = await verifyTarget(view!, ticket);
      final path = file.route(fresh, post: false);
      if (fresh.deep) {
        final response = await (io as BinaryTransport).download(path);
        final ready = await file.reconcile(
          response,
          () =>
              ticket == generation &&
              key == draftKey &&
              files.contains(file) &&
              view?.binding == fresh.binding,
        );
        await verifyTarget(fresh, ticket);
        await _saveFiles(
          [for (final f in files) f == file ? ready : f],
          ticket,
          key,
        );
        return;
      }
      final result = await io.request(path);
      await _confirmFile(file, result, ticket, key);
    },
  );
  Future<void> _confirmFile(
    DraftAttachment file,
    Json result,
    int ticket,
    String key,
  ) async {
    if (!files.contains(file)) throw StateError('附件已切换');
    final confirmed = file.confirmed(result);
    await _saveFiles(
      [for (final f in files) f == file ? confirmed : f],
      ticket,
      key,
    );
  }
}
