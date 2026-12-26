import 'dart:async';
import 'dart:convert';
import 'answer_controls.dart' show noticeAnswer;
import 'composer.dart';
import 'input_choices.dart';
import 'outbox_page.dart';
import 'pending_action.dart';
import 'queue_journal.dart';
import 'side_chat.dart';
import 'slash_input.dart';
import 'package:flutter/material.dart';
import 'dialogs.dart';
import 'gateway.dart';
import 'message_queue.dart';
import 'workbench.dart';
import 'transport.dart';

enum MessageSection { queue, local, review }

Future<void> showMessageManager(
  BuildContext context,
  Workbench w,
  Snapshot snapshot,
  int ticket, {
  MessageSection section = MessageSection.queue,
}) async {
  if (w.generation != ticket ||
      !w.connected ||
      w.view?.binding != snapshot.binding ||
      w.suspended ||
      w.pickerPaused ||
      w.busy ||
      w.projectBusy) {
    return;
  }
  if (!snapshot.rootWriter || w.view?.rootWriter != true) {
    if (section == MessageSection.local &&
        (snapshot.writable || w.outbox.occupied)) {
      await showOutbox(context, w);
    }
    return;
  }
  FocusScope.of(context).unfocus();
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => QueuePage(w, snapshot, ticket, section: section),
    ),
  );
}

class QueuePage extends StatefulWidget {
  const QueuePage(
    this.w,
    this.snapshot,
    this.ticket, {
    this.section = MessageSection.queue,
    super.key,
  }) : resumedSide = null,
       reader = null,
       shown = null;
  QueuePage.side(SideReader side, SideView view, {this.resumedSide, super.key})
    : section = MessageSection.queue,
      reader = side,
      shown = view,
      w = side.w,
      snapshot = side.space.root,
      ticket = side.space.ticket;
  final MessageSection section;
  final ValueNotifier<SideReader?>? resumedSide;
  final SideReader? reader;
  final SideView? shown;
  final Workbench w;
  final Snapshot snapshot;
  final int ticket;
  @override
  State<QueuePage> createState() => _QueuePageState();
}

class _QueuePageState extends State<QueuePage> with WidgetsBindingObserver {
  // A native queue can change without a gateway ledger revision. Observe
  // only the visible, idle page. Never run the journal/receipt path here.
  late SideReader? activeSide = widget.reader;
  late SideView? shownSide = widget.shown;
  late int activeTicket = widget.ticket;
  late Snapshot activeSnapshot = widget.snapshot;
  late final String originalKey;
  late MessageSection section = widget.section;
  bool get switchingAllowed =>
      current &&
      !editing &&
      !loading &&
      !saving &&
      !submitting &&
      !w.busy &&
      !w.projectBusy;
  void selectSection(MessageSection next) {
    if (!switchingAllowed || next == section) return;
    stopObservation();
    setState(() {
      section = next;
      reviewedMarker = reviewedStatus = null;
      note = '';
    });
    if (next != MessageSection.local) load();
  }

