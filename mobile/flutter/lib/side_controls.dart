part of 'side_page.dart';

extension _SideControls on _SideConversationState {
  bool sameSide(SideReader target, SideView view) =>
      mounted &&
      target == r &&
      r.current &&
      !r.invalid &&
      r.view?.proof == view.proof &&
      !loading &&
      !submitting;

  Future<void> sideOptions(SideView v) async {
    final target = r, forms = r.questionForms;
    final shown = marker, permit = r.w.writePermit;
    if (!sameSide(target, v)) return;
    final locked = permit == null || r.actionsPaused || shown != null;
    final cards = v.cards.where(forms.available).toList();
    final reviews = r.messages.where(approvalRecord).toList();
    final questions = cards.where((item) => rows(item['questions']).isNotEmpty);
    final approvals = cards.where((item) => rows(item['questions']).isEmpty);
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => ActionSheet('侧聊操作', [
        if (v.canModel)
          sheetChoice(
            ctx,
            'model',
            Icons.tune_rounded,
            '侧聊模型和思考强度',
            detail: [
              str(v.meta['model']),
              effortLabels[v.meta['effort']] ?? str(v.meta['effort']),
            ].where((e) => e.isNotEmpty).join(' · '),
            enabled: !locked,
          ),
        sheetChoice(ctx, 'search', Icons.search, '搜索侧聊内容'),
        if (v.canUpload)
          sheetChoice(
            ctx,
            'attachment',
            Icons.attach_file,
            '添加侧聊附件',
            enabled: !locked,
          ),
        if (v.grant('queueVersion'))
          sheetChoice(ctx, 'queue', Icons.forum_outlined, '侧聊消息队列'),
        if (approvals.isNotEmpty)
          sheetChoice(
            ctx,
            'approval',
            Icons.verified_outlined,
            '查看侧聊审批',
            enabled: !locked,
          ),
        if (questions.isNotEmpty)
          sheetChoice(
            ctx,
            'answer',
            Icons.help_outline,
            '回答侧聊问题',
            enabled: !locked,
          ),
        if (reviews.isNotEmpty)
          ApprovalRecords([
            for (final row in reviews) Reading.side(target, row),
          ]),
        if (shown != null)
          sheetChoice(
            ctx,
            'review',
            Icons.history,
            r.canCheck(shown) ? '查询侧聊发送回执' : '核对上次侧聊操作',
          ),
        if (v.canStop)
          sheetChoice(
            ctx,
            'stop',
            Icons.stop_circle_outlined,
            '停止侧聊任务',
            enabled: !locked,
          ),
      ]),
    );
    if (!mounted || choice == null || !sameSide(target, v)) return;
    if (choice == 'search') {
      await search();
      return;
    }
    if (choice == 'queue' && v.grant('queueVersion')) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => QueuePage.side(target, v, resumedSide: resumedSide),
        ),
      );
      if (mounted && target == r) await load();
      return;
    }
    bool valid() =>
        sameSide(target, v) &&
        permit != null &&
        permit == r.w.writePermit &&
        marker == shown &&
        !r.actionsPaused;
    if (!valid()) return;
    if (choice == 'review' && shown != null) {
      await reviewSide(v, shown);
      return;
    }
    if (locked) return;
    switch (choice) {
      case 'model':
        await run(() => selectModel(v));
      case 'attachment':
        final file = await showModalBottomSheet<String>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          useSafeArea: true,
          builder: (ctx) => ActionSheet('添加侧聊附件', [
            sheetChoice(ctx, 'image', Icons.photo_outlined, '选择图片'),
            sheetChoice(ctx, 'file', Icons.description_outlined, '选择文件'),
          ], note: attachmentLimits),
        );
        if (file != null && valid() && r.view?.canUpload == true) {
          await run(() => attach(v, file == 'image'));
        }
      case 'approval':
      case 'answer':
        if (forms.presenting) return;
        forms.presenting = true;
        try {
          final offered = choice == 'approval' ? approvals : questions;
          final card = await selectRequest(context, offered.toList());
          if (card == null ||
              !valid() ||
              forms != r.questionForms ||
              !forms.available(card)) {
            return;
          }
          await run(() => respondTo(v, card));
        } finally {
          forms.presenting = false;
        }
      case 'stop':
        if (await confirm(context, '停止侧聊任务？', '只停止当前侧聊任务，已执行的操作会保留。', '停止') &&
            valid() &&
            r.view?.canStop == true) {
          await run(() => r.act(v, 'interrupt-turn'));
        }
    }
  }

  Future<void> reviewSide(SideView view, String shown) async {
    final target = r;
    if (!sameSide(target, view) || marker != shown) return;
    await run(() async {
      if (!r.canCheck(shown)) {
        await _ack(context, target.space, target.key, shown);
        return;
      }
      final notice = await target.checkMessage(view, shown);
      if (!mounted || target != r || !target.current || marker != shown) return;
      final remaining = await target.space.pending(target.key);
      if (!mounted || target != r || !target.current || marker != shown) return;
      if (remaining != shown) {
        if (remaining == null) noticeAnswer(context, notice);
        return;
      }
      final check = await showModalBottomSheet<bool>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (ctx) => ActionSheet('查询侧聊发送回执', [
          Wrap(
            children: [
              FilledButton.tonal(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('核对上次侧聊操作'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('返回'),
              ),
            ],
          ),
        ], note: notice),
      );
      if (mounted &&
          target == r &&
          target.current &&
          check == true &&
          marker == shown) {
        await _ack(context, target.space, target.key, shown);
      }
    });
  }

  Future<void> sideFile(
    SideView view,
    DraftAttachment file, {
    bool remove = false,
  }) async {
    final target = r;
    bool current() =>
        sameSide(target, view) &&
        r.files.contains(file) &&
        marker == null &&
        !r.actionsPaused;
    if (!current()) return;
    final op = remove ? 'remove' : await pendingAttachmentChoice(context, file);
    if (!mounted || !current()) return;
    if (op == 'check' && file.checking) {
      await run(() => target.checkFile(view, file));
    } else if (op == 'remove' &&
        (!file.checking ||
            await confirm(
              context,
              '移除待核对附件？',
              '移除不会撤回已上传内容。请先核对，避免重复上传。',
              '移除',
            )) &&
        current()) {
      await run(() => target.removeFile(file));
    }
  }

  Future<void> sideLiveSend(SideView view, String mode) async {
    final target = r, permit = r.w.writePermit, text = editor.text;
    final quotes = r.quotes, files = r.files;
    if (!sameSide(target, view) ||
        permit == null ||
        !view.modes.contains(mode) ||
        !const ['queue', 'steer'].contains(mode)) {
      return;
    }
    final queue = mode == 'queue';
    if (!await confirm(
      context,
      queue ? '加入侧聊队列？' : '补充侧聊任务？',
      queue ? '当前侧聊任务结束后按顺序处理。' : '仅补充当前侧聊任务，可能改变接下来的操作。',
      queue ? '加入队列' : '立即补充',
    )) {
      return;
    }
    if (sameSide(target, view) &&
        r.w.writePermit == permit &&
        editor.text == text &&
        r.draft == text &&
        r.files == files &&
        r.quotes == quotes &&
        marker == null &&
        !r.actionsPaused) {
      await run(() => r.act(view, mode));
    }
  }
}
