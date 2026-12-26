import 'package:flutter/material.dart';
import 'dialogs.dart';
import 'outbox.dart';
import 'workbench.dart';

Future<void> showOutbox(BuildContext context, Workbench w) {
  final ticket = w.generation, key = w.draftKey;
  FocusScope.of(context).unfocus();
  return Navigator.push<void>(
    context,
    MaterialPageRoute(builder: (_) => OutboxBody(w, ticket, key)),
  );
}

class OutboxBody extends StatefulWidget {
  const OutboxBody(
    this.w,
    this.ticket,
    this.identity, {
    this.embedded = false,
    super.key,
  });
  final bool embedded;
  final Workbench w;
  final int ticket;
  final String identity;
  @override
  State<OutboxBody> createState() => _OutboxState();
}

class _OutboxState extends State<OutboxBody> {
  String notice = '';
  bool busy = false;
  Workbench get w => widget.w;
  bool get current =>
      mounted &&
      w.connected &&
      w.generation == widget.ticket &&
      w.draftKey == widget.identity &&
      !w.suspended &&
      w.view != null;
  Future<void> run(Future<String> Function() op) async {
    if (!current || busy) return;
    setState(() {
      busy = true;
      notice = '';
    });
    try {
      notice = await op();
    } catch (_) {
      notice = '无法确认操作结果，请重新打开原会话核对。不会自动重发。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: w,
    builder: (context, _) {
      final box = w.outbox, s = w.view;
      final enabled =
          current &&
          !busy &&
          !w.busy &&
          !w.projectBusy &&
          w.pending.isEmpty &&
          w.recovery.compose &&
          s!.writable;
      final content = SafeArea(
        child: !current
            ? const Center(child: Text('原会话已变化，请返回'))
            : ListView(
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 40),
                children: [
                  if (!widget.embedded)
                    Text(
                      s!.chat.title,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  if (busy) const LinearProgressIndicator(),
                  if (notice.isNotEmpty)
                    Semantics(liveRegion: true, child: Text(notice)),
                  OutboxPanel(
                    box,
                    key: const ValueKey('local-mail'),
                    enabled: enabled,
                    canSend: s!.canSend,
                    canMove: w.canMoveToDraft,
                    move: (item) => run(() async {
                      await w.moveToDraft(widget.ticket, box, item);
                      return '已转入草稿，未发送';
                    }),
                    change: (item, text) => run(() async {
                      await w.amendMail(widget.ticket, box, item, text);
                      return text == null ? '已移除待发消息' : '已保存修改';
                    }),
                    deliver: (item) => run(
                      () => w.deliverMail(
                        widget.ticket,
                        s,
                        box,
                        item,
                        checkOnly: item.state == MailState.checking,
                        visible: () =>
                            current &&
                            ModalRoute.of(context)?.isCurrent == true,
                      ),
                    ),
                  ),
                  if (!box.damaged)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: !enabled || !w.canStoreMessage
                            ? null
                            : () => run(() async {
                                await w.storeMessage(widget.ticket, box);
                                return '已存入本机待发';
                              }),
                        child: const Text('将当前草稿存入待发'),
                      ),
                    ),
                  if (!box.damaged &&
                      (w.messageText.isNotEmpty || w.files.isNotEmpty) &&
                      !w.canStoreMessage)
                    const Text('只可存入默认模式的文字和引用。请检查指令、附件、技能、消息长度和待核对记录。'),
                ],
              ),
      );
      return widget.embedded
          ? content
          : Scaffold(
              appBar: AppBar(title: const Text('本机待发')),
              body: content,
            );
    },
  );
}

class _MailRow extends StatefulWidget {
  const _MailRow(this.item, this.controls, {required super.key});
  final LocalMessage item;
  final List<Widget> controls;
  @override
  State<_MailRow> createState() => _MailRowState();
}