  void resumeQueue() {
    if (activeTicket == w.generation ||
        !w.resumedTarget(originalKey) ||
        (activeSide == null && w.view?.rootWriter != true) ||
        submitting ||
        saving) {
      return;
    }
    if (activeSide != null) {
      final child = widget.resumedSide?.value, fresh = child?.view;
      if (child == null ||
          !child.current ||
          child.invalid ||
          fresh == null ||
          !fresh.grant('queueVersion') ||
          fresh.account != shownSide?.account ||
          fresh.snapshot.binding != shownSide?.snapshot.binding ||
          child.thread.temporary != activeSide!.thread.temporary ||
          child.key != activeSide!.key) {
        return;
      }
      activeSide = child;
      shownSide = fresh;
    }
    activeSnapshot = w.view!;
    activeTicket = w.generation;
    reviewedMarker = reviewedStatus = null;
    foregroundRevision++;
    missed = true;
    if (section != MessageSection.local && (loading || page == null)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && current) load();
      });
    }
  }

  Timer? poll;
  ModalRoute<dynamic>? route;
  bool foreground = true, visible = false, moving = false, observing = false;
  bool interrupted = false, missed = false;
  int observation = 0;

  bool get eligible =>
      mounted &&
      section == MessageSection.queue &&
      current &&
      foreground &&
      visible &&
      route?.isCurrent == true &&
      !w.pickerPaused &&
      !w.suspended &&
      !loading &&
      !saving &&
      !submitting &&
      !dirty &&
      !editing &&
      !w.busy &&
      !w.projectBusy &&
      page != null;

  // Returning to a visible page warrants one read for any queue. Only
  // desktop queues on persistent sessions need a periodic follow-up.
  bool get periodic =>
      activeSide?.thread.temporary != true && page?.tracksDesktop == true;

  bool get permitted => activeSide == null
      ? w.view?.rootWriter == true
      : activeSide!.view?.grant('queueVersion') == true &&
            !activeSide!.invalid &&
            activeSide!.view?.proof == shownSide?.proof;

  bool accessLost(Object error) =>
      error is QueueTargetChanged ||
      error is GatewayHttpFailure &&
          (error.denied || error.status == 404 || error.status == 410);

  bool denied = false;
  void conceal() {
    stopObservation();
    page = null;
    interrupted = false;
    denied = true;
    reviewedMarker = reviewedStatus = null;
    note = '无法确认原会话的队列权限，请刷新核对';
  }

  void stopObservation({bool catchUp = false}) {
    observation++;
    poll?.cancel();
    poll = null;
    missed = catchUp;
  }

  void syncObservation() {
    if (!eligible) {
      if (poll != null || observing) stopObservation(catchUp: true);
      return;
    }
    if (!missed && !periodic) return;
    if (moving || observing || poll != null) return;
    poll = Timer(
      missed ? const Duration(milliseconds: 180) : const Duration(seconds: 15),
      observe,
    );
  }

  Future<void> observe() async {
    poll = null;
    if (!eligible || moving) {
      missed = true;
      return;
    }
    missed = false;
    observing = true;
    final epoch = observation, old = page!;
    bool valid() =>
        mounted &&
        observation == epoch &&
        identical(page, old) &&
        eligible &&
        !moving;
    try {
      final side = activeSide;
      final next = side == null
          ? await w.loadQueue(activeSnapshot, activeTicket, observing: valid)
          : await side.loadQueue(shownSide!, observing: valid);
      if (!valid()) return;
      if (interrupted || next.fingerprint != old.fingerprint) {
        setState(() {
          interrupted = false;
          if (next.fingerprint != old.fingerprint) page = next;
        });
      }
    } catch (error) {
      if (!valid()) return;
      if (accessLost(error)) {
        setState(conceal);
      } else if (!interrupted) {
        setState(() => interrupted = true);
      }
    } finally {
      observing = false;
      if (mounted) syncObservation();
    }
  }

  void movement() {
    final value =
        scroll.hasClients && scroll.position.isScrollingNotifier.value;
    if (value == moving) return;
    moving = value;
    if (moving && observing) stopObservation(catchUp: true);
    if (!moving) syncObservation();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    route = ModalRoute.of(context);
    final shown = route?.isCurrent == true;
    if (visible != shown) {
      visible = shown;
      if (!shown) stopObservation(catchUp: true);
      syncObservation();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (!foreground) {
      foregroundRevision++;
      reviewedMarker = reviewedStatus = null;
      stopObservation(catchUp: true);
      if (mounted) setState(() {});
    }
    syncObservation();
  }

  Workbench get w => widget.w;
  bool get current =>
      permitted &&
      (activeSide?.current ?? true) &&
      (activeSide == null ||
          activeSide?.view?.snapshot.binding == shownSide?.snapshot.binding) &&
      w.generation == activeTicket &&
      w.view?.binding == activeSnapshot.binding &&
      w.connected;
  late final QueueJournal journal;
  bool saving = false, dirty = false, submitting = false;
  Future<void>? flushing;
  String localText = '';
  int editEpoch = 0;
  bool get editing => journal.active;
  bool get canEdit =>
      !saving &&
      current &&
      !locked &&
      !loading &&
      !submitting &&
      page != null &&
      journal.target(page!) != null;
  bool get tooLong => localText.runes.length > 100000;

  Future<void> begin(QueueItem row) async {
    if (!current || editing || locked || loading || page == null) return;
    stopObservation();
    setState(() => loading = true);
    try {
      await journal.begin(page!, row);
      if (!mounted || !current) return;
      localText = journal.text;
      editEpoch++;
      note = '';
      if (scroll.hasClients) scroll.jumpTo(0);
    } catch (_) {
      note = '无法保存独立编辑记录，请刷新核对';
    } finally {
      if (mounted) {
        setState(() => loading = false);
        syncObservation();
      }
    }
  }

  void input(String value) {
    if (!canEdit) return;
    setState(() {
      localText = value;
      dirty = value != journal.text || flushing != null;
      note = '';
    });
    if (!tooLong && dirty) flush();
  }

  Future<void> flush() => flushing ??= _drain().whenComplete(() {
    flushing = null;
    if (mounted) setState(() {});
  });
  Future<void> _drain() async {
    try {
      while (mounted && current && dirty && !tooLong) {
        final value = localText;
        await journal.save(value);
        dirty = localText != value;
      }
    } catch (_) {
      note = '本机未保存，请复制保留修改';
    }
  }

  Future<void> leave() async {
    if (submitting || saving) return;
    setState(() => saving = true);
    await flush();
    if (!mounted) return;
    if (dirty &&
        !await confirm(
          context,
          '还有未保存的修改',
          '离开会丢失尚未保存的修改，可以返回复制正文。',
          '放弃并离开',
        )) {
      if (mounted) setState(() => saving = false);
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> discard() async {
    if (!mounted || !current || submitting || loading || saving) return;
    if (!await confirm(context, '结束编辑？', '只清除本机的编辑记录，不会撤回或重发消息。', '结束编辑') ||
        !mounted ||
        !current) {
      return;
    }
    setState(() => saving = true);
    try {
      await flushing;
      await journal.discard();
      dirty = false;
      note = '';
    } catch (_) {
      note = '记录已变化，请核对本机修改';
    } finally {
      if (mounted) {
        setState(() => saving = false);
        syncObservation();
      }
    }
  }

  Future<void> submit() async {
    if (!canEdit || saving || tooLong) return;
    final old = page!, row = journal.target(page!)!, value = localText;
    if (value == row.text || value.trim().isEmpty && row.attachments.isEmpty) {
      return;
    }
    setState(() => submitting = true);
    try {
      await flush();
      if (!mounted || !current || dirty || locked || page != old) return;
      final token = uuid.v4();
      await journal.save(value, reserve: token);
      if (!mounted || !current) return;
      final side = activeSide;
      if (side != null) {
        await side.changeQueue(
          shownSide!,
          old,
          row,
          'edit',
          text: value,
          editId: token,
        );
      } else {
        await w.changeQueue(
          activeSnapshot,
          activeTicket,
          old,
          row,
          'edit',
          text: value,
          editId: token,
        );
      }
      if (!mounted || !current) return;
      await journal.discard();
      note = '已更新队列';
    } catch (_) {
      note = journal.uncertain ? '编辑结果待核对，刷新不会重发' : '本机未保存，请复制保留修改';
    } finally {
      if (mounted) setState(() => submitting = false);
    }
    if (mounted && current && !dirty) await load(note);
  }

  Widget editor() {
    final row = page == null ? null : journal.target(page!);
    final ready = canEdit && !saving;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('编辑排队消息', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          TextFormField(
            key: ValueKey(editEpoch),
            initialValue: localText,
            readOnly: !ready,
            minLines: 2,
            maxLines: 8,
            onChanged: input,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              helperMaxLines: 4,
              errorText: tooLong ? '超过 10 万字，请缩短后保存' : null,
              helperText: journal.uncertain
                  ? '修改结果待确认，仅可核对或复制'
                  : row == null
                  ? '原消息已变化，修改已保留'
                  : dirty
                  ? '尚未保存'
                  : journal.temporary
                  ? '临时侧聊仅在内存保留修改'
                  : '修改已保存在本机，附件保持不变',
            ),
          ),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              TextButton(
                onPressed: loading || submitting || saving ? null : discard,
                child: const Text('结束编辑'),
              ),
              if (row != null)
                FilledButton(
                  onPressed:
                      !ready ||
                          tooLong ||
                          localText == row.text ||
                          localText.trim().isEmpty && row.attachments.isEmpty
                      ? null
                      : submit,
                  child: const Text('保存到队列'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  late final scroll = ScrollController(
    onAttach: (p) => p.isScrollingNotifier.addListener(movement),
    onDetach: (p) {
      p.isScrollingNotifier.removeListener(movement);
      moving = false;
    },
  );
  @override
  void dispose() {
    stopObservation();
    WidgetsBinding.instance.removeObserver(this);
    widget.resumedSide?.removeListener(resumeChildQueue);
    w.removeListener(resumeQueue);
    w.removeListener(syncObservation);
    scroll.dispose();
    super.dispose();
  }

  MessageQueue? page;
  bool loading = true;
  String? sideMarker;
  bool get locked => w.pending.isNotEmpty || sideMarker != null;
  String? get localMarker {
    final side = activeSide;
    if (side == null) return w.canCheckMessage ? w.pending : null;
    final token = sideMarker;
    return token != null && side.canCheck(token) ? token : null;
  }

  String? reviewedMarker, reviewedStatus;
  int foregroundRevision = 0;
  Future<void> review(String marker, {String? ignoreStatus}) async {
    final revision = foregroundRevision;
    bool valid() =>
        mounted &&
        current &&
        foreground &&
        revision == foregroundRevision &&
        route?.isCurrent == true &&
        !editing &&
        localMarker == marker &&
        page != null;
    if (!valid() || loading || w.busy || w.projectBusy) return;
    if (ignoreStatus != null) {
      if (reviewedMarker != marker ||
          reviewedStatus != ignoreStatus ||
          !await details(
            '忽略这条本机记录？',
            '${queueReceiptLabels[ignoreStatus]}。只移除此设备的记录，保留草稿。不会撤回或重发，请勿重复发送。',
            action: '忽略记录',
            stillValid: () =>
                localMarker == marker &&
                reviewedMarker == marker &&
                reviewedStatus == ignoreStatus,
          ) ||
          !valid() ||
          loading ||
          reviewedMarker != marker ||
          reviewedStatus != ignoreStatus) {
        return;
      }
    }
    stopObservation();
    setState(() {
      loading = true;
      reviewedMarker = reviewedStatus = null;
      note = '';
    });
    try {
      final side = activeSide;
      final result = side == null
          ? await w.reviewLocalMessage(
              activeSnapshot,
              activeTicket,
              marker,
              valid,
              ignoreStatus: ignoreStatus,
            )
          : await side.reviewLocalMessage(
              shownSide!,
              marker,
              valid,
              ignoreStatus: ignoreStatus,
            );
      if (!mounted || !current) return;
      if (ignoreStatus != null) {
        sideMarker = null;
        note = '已忽略这条本机记录，草稿已保留';
      } else if (valid()) {
        reviewedMarker = marker;
        reviewedStatus = result;
      }
    } catch (error) {
      if (valid() && accessLost(error)) {
        conceal();
      } else if (mounted && current) {
        note = '未能确认本机记录，请刷新核对。不会重发。';
      }
    } finally {
      if (mounted) {
        setState(() => loading = false);
        syncObservation();
      }
    }
  }

  Future<bool> details(
    String title,
    String text, {
    String? action,
    bool Function()? stillValid,
  }) async {
    final original = page, generation = w.generation;
    bool valid() =>
        generation == w.generation &&
        mounted &&
        current &&
        !denied &&
        !loading &&
        page == original &&
        (stillValid?.call() ?? true);
    if (!valid()) return false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => ListenableBuilder(
        listenable: w,
        builder: (_, _) {
          final available = valid();
          return AlertDialog(
            scrollable: true,
            title: Text(available ? title : '原内容已失效'),
            content: !available
                ? null
                : action == null
                ? SelectableText(text)
                : Text(text),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(action == null || !available ? '关闭' : '取消'),
              ),
              if (available && action != null)
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, valid()),
                  child: Text(action),
                ),
            ],
          );
        },
      ),
    );
    return accepted == true && valid();
  }

  Widget localReceipt(String marker) {
    final side = activeSide;
    final text = side == null ? w.messageText : side.messageText;
    final status = reviewedMarker == marker ? reviewedStatus : null;
    final disabled = loading || w.busy || w.projectBusy || editing;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('本机待核对', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          Text('当前草稿', style: Theme.of(context).textTheme.labelMedium),
          if (text.isEmpty)
            const Text('无文字草稿')
          else ...[
            Text(text, maxLines: 3, overflow: TextOverflow.ellipsis),
            TextButton(
              onPressed: () => details(
                '当前草稿',
                text,
                stillValid: () =>
                    localMarker == marker &&
                    (side == null ? w.messageText : side.messageText) == text,
              ),
              child: const Text('查看全文'),
            ),
          ],
          if (status != null)
            Semantics(
              liveRegion: true,
              child: Text(queueReceiptLabels[status]!),
            ),
          if (!editing)
            Wrap(
              children: [
                TextButton.icon(
                  onPressed: disabled ? null : () => review(marker),
                  icon: const Icon(Icons.fact_check_outlined),
                  label: const Text('核对回执'),
                ),
                if (status != null)
                  TextButton(
                    onPressed: disabled
                        ? null
                        : () => review(marker, ignoreStatus: status),
                    child: const Text('忽略本机记录'),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  void resumeChildQueue() {
    if (!mounted) return;
    setState(resumeQueue);
    syncObservation();
  }

  String note = '';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    originalKey = w.draftKey;
    widget.resumedSide?.addListener(resumeChildQueue);
    w.addListener(resumeQueue);
    w.addListener(syncObservation);
    final state = WidgetsBinding.instance.lifecycleState;
    foreground = state == null || state == AppLifecycleState.resumed;
    final side = activeSide;
    journal = QueueJournal(
      w,
      side == null
          ? w.draftKey
          : side.thread.temporary
          ? side.key
          : jsonEncode([side.key, shownSide!.snapshot.binding]),
      side?.thread.temporary == true,
      () => mounted && current,
    );
    if (section == MessageSection.local) {
      loading = false;
    } else {
      load();
    }
  }

  Future<void> load([String notice = '']) async {
    final generation = w.generation;
    stopObservation();
    setState(() {
      loading = true;
      reviewedMarker = reviewedStatus = null;
      note = notice;
    });
    MessageQueue? result;
    try {
      await journal.restore();
      if (!mounted || !current || generation != w.generation) return;
      localText = journal.text;
      if (editing) section = MessageSection.queue;
      editEpoch++;
      final side = activeSide;
      if (side == null) {
        result = await w.loadQueue(
          activeSnapshot,
          activeTicket,
          receipt: journal.uncertain ? journal.id : '',
        );
      } else {
        result = await side.loadQueue(
          shownSide!,
          receipt: journal.uncertain ? journal.id : '',
        );
        sideMarker = await side.space.pending(side.key);
      }
      if (!mounted || !current || generation != w.generation) return;
      if (journal.applied(result)) {
        await journal.discard();
        notice = '已核对原消息的修改';
      }
      denied = false;
    } catch (error) {
      if (generation != w.generation) return;
      result = null;
      if (accessLost(error)) conceal();
      notice = denied ? '无法确认原会话的队列权限，请刷新核对' : '暂时无法核对队列，请刷新';
    }
    if (mounted) {
      setState(() {
        interrupted = false;
        page = result;
        loading = false;
        note = notice;
      });
      syncObservation();
    }
  }

  Future<void> change(QueueItem item, String op) async {
    final old = page;
    if (old == null ||
        editing ||
        saving ||
        submitting ||
        loading ||
        !current ||
        locked) {
      return;
    }
    if (op == 'edit') {
      await begin(item);
      return;
    }
    if (op == 'withdraw' || op == 'ignore') {
      final withdraw = op == 'withdraw';
      if (!await details(
        withdraw ? '撤回排队消息？' : '忽略未确认记录？',
        '${item.summary}\n\n${withdraw ? '从等待队列移除这条消息。' : '忽略不会撤销已经执行的操作，也不会重新发送。'}',
        action: withdraw ? '撤回' : '忽略记录',
      )) {
        return;
      }
    }
    if (!mounted || !current || page != old || loading || locked || editing) {
      return;
    }
    stopObservation();
    setState(() => loading = true);
    String notice = '';
    try {
      final side = activeSide;
      if (side != null) {
        await side.changeQueue(shownSide!, old, item, op);
      } else {
        await w.changeQueue(activeSnapshot, activeTicket, old, item, op);
      }
    } catch (e) {
      notice = e is StateError ? e.message : '操作未确认，请核对队列';
    }
    if (mounted && current) await load(notice);
  }

  Widget item(QueueItem row, int index) {
    final data = page!, caps = data.capabilities;
    final actions = <String, String>{
      if (row.kind == 'queued') ...{
        if (caps['edit'] == true) 'edit': '编辑',
        if (caps['reorder'] == true && index > 0) 'up': '上移',
        if (caps['reorder'] == true && index + 1 < data.queued.length)
          'down': '下移',
        if (caps['withdraw'] == true) 'withdraw': '撤回',
      },
      if (row.kind == 'unknown') 'ignore': '忽略记录',
    };
    final enabled =
        !editing && !loading && !w.busy && !w.projectBusy && !locked;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            minTileHeight: 44,
            contentPadding: EdgeInsets.zero,
            horizontalTitleGap: 0,
            minLeadingWidth: 20,
            leading: const Icon(Icons.arrow_right, size: 20),
            title: Text(
              row.summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: row.attachments.isEmpty
                ? null
                : Text(row.attachments.join(' · ')),
            onTap: () => details(
              row.kind == 'desktop' ? '桌面排队消息' : '消息详情',
              [row.text, ...row.attachments].join('\n'),
            ),
          ),
          if (actions.isNotEmpty)
            Wrap(
              children: [
                for (final action in actions.entries)
                  TextButton(
                    key: ValueKey((row.kind, index, action.key)),
                    onPressed: enabled ? () => change(row, action.key) : null,
                    child: Text(action.value),
                  ),
              ],
            ),
          const Divider(height: 1),
        ],
      ),
    );
  }

  Widget pendingReview() {
    final marker = localMarker;
    if (marker != null && page != null) return localReceipt(marker);
    final kind = w.pendingAction;
    return ListTile(
      title: Text(kind.title),
      subtitle: Text(kind.note),
      onTap: w.busy || w.projectBusy || loading
          ? null
          : () => inspectPending(context, w, queueShown: true),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: w,
    builder: (context, _) {
      final data = page;
      final checking =
          w.recovering ||
          widget.resumedSide != null &&
              w.resumedTarget(originalKey) &&
              widget.resumedSide!.value?.current != true;
      Widget header(String title) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 4),
        child: Text(title, style: Theme.of(context).textTheme.titleSmall),
      );
      return PopScope(
        canPop: !current || !dirty && !saving && !submitting,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) leave();
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(activeSide == null ? '消息管理' : '侧聊消息队列'),
            actions: [
              if (section != MessageSection.local)
                IconButton(
                  tooltip: '刷新队列',
                  onPressed: !current || loading || saving || submitting
                      ? null
                      : () async {
                          if (dirty) {
                            setState(() => saving = true);
                            await flush();
                            if (!mounted) return;
                            setState(() => saving = false);
                            if (dirty) return;
                          }
                          if (current) await load();
                        },
                  icon: const Icon(Icons.refresh),
                ),
            ],
          ),
          body: Visibility(
            visible: current || !checking,
            maintainState: true,
            child: !current && !checking
                ? const Center(child: Text('已离开原会话'))
                : SafeArea(
                    child: Column(
                      children: [
                        if (activeSide == null)
                          InputChoices(
                            const {
                              MessageSection.queue: '网关待发送',
                              MessageSection.local: '本机待发',
                              MessageSection.review: '待核对',
                            },
                            section,
                            switchingAllowed ? selectSection : null,
                          ),
                        Expanded(
                          child: section == MessageSection.local
                              ? OutboxBody(
                                  w,
                                  activeTicket,
                                  originalKey,
                                  embedded: true,
                                )
                              : ListView(
                                  controller: scroll,
                                  children: [
                                    if (loading)
                                      const LinearProgressIndicator(),
                                    if (note.isNotEmpty)
                                      ListTile(title: Text(note)),
                                    if (interrupted && !editing)
                                      ListTile(
                                        leading: const Icon(
                                          Icons.sync_problem_outlined,
                                        ),
                                        title: const Text('队列更新中断，正在显示上次结果'),
                                        subtitle: Text(
                                          periodic
                                              ? '可手动刷新，稍后也会自动重试'
                                              : '请手动刷新队列',
                                        ),
                                      ),
                                    if (!denied && editing) editor(),
                                    if (activeSide?.thread.temporary == true)
                                      const ListTile(
                                        title: Text('临时队列随侧聊结束或网关重启而清除。'),
                                      ),
                                    if (section == MessageSection.review) ...[
                                      if (!denied && w.pending.isNotEmpty)
                                        pendingReview(),
                                      if (data != null && !denied) ...[
                                        if (w.pending.isEmpty &&
                                            data.unknown.isEmpty)
                                          const ListTile(
                                            title: Text('没有待核对记录'),
                                          ),
                                        for (final (i, row)
                                            in data.unknown.indexed)
                                          item(row, i),
                                      ],
                                    ] else ...[
                                      if (activeSide != null &&
                                          data != null &&
                                          localMarker != null)
                                        localReceipt(localMarker!)
                                      else if (!denied && locked)
                                        ListTile(
                                          leading: const Icon(
                                            Icons.info_outline,
                                          ),
                                          title: const Text('上次操作待核对，暂时只能查看'),
                                          trailing:
                                              activeSide != null ||
                                                  localMarker == null ||
                                                  w.messageText.isEmpty ||
                                                  denied ||
                                                  data == null
                                              ? null
                                              : TextButton(
                                                  onPressed: () {
                                                    final marker = localMarker;
                                                    final text = w.messageText;
                                                    details(
                                                      '当前草稿',
                                                      text,
                                                      stillValid: () =>
                                                          marker ==
                                                              localMarker &&
                                                          text == w.messageText,
                                                    );
                                                  },
                                                  child: const Text('查看全文'),
                                                ),
                                          onTap:
                                              activeSide == null &&
                                                  switchingAllowed
                                              ? () => selectSection(
                                                  MessageSection.review,
                                                )
                                              : null,
                                        ),
                                      if (data != null) ...[
                                        header('等待发送 · ${data.queued.length}'),
                                        if (data.queued.isEmpty)
                                          const ListTile(title: Text('没有排队消息')),
                                        for (final (i, row)
                                            in data.queued.indexed)
                                          item(row, i),
                                        if (data.queued.isNotEmpty)
                                          const Padding(
                                            padding: EdgeInsets.symmetric(
                                              horizontal: 18,
                                              vertical: 8,
                                            ),
                                            child: Text('当前任务结束后按顺序处理。'),
                                          ),
                                        if (activeSide != null &&
                                            data.unknown.isNotEmpty) ...[
                                          header('发送结果待确认'),
                                          for (final (i, row)
                                              in data.unknown.indexed)
                                            item(row, i),
                                        ],
                                        if (data.desktopUnavailable)
                                          const ListTile(
                                            title: Text('桌面队列暂时不可用'),
                                          ),
                                        if (data.desktop.isNotEmpty)
                                          header('桌面队列 · 只读'),
                                        for (final (i, row)
                                            in data.desktop.indexed)
                                          item(row, i),
                                      ],
                                    ],
                                  ],
                                ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      );
    },
  );
}

/// The original task and draft own both the menu and its confirmation.
/// A resumed connection or a changed draft cannot inherit a pending selection.
bool canOfferLiveSend(Workbench w, Snapshot s) =>
    s.active &&
    w.writePermit != null &&
    !w.picking &&
    w.view?.proof == s.proof &&
    !SlashInput(w.draft).reserved &&
    w.readyDraft &&
    s.liveModes(w.composition).isNotEmpty;

Future<void> chooseLiveSend(
  BuildContext context,
  Workbench w,
  Snapshot s,
) async {
  if (!canOfferLiveSend(w, s)) return;
  final permit = w.writePermit,
      ticket = w.generation,
      text = w.draft,
      quotes = w.quotes,
      files = w.files,
      option = w.composition,
      outbox = w.outbox,
      modes = s.liveModes(w.composition);
  bool current() =>
      context.mounted &&
      permit != null &&
      w.writePermit == permit &&
      w.generation == ticket &&
      text == w.draft &&
      quotes == w.quotes &&
      files == w.files &&
      option == w.composition &&
      outbox == w.outbox &&
      canOfferLiveSend(w, s);
  if (!current()) return;
  final local = w.canStoreMessage;
  final mode = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) => ActionSheet('发送方式', [
      if (modes.contains('steer'))
        sheetChoice(ctx, 'steer', Icons.arrow_upward_rounded, '引导当前任务'),
      if (modes.contains('queue'))
        sheetChoice(ctx, 'queue', Icons.forum_outlined, '加入消息队列'),
      if (local) sheetChoice(ctx, 'local', Icons.outbox_outlined, '存入待发'),
    ]),
  );
  if (mode == null || !context.mounted || !current()) return;
  if (mode == 'local') {
    if (!local || !w.canStoreMessage) return;
    try {
      await w.storeMessage(ticket, outbox);
    } catch (_) {
      if (context.mounted && w.writePermit == permit) {
        noticeAnswer(context, '存入结果待核对，请查看本机待发');
      }
    }
    return;
  }
  if (!modes.contains(mode)) return;
  final queue = mode == 'queue';
  if (!await confirm(
    context,
    queue ? '加入队列？' : '补充当前任务？',
    queue ? '当前任务结束后将按顺序发送。' : '发送给当前正在执行的任务，可能改变它接下来的操作。',
    queue ? '加入队列' : '立即补充',
  )) {
    return;
  }
  if (current() && w.view!.liveModes(option).contains(mode)) {
    await w.act(s, mode);
  }
}

class PendingActionBar extends StatelessWidget {
  const PendingActionBar(this.w, this.s, {super.key});
  final Workbench w;
  final Snapshot s;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final action = w.pendingAction;
    final ticket = w.generation;
    final blocked =
        w.busy ||
        w.projectBusy ||
        w.onlineActionsPaused ||
        w.pickerPaused ||
        w.suspended;
    final message = w.canCheckMessage;
    final label = switch (action) {
      PendingAction.stop => '核对任务',
      PendingAction.approval || PendingAction.approvalMismatch => '核对原请求',
      PendingAction.send when message => '核对回执',
      _ => '核对操作',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        child: _PendingLayout(
          title: Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Semantics(
              liveRegion: true,
              child: Text(
                action.title,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: blocked ? null : () => inspectPending(context, w),
              child: Text(label),
            ),
            if (s.rootWriter)
              TextButton(
                onPressed: blocked
                    ? null
                    : () => showMessageManager(context, w, s, ticket),
                child: const Text('查看队列'),
              ),
          ],
        ),
      ),
    );
  }
}

class _PendingLayout extends StatelessWidget {
  const _PendingLayout({required this.title, required this.actions});
  final Widget title;
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final large = MediaQuery.textScalerOf(context).scale(14) > 18;
      if (large || constraints.maxWidth < 320) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            title,
            Wrap(children: actions),
          ],
        );
      }
      return Row(
        children: [
          Expanded(child: title),
          ...actions,
        ],
      );
    },
  );
}

Future<void> inspectPending(
  BuildContext context,
  Workbench w, {
  bool queueShown = false,
}) async {
  final ticket = w.generation, marker = w.pending;
  final shown = w.view;
  final action = w.pendingAction;
  bool current() =>
      context.mounted &&
      ticket == w.generation &&
      shown != null &&
      w.view?.binding == shown.binding &&
      marker.isNotEmpty &&
      marker == w.pending &&
      !w.busy &&
      !w.projectBusy &&
      w.connected &&
      !w.pickerPaused &&
      !w.suspended &&
      !w.onlineActionsPaused;
  if (!current()) return;
  String note = action.note;
  if (w.canCheckMessage) {
    try {
      note = await w.checkMessage();
    } catch (_) {
      note = '暂时无法查询回执，请核对原会话。';
    }
    if (!context.mounted || ticket != w.generation) return;
    if (w.pending.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(note)));
      return;
    }
  }
  if (!queueShown &&
      action == PendingAction.queue &&
      context.mounted &&
      current() &&
      shown!.rootWriter) {
    await showMessageManager(context, w, shown, ticket);
  }
  if (!context.mounted || !current()) return;
  if (await confirm(
        context,
        action.title,
        '$note\n确认后仅解除本机锁定，不会重发。请先核对，再解除锁定。',
        '已核对',
      ) &&
      current()) {
    try {
      await w.acknowledge();
    } catch (_) {
      if (context.mounted && ticket == w.generation) {
        noticeAnswer(context, '原操作记录已变化，请重新核对。');
      }
    }
  }
}