class _MailRowState extends State<_MailRow> {
  bool open = false;
  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          expanded: open,
          button: true,
          child: InkWell(
            onTap: () => setState(() => open = !open),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: [
                  Icon(
                    open ? Icons.arrow_drop_down : Icons.arrow_right,
                    size: 20,
                  ),
                  Expanded(
                    child: Text(
                      item.text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (open) SelectableText(item.text),
        if (item.state != MailState.pending)
          Text(
            item.state == MailState.checking
                ? '发送结果待核对，不能编辑或重发。'
                : '未送达，重新存入后可手动发送。',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        Wrap(children: widget.controls),
        const Divider(height: 1),
      ],
    );
  }
}

class OutboxPanel extends StatefulWidget {
  const OutboxPanel(
    this.box, {
    super.key,
    required this.enabled,
    required this.change,
    this.deliver,
    this.move,
    this.canMove,
    this.canSend = false,
  });
  final Outbox box;
  final bool enabled, canSend;
  final Future<void> Function(LocalMessage, String?) change;
  final Future<void> Function(LocalMessage)? deliver, move;
  final bool Function(LocalMessage)? canMove;
  @override
  State<OutboxPanel> createState() => _PanelState();
}

class _PanelState extends State<OutboxPanel> {
  int index = 0;
  @override
  void didUpdateWidget(OutboxPanel old) {
    super.didUpdateWidget(old);
    final items = widget.box.items;
    if (items.length > old.box.items.length) {
      index = items.length - 1;
    } else if (index >= items.length) {
      index = items.isEmpty ? 0 : items.length - 1;
    }
  }

  Future<void> change(LocalMessage item, bool remove) async {
    final change = widget.change, box = widget.box;
    String? text;
    if (remove) {
      if (!await confirm(context, '移除本机待发消息？', '输入框里的草稿会保留。', '移除')) return;
    } else {
      text = await Navigator.push<String>(
        context,
        MaterialPageRoute(builder: (_) => _EditMail(item)),
      );
      if (text == null) return;
    }
    if (mounted && widget.enabled && widget.box == box) {
      await change(item, text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final box = widget.box, list = box.items;
    if (box.damaged) return const Text('本机待发记录无法读取，已保留原记录并暂停发送。');
    if (list.isEmpty) return const Text('没有本机待发消息');
    if (widget.move != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (i, row) in list.indexed)
            _MailRow(row, [
              if (row.state != MailState.checking) ...[
                TextButton(
                  onPressed: widget.enabled ? () => change(row, false) : null,
                  child: Text(row.state == MailState.failed ? '重新存入' : '编辑'),
                ),
                TextButton(
                  onPressed: widget.enabled && widget.canMove!(row)
                      ? () => widget.move!(row)
                      : null,
                  child: const Text('转入草稿'),
                ),
                TextButton(
                  onPressed: widget.enabled ? () => change(row, true) : null,
                  child: const Text('移除'),
                ),
              ],
              if (i == 0 &&
                  widget.deliver != null &&
                  row.state != MailState.failed)
                TextButton(
                  onPressed:
                      widget.enabled &&
                          (row.state == MailState.checking || widget.canSend)
                      ? () => widget.deliver!(row)
                      : null,
                  child: Text(
                    row.state == MailState.checking ? '核对回执' : '手动发送',
                  ),
                ),
            ], key: ValueKey(row.id)),
          const Text('仅保存在这台设备，按顺序手动发送。重连后不会自动发送。'),
        ],
      );
    }
    final item = list[index],
        checking = item.state == MailState.checking,
        failed = item.state == MailState.failed;
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Text(
                  '待发 ${index + 1} / ${list.length}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (index > 0)
                  TextButton(
                    onPressed: () => setState(() => index--),
                    child: const Text('上一条'),
                  ),
                if (index + 1 < list.length)
                  TextButton(
                    onPressed: () => setState(() => index++),
                    child: const Text('下一条'),
                  ),
              ],
            ),
            const Divider(),
            SelectableText(
              item.text,
              key: ValueKey(item.id),
              style: Theme.of(context).textTheme.bodyLarge,
            ),
            const SizedBox(height: 12),
            if (checking || failed)
              Text(
                checking ? '发送结果待核对，不能编辑或重发。' : '未送达，编辑并重新存入后可手动发送。',
                style: TextStyle(color: colors.error),
              ),
            if (index > 0) const Text('请先处理第一条待发消息。'),
            if (widget.deliver != null && index == 0 && !failed)
              FilledButton(
                onPressed: widget.enabled && (checking || widget.canSend)
                    ? () => widget.deliver!(item)
                    : null,
                child: Text(checking ? '核对回执' : '发送这条待发'),
              ),
            if (!checking)
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: widget.enabled
                        ? () => change(item, false)
                        : null,
                    child: const Text('编辑待发'),
                  ),
                  TextButton(
                    onPressed: widget.enabled ? () => change(item, true) : null,
                    child: Text('移除待发', style: TextStyle(color: colors.error)),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _EditMail extends StatefulWidget {
  const _EditMail(this.item);
  final LocalMessage item;
  @override
  State<_EditMail> createState() => _EditState();
}

class _EditState extends State<_EditMail> {
  late final editor = TextEditingController(text: widget.item.text);
  @override
  void dispose() {
    editor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dirty = editor.text != widget.item.text,
        valid = LocalMessage.valid(editor.text);
    final failed = widget.item.state == MailState.failed;
    return PopScope<String>(
      canPop: !dirty,
      onPopInvokedWithResult: (popped, _) async {
        if (!popped &&
            dirty &&
            await confirm(context, '放弃这次修改？', '原待发消息会保留。', '放弃修改') &&
            context.mounted) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('编辑待发')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(18),
            children: [
              TextField(
                controller: editor,
                autofocus: true,
                minLines: 3,
                maxLines: 10,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: '待发正文',
                  border: const OutlineInputBorder(),
                  errorText: valid ? null : '请输入非空文字，不支持指令，最多 100000 字符',
                  errorMaxLines: 5,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed: valid && (dirty || failed)
                        ? () => Navigator.pop(context, editor.text)
                        : null,
                    child: Text(failed ? '重新存入待发' : '保存修改'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.maybePop(context),
                    child: const Text('取消编辑'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
