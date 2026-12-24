import 'chat_timeline.dart';
import 'timeline_gap.dart';
import 'question_button.dart';
import 'question_forms.dart';
import 'search_controls.dart';
import 'search_mark.dart';
import 'message_paths.dart';
import 'reply_badge.dart';
import 'timing.dart';
import 'workbench.dart' show LaunchReading, ReadingRecovery;
import 'message_header.dart';
import 'dart:io' show SocketException;
import 'model_picker.dart';
import 'slash_input.dart';
import 'command_bar.dart';
import 'body_reader.dart';
import 'inline_body.dart';
import 'live_text.dart';
import 'follow_physics.dart';
import 'message_search.dart';
import 'reading_position.dart';
import 'side_position.dart';
import 'turn_page.dart';
import 'answer_controls.dart';
import 'queue_page.dart';
import 'documents.dart';
import 'history_image.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'conversation.dart';
import 'dialogs.dart';
import 'details.dart';
import 'reading.dart';
import 'inline_process.dart';
import 'turn_folding.dart';
import 'quote_bar.dart';
import 'side_chat.dart';
import 'draft_cursor.dart';
import 'transport.dart';

String _error(Object e) => e is StateError ? e.message : '暂时无法核对侧聊，请刷新重试';
Future<bool> _ack(
  BuildContext context,
  SideSpace space,
  String key,
  String marker,
) async {
  if (!await confirm(
    context,
    '已核对上次操作？',
    '请在电脑上确认实际结果。解除锁定会保留草稿，不会重新发送。',
    '已核对',
  )) {
    return false;
  }
  await space.acknowledge(key, marker);
  return true;
}

class SidePage extends StatefulWidget {
  const SidePage(this.space, {super.key});
  final SideSpace space;
  @override
  State<SidePage> createState() => _SidePageState();
}

class _SidePageState extends State<SidePage> with WidgetsBindingObserver {
  late SideSpace space = widget.space;
  ModalRoute<dynamic>? route;
  bool foreground = true, visible = false, changing = false;
  bool requested = false, observing = false, live = false;
  int epoch = 0, retries = 0, frames = 0;
  bool firstVisit = true;
  SideReader? checking;
  StreamSubscription<void>? feed;
  Timer? coalesce, retry;

  bool get presented =>
      mounted &&
      foreground &&
      visible &&
      route?.isCurrent == true &&
      space.current;
  bool get idle =>
      presented && !changing && !space.w.projectBusy && !space.w.busy;

  void withdraw() {
    ++epoch;
    checking?.closed = true;
    checking = null;
    feed?.cancel();
    feed = null;
    coalesce?.cancel();
    retry?.cancel();
    coalesce = retry = null;
    loading = observing = requested = live = false;
    retries = frames = 0;
  }

  void updateVisibility() {
    final shown = foreground && route?.isCurrent == true && space.current;
    if (visible == shown) return;
    visible = shown;
    withdraw();
    if (!shown) return;
    final ticket = epoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (ticket == epoch && presented && !changing) load();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    route = ModalRoute.of(context);
    updateVisibility();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    updateVisibility();
    if (mounted && foreground) setState(() {});
  }

  void listen() {
    if (!presented || !live || feed != null || retry != null) return;
    final ticket = epoch;
    frames = 0;
    void ended([Object? reason]) {
      if (ticket != epoch || !presented) return;
      feed = null;
      if (reason is GatewayHttpFailure && reason.denied) {
        withdraw();
        setState(() {
          directory = null;
          pending = null;
          error = '侧聊列表访问已失效，请重新核对';
        });
        return;
      }
      if (retries++ == 0) {
        retry = Timer(const Duration(milliseconds: 250), () {
          retry = null;
          if (ticket == epoch && presented) queueRefresh();
        });
      } else {
        live = false;
        setState(() => error = '侧聊更新已中断，请刷新重试');
      }
    }

    feed = space.directoryChanges().listen(
      (_) {
        if (ticket != epoch || !presented) return;
        if (++frames > 1) retries = 0;
        queueRefresh();
      },
      onError: (Object error) => ended(error),
      onDone: ended,
      cancelOnError: true,
    );
  }

  void queueRefresh() {
    if (!presented) return;
    requested = true;
    if (!idle || observing || loading || coalesce != null) return;
    coalesce = Timer(const Duration(milliseconds: 140), () {
      coalesce = null;
      if (idle && requested && !observing && !loading) load(silent: true);
    });
  }

  bool paused = false;
  void lifecycle() {
    final w = space.w;
    if (w.suspended && !space.closed) paused = true;
    if (!paused || !w.connected || w.view == null) {
      updateVisibility();
      if (requested && idle) queueRefresh();
      return;
    }
    paused = false;
    if (w.scope != space.scope ||
        w.view!.binding != space.root.binding ||
        !w.view!.canListSides) {
      return;
    }
    space.closed = true;
    space = SideSpace(w);
    changing = false;
    pending = null;
    updateVisibility();
  }

  SideDirectory? directory;
  bool loading = false;
  String error = '';
  String? pending;
  @override
  void initState() {
    super.initState();
    space.w.addListener(lifecycle);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    withdraw();
    space.w.removeListener(lifecycle);
    space.closed = true;
    super.dispose();
  }

  Future<void> load({bool silent = false}) async {
    if (!presented || loading || changing) return;
    if (silent) {
      if (!idle || observing) return;
      observing = true;
    } else {
      withdraw();
      setState(() {
        loading = true;
        error = '';
      });
    }
    requested = false;
    final ticket = epoch, target = space;
    final restore = firstVisit
        ? target.w.sideReturns.take(target.scope, target.root)
        : null;
    firstVisit = false;
    bool current() => ticket == epoch && space == target && presented;
    try {
      var supported = false;
      final next = await target.directory(support: (v) => supported = v);
      if (!current()) return;
      final record = await target.pending(target.key);
      if (!current()) return;
      if (silent && !idle) {
        requested = true;
        return;
      }
      directory = next;
      pending = record;
      error = retries > 1 ? '侧聊更新已中断，请刷新重试' : '';
      if (restore != null && record == null) {
        final thread = restore.resolve(next);
        if (thread == null) {
          error = '上次的侧聊已失效或归属变化，请重新选择';
        } else {
          final reader = checking = SideReader(
            target,
            thread,
            expectedIdentity: restore.identity,
          );
          try {
            await reader.refresh();
            if (!current()) return;
            if (reader.view != null && !reader.invalid) {
              checking = null;
              unawaited(
                open(thread, checked: reader, position: restore.position),
              );
              return;
            }
          } catch (_) {
            if (!current()) return;
            reader.closed = true;
            checking = null;
            // Directory access may have changed during the second check.
            // Don't keep the previous list or an old child title on screen.
            await loadAfterRejection(target, current);
            return;
          }
        }
      }
      live = supported && retries <= 1;
      if (!live) {
        feed?.cancel();
        feed = null;
      } else {
        listen();
      }
    } catch (e) {
      if (!current()) return;
      if (silent && (e is TimeoutException || e is SocketException)) {
        error = '侧聊列表未更新，请刷新重试';
      } else {
        withdraw();
        error = _error(e);
        directory = null;
        pending = null;
        setState(() {});
      }
    } finally {
      if (current()) {
        setState(() => loading = observing = false);
        if (requested) queueRefresh();
      }
    }
  }

  Future<void> loadAfterRejection(
    SideSpace target,
    bool Function() current,
  ) async {
    var supported = false;
    final next = await target.directory(support: (v) => supported = v);
    if (!current()) return;
    final record = await target.pending(target.key);
    if (!current()) return;
    directory = next;
    pending = record;
    error = '无法核对上次的侧聊，请重新选择';
    live = supported;
    if (live) listen();
  }

  Future<void> open(
    SideThread t, {
    SideReader? checked,
    SidePosition? position,
  }) async {
    if (!presented || t.archived) return;
    withdraw();
    final reader = checked ?? SideReader(space, t);
    final navigator = Navigator.of(context);
    final resume = await navigator.push<SideReturn>(
      MaterialPageRoute<SideReturn>(
        builder: (_) => SideConversation(
          reader,
          resumedSpace: () => space,
          initialPosition: position,
          canReturn: route?.isFirst == false,
        ),
      ),
    );
    if (resume == null ||
        !mounted ||
        !space.current ||
        !foreground ||
        route?.isCurrent != true ||
        route?.isFirst != false) {
      return;
    }
    space.w.sideReturns.save(space.scope, space.root, resume);
    navigator.pop();
  }

  Future<void> manage({bool temporary = false, SideThread? end}) async {
    final target = space;
    final shown = space.w.view!;
    final title = end != null
        ? '结束临时侧聊'
        : temporary
        ? '新建临时侧聊'
        : '新建普通侧聊';
    if (!await confirm(
      context,
      '$title？',
      end != null
          ? '将清除“${end.title}”的记录、附件和草稿。主聊天不受影响。'
          : temporary
          ? '沿用主聊的工作目录和模型，结束或网关重启后清除记录。'
          : '沿用主聊的工作目录和模型，对话记录保存在电脑上。',
      end != null ? '结束' : '新建',
    )) {
      return;
    }
    if (!mounted || target != space || !space.current) return;
    withdraw();
    setState(() => changing = true);
    try {
      final created = await space.manage(shown, temporary: temporary, end: end);
      if (!mounted || target != space) return;
      setState(() => changing = false);
      if (created != null) {
        await open(created);
      } else {
        await load();
      }
    } catch (e) {
      if (!mounted || target != space) return;
      setState(() => changing = false);
      await load();
      if (mounted && target == space) setState(() => error = _error(e));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: space.w,
    builder: (context, _) {
      final w = space.w,
          busy =
              !space.current || loading || changing || w.busy || w.projectBusy;
      final canManage =
          w.recovery.compose &&
          w.view?.canCreateSide == true &&
          pending == null &&
          directory != null &&
          !busy;
      final items = directory?.items ?? [];
      return Scaffold(
        appBar: AppBar(
          title: const Text('侧聊'),
          actions: [
            IconButton(
              tooltip: '刷新侧聊',
              icon: const Icon(Icons.refresh),
              onPressed: busy || !space.current ? null : load,
            ),
          ],
        ),
        body: SafeArea(
          child: !space.current && !w.readingSame(space.root.binding)
              ? const Center(child: Text('主聊已变化，请返回重新打开'))
              : RefreshIndicator(
                  onRefresh: load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      Text(
                        space.root.chat.title,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      const Text('侧聊沿用主聊的工作目录和模型，消息和草稿各自独立。'),
                      const SizedBox(height: 16),
                      if (loading) const LinearProgressIndicator(),
                      if (error.isNotEmpty)
                        Text(
                          error,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      if (pending != null)
                        TextButton.icon(
                          icon: const Icon(Icons.warning_amber),
                          label: const Text('核对上次侧聊操作'),
                          onPressed: busy
                              ? null
                              : () async {
                                  try {
                                    if (await _ack(
                                      context,
                                      space,
                                      space.key,
                                      pending!,
                                    )) {
                                      await load();
                                    }
                                  } catch (e) {
                                    if (mounted) {
                                      setState(() => error = _error(e));
                                    }
                                  }
                                },
                        ),
                      if (w.recovery.compose && w.view?.canCreateSide == true)
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.tonalIcon(
                              onPressed: canManage ? () => manage() : null,
                              icon: const Icon(Icons.add),
                              label: const Text('普通侧聊'),
                            ),
                            OutlinedButton.icon(
                              onPressed: canManage && directory!.canAddTemporary
                                  ? () => manage(temporary: true)
                                  : null,
                              icon: const Icon(Icons.timer_outlined),
                              label: const Text('临时侧聊'),
                            ),
                          ],
                        ),
                      const SizedBox(height: 16),
                      if (directory != null && items.isEmpty)
                        const ListTile(title: Text('还没有侧聊')),
                      for (final t in items)
                        ListTile(
                          key: ValueKey(t.chat.key),
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            t.archived
                                ? Icons.archive_outlined
                                : t.temporary
                                ? Icons.timer_outlined
                                : Icons.chat_bubble_outline,
                          ),
                          title: Text(
                            t.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            t.archived
                                ? '已归档'
                                : t.temporary
                                ? '结束或网关重启后清除'
                                : '已保存',
                          ),
                          enabled: !t.archived && !busy,
                          onTap: () => open(t),
                          trailing:
                              t.closable &&
                                  w.recovery.compose &&
                                  w.view?.canCreateSide == true
                              ? IconButton(
                                  tooltip: '结束临时侧聊 · ${t.title}',
                                  onPressed: canManage
                                      ? () => manage(end: t)
                                      : null,
                                  icon: const Icon(Icons.close),
                                )
                              : t.archived
                              ? null
                              : const Icon(Icons.chevron_right),
                        ),
                    ],
                  ),
                ),
        ),
      );
    },
  );
}

class SideConversation extends StatefulWidget {
  const SideConversation(
    this.reader, {
    super.key,
    this.resumedSpace,
    this.initialPosition,
    this.canReturn = false,
  });
  final SidePosition? initialPosition;
  final bool canReturn;
  final SideSpace Function()? resumedSpace;
  final SideReader reader;
  @override
  State<SideConversation> createState() => _SideConversationState();
}

class _SideConversationState extends State<SideConversation>
    with WidgetsBindingObserver, ReadingViewport<SideConversation> {
  late SideReader r = widget.reader;
  final resumedSide = ValueNotifier<SideReader?>(null);
  SidePosition? saved;
  SideSpace? retrySpace;
  bool get retryRoot =>
      localChild &&
      !r.w.connected &&
      r.w.error.isNotEmpty &&
      r.w.phase.isEmpty &&
      !r.w.suspended;
  void retryChild() {
    final next = retrySpace;
    if (next == null || !next.current || !foreground || verifying != null) {
      return;
    }
    retrySpace = null;
    final candidate = SideReader(next, r.thread, expectedBinding: r.binding);
    setState(() => verifying = candidate);
    unawaited(verifyChild(candidate));
  }

  SidePosition? capture() {
    if (following || r.view == null || r.invalid || !scroll.hasClients) {
      return null;
    }
    final point = visibleRow(viewport, rowKeys, projected);
    return point == null
        ? null
        : SidePosition.at(r, projected, point.index, point.offset);
  }

  final referenceTracker = ReferenceTracker();
  void Function(Stage)? referenceMark;
  void recordLocalFrame() {
    if (referenceMark != null ||
        !foreground ||
        !localChild ||
        route?.isCurrent != true) {
      return;
    }
    final sample = referenceMark = r.w.timing.start(Stage.sideResume);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && foreground && localChild && sample == referenceMark) {
        sample(Stage.displayed);
      }
    });
  }

  Map<String, Json> get pausedRows => r.pausedRows;
  final processFrames = ProcessFrames();
  String lastStatus = '';
  BodyShelf? pausedBodies;
  SideReader? verifying;
  bool recoveringChild = false;
  bool get localChild =>
      !r.invalid &&
      r.view != null &&
      !r.current &&
      (r.w.readingSame(r.space.root.binding) ||
          retrySpace?.current == true ||
          verifying != null &&
              verifying!.current &&
              verifying!.space.scope == r.space.scope);

  void lifecycle() {
    if (!r.current) stopWatching();
    if (r.w.suspended || r.w.pickerPaused) {
      retrySpace = null;
      referenceMark = null;
      if (pausedBodies == null &&
          r.view != null &&
          !r.invalid &&
          r.w.readingSame(r.space.root.binding)) {
        pausedBodies = r.bodies.displayCopy(r.view!.snapshot, r.replyFiles);
        for (final item in r.messages) {
          if (item['role'] == 'fileChanges' || LaunchReading.publicRow(item)) {
            pausedRows[str(item['key'])] = LaunchReading.warmRow(
              Reading.side(r, item),
            );
          }
        }
        r.replyFiles.reset();
        r.bodies.clear();
      }
      timer?.cancel();
      verifying?.closed = true;
      verifying = null;
      saved ??= capture();
      motion++;
      loadEpoch++;
      return;
    }
    if (r.current && pausedBodies != null && r.view != null) {
      // The picker verifies the original root without replacing its reader.
      r.bodies.resumeText(pausedBodies!, r.view!.snapshot);
      pausedBodies = null;
      pausedRows.clear();
      saved = null;
      if (visible) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (visible && !loading && !submitting) unawaited(load(silent: true));
        });
      }
      return;
    }
    final next = widget.resumedSpace?.call();
    if (next == null ||
        identical(next, retrySpace) ||
        identical(next, r.space) ||
        !next.current ||
        identical(next, verifying?.space) ||
        next.scope != r.space.scope ||
        next.root.binding != r.space.root.binding) {
      return;
    }
    final candidate = SideReader(next, r.thread, expectedBinding: r.binding);
    verifying = candidate;
    unawaited(verifyChild(candidate));
  }

  Future<void> verifyChild(SideReader candidate) async {
    bool current() => mounted && verifying == candidate && candidate.current;
    try {
      await candidate.refresh();
      if (!current()) return;
      final position = saved;
      final revision = motion;
      final point = await position?.restore(
        candidate,
        current: () => current() && revision == motion && position == saved,
      );
      if (!current()) return;
      final pending = await candidate.space.pending(candidate.key);
      if (!current()) return;
      if (candidate.invalid ||
          candidate.view == null ||
          r.view != null &&
              (candidate.binding != r.binding ||
                  candidate.view!.account != r.view!.account)) {
        throw StateError('侧聊身份已变化');
      }
      if (point != null &&
          saved == position &&
          !following &&
          !touching &&
          !selectionHold &&
          revision == motion) {
        restorePoint(point);
      }
      if (pausedBodies case final shelf?) {
        candidate.bodies.resumeText(shelf, candidate.view!.snapshot);
      }
      pausedBodies = null;
      pausedRows.clear();
      candidate.questionForms.hold(
        candidate.view!.cards,
        previous: QuestionForms.versions(r.view?.cards),
      );
      final changed = r.view != null && candidate.resumeEditor(r, pending);
      r.closed = true;
      r = candidate;
      r.w.openedSide = r;
      verifying = null;
      resumedSide.value = candidate;
      marker = pending;
      saved = null;
      loading = submitting = false;
      recoveringChild = true;
      referenceMark?.call(Stage.sessionVerified);
      if (changed) {
        unawaited(
          r.edit(r.draft, selection: r.cursor).catchError((Object _) {
            if (mounted && r == candidate) setState(() => error = '草稿未保存');
          }),
        );
      } else if (editor.text != r.draft) {
        editor.value = DraftCursor.value(r.draft, r.cursor);
      }
      setState(() => error = '');
      if (visible && r.supportsStream) watch();
      schedule();
      final arrivalMotion = motion;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || r != candidate || !r.current) return;
        if (visible) referenceMark?.call(Stage.onlineFrame);
        if (arrivalMotion == motion &&
            following &&
            !touching &&
            !selectionHold) {
          bottom();
        }
        recoveringChild = false;
      });
    } catch (failure) {
      if (!current()) return;
      if (transientReadFailure(failure) &&
          !candidate.invalid &&
          pausedBodies != null) {
        candidate.closed = true;
        setState(() {
          retrySpace = candidate.space;
          verifying = null;
          loading = submitting = false;
        });
        return;
      }
      pausedBodies = null;
      pausedRows.clear();
      processFrames.clear();
      candidate.invalid = true;
      resumedSide.value = candidate;
      r.closed = true;
      r = candidate;
      r.w.openedSide = r;
      verifying = null;
      editor.clear();
      loading = submitting = false;
      setState(() => error = '侧聊已变化，请重新核对');
    }
  }

  final editor = TextEditingController();
  @override
  final scroll = ReadingScrollController();
  Timer? timer;
  String error = '';
  String? marker;
  bool loading = false, submitting = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    r.w.openedSide = r;
    r.w.addListener(lifecycle);
    editor.addListener(() {
      if (localChild &&
          r.draft == editor.text &&
          DraftCursor.valid(editor.text, editor.selection)) {
        r.cursor = DraftCursor.position(editor.text, editor.selection);
      } else {
        r.rememberCursor(editor.text, editor.selection);
      }
    });
    saved = widget.initialPosition;
    following = saved == null;
    load(checked: r.view != null && r.expectedIdentity != null && !r.invalid);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    verifying?.closed = true;
    if (identical(r.w.openedSide, r)) r.w.openedSide = null;
    r.w.removeListener(lifecycle);
    stopWatching();
    r.closed = true;
    resumedSide.dispose();
    editor.dispose();
    scroll.dispose();
    super.dispose();
  }

  StreamSubscription<void>? subscription;
  Timer? debounce;
  ModalRoute<dynamic>? route;
  bool foreground = true, presented = false, hinted = false;
  bool firstPresentation = true;
  int watchEpoch = 0, attempts = 0, frames = 0, loadEpoch = 0;
  bool get visible =>
      mounted && foreground && route?.isCurrent == true && r.current;
  bool get idle =>
      visible && !submitting && !loading && !r.w.projectBusy && !r.w.busy;

  void stopWatching() {
    watchEpoch++;
    timer?.cancel();
    debounce?.cancel();
    subscription?.cancel();
    subscription = null;
    hinted = false;
    attempts = frames = 0;
  }

  void updatePresentation() {
    final next = foreground && route?.isCurrent == true;
    if (next == presented) return;
    presented = next;
    if (!next) {
      stopWatching();
      return;
    }
    if (firstPresentation) {
      firstPresentation = false;
      // initState is already loading the freshly verified reader.
      if (loading) return;
    }
    if (r.current && r.view != null && !r.invalid && r.supportsStream) {
      hint();
    } else if (!loading) {
      schedule();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    route = ModalRoute.of(context);
    updatePresentation();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) recordLocalFrame();
    updatePresentation();
  }

  void hint() {
    if (!visible || r.invalid) return;
    hinted = true;
    if (loading || submitting || debounce?.isActive == true) return;
    final ticket = watchEpoch;
    debounce = Timer(const Duration(milliseconds: 140), () {
      if (ticket != watchEpoch || !visible || !hinted) return;
      if (idle) {
        load(silent: true);
      } else {
        hint();
      }
    });
  }

  void watch() {
    if (!visible ||
        r.invalid ||
        subscription != null ||
        !r.supportsStream ||
        attempts > 1) {
      return;
    }
    final ticket = ++watchEpoch, reader = r;
    frames = 0;
    bool current() => visible && watchEpoch == ticket && r == reader;
    void ended([Object? reason]) {
      if (!current()) return;
      subscription = null;
      if (reason is GatewayHttpFailure && reason.denied) {
        stopWatching();
        reader.cancelObservation();
        loadEpoch++;
        loading = false;
        reader.invalid = true;
        saved = null;
        setState(() => error = '侧聊访问已失效，请重新核对');
        return;
      }
      if (reason is GatewayHttpFailure &&
          const [400, 404, 405, 410, 422, 429, 501].contains(reason.status)) {
        attempts = 2;
      } else {
        attempts++;
      }
      schedule();
    }

    subscription = reader.changes().listen(
      (_) {
        if (!current()) return;
        if (++frames > 1) attempts = 0;
        hint();
      },
      onError: (Object e) => ended(e),
      onDone: ended,
      cancelOnError: true,
    );
  }

  void schedule() {
    timer?.cancel();
    if (!visible || r.invalid) return;
    if (hinted) hint();
    final waiting = r.supportsStream && subscription == null && attempts == 1;
    // Recheck identity and the attached parent before renewing a lost stream.
    timer = Timer(
      waiting
          ? const Duration(milliseconds: 250)
          : subscription != null
          ? const Duration(seconds: 20)
          : Duration(seconds: r.view?.snapshot.active == true ? 2 : 10),
      () {
        if (!visible || r.invalid) return;
        if (idle) {
          load(silent: true);
        } else {
          schedule();
        }
      },
    );
  }

  void bottom() {
    followEnd();
  }

  Future<void> load({
    bool older = false,
    String? gap,
    bool silent = false,
    bool checked = false,
  }) async {
    if (!mounted || !r.current || loading) return;
    final previous = (r.view, r.messages, marker, error, r.invalid, saved);
    final target = r, operation = ++loadEpoch;
    if (!older) {
      hinted = false;
      if (!silent && attempts > 1) attempts = 0;
    }
    loading = true;
    if (!silent) setState(() {});
    try {
      if (gap != null) {
        await r.older(gap: gap);
        if (operation != loadEpoch || target != r || !mounted) return;
      } else if (older) {
        await r.older();
        if (operation != loadEpoch || target != r || !mounted) return;
        following = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || target != r || !scroll.hasClients) return;
          final pos = scroll.position;
          scroll.jumpTo(
            (pos.pixels - 112).clamp(pos.minScrollExtent, pos.maxScrollExtent),
          );
        });
      } else {
        if (!checked) await r.refresh();
        if (operation != loadEpoch || target != r || !target.current) return;
        final position = saved;
        if (position != null) {
          final revision = motion;
          final point = await position.restore(target);
          if (operation != loadEpoch || target != r || !target.current) return;
          saved = null;
          if (revision == motion) {
            following = point == null;
            if (point != null) {
              restorePoint(point);
            }
          }
        }
      }
      if (target != r || !target.current || target.invalid) return;
      final result = await target.space.pending(target.key);
      if (operation != loadEpoch || target != r || target.invalid) return;
      marker = result;
      if (!mounted || !r.current) return;
      if (editor.text != r.draft) {
        editor.value = DraftCursor.value(r.draft, r.cursor);
      }
      error = '';
      if (!older) {
        if (!target.supportsStream) {
          stopWatching();
        } else if (visible) {
          watch();
        }
      }
      if (following &&
          !older &&
          (checked || !silent || previous.$2 != target.messages)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (target == r && target.current && following) bottom();
        });
      }
    } catch (e) {
      if (operation == loadEpoch && target == r && target.current) {
        error = _error(e);
        if (saved != null && e is StateError) target.invalid = true;
        if (target.invalid) {
          saved = null;
          stopWatching();
        }
      }
    } finally {
      if (operation == loadEpoch && target == r) {
        loading = false;
        if (mounted &&
            (!silent ||
                checked ||
                previous !=
                    (r.view, r.messages, marker, error, r.invalid, saved))) {
          setState(() {});
        }
        schedule();
      }
    }
  }

  Future<void> run(Future<void> Function() task) async {
    if (submitting || loading || !r.current) return;
    final target = r;
    setState(() => submitting = true);
    String message = '';
    try {
      await task();
    } catch (e) {
      message = _error(e);
    }
    if (!mounted || target != r) return;
    await load();
    if (mounted && target == r) {
      setState(() {
        submitting = false;
        if (message.isNotEmpty) error = message;
      });
      if (hinted) hint();
    }
  }

  Future<void> respondTo(SideView v, Json card) async {
    final target = r, forms = r.questionForms;
    final draft = forms.open(card);
    bool current() =>
        mounted &&
        target == r &&
        r.current &&
        !r.invalid &&
        r.w.recovery.compose &&
        r.view?.proof == v.proof &&
        forms.owns(card, draft) &&
        forms.available(card) &&
        marker == null;
    if (!current()) return;
    final result = await chooseResponse(
      context,
      v.snapshot,
      card,
      draft,
      r.w,
      current,
    );
    if (result != null && current()) {
      await r.act(v, 'reply-request', {
        'requestId': card['id'],
        'version': card['version'],
        'response': result,
      });
      forms.accepted(card);
    }
  }

  Future<void> selectModel(
    SideView v, {
    SlashInput? input,
    bool effortFirst = false,
  }) async {
    bool validSource() =>
        input == null || input.text == r.draft && input.text == editor.text;
    if (!validSource() || !v.canModel || r.view?.proof != v.proof) return;
    FocusScope.of(context).unfocus();
    final target = r;
    bool current() =>
        mounted &&
        target == r &&
        r.current &&
        !r.invalid &&
        validSource() &&
        r.view?.proof == v.proof;
    final choice = await chooseModel(
      context,
      effortFirst: effortFirst,
      current: current,
      read: (refresh) => target.modelDirectory(v, refresh: refresh),
    );
    if (choice != null &&
        mounted &&
        r == target &&
        r.current &&
        validSource() &&
        r.view?.proof == v.proof) {
      await r.act(v, 'model-choice', choice);
      if (input != null &&
          mounted &&
          target == r &&
          r.current &&
          validSource()) {
        await r.edit('');
      }
    }
  }

  Future<void> attach(SideView v, bool image) async {
    final target = r;
    final file = await target.w.withPicker(
      () => AndroidDocument.pick(image: image),
    );
    if (file == null) return;
    try {
      if (!mounted || !target.current) return;
      if (await confirm(
            context,
            '添加到侧聊？',
            '${file.name} 将上传至“${target.thread.title}”。发送前可以从草稿中移除。',
            '上传',
          ) &&
          mounted &&
          target.current) {
        await target.upload(v, file);
      }
    } finally {
      await file.close();
    }
  }

  bool get presentTail =>
      !localChild &&
      tail.canAnimate &&
      foreground &&
      !recoveringChild &&
      error.isEmpty &&
      following;

  Widget row(BuildContext context, Json item, bool turnOpen, bool arrival) {
    if (isContextCompaction(item)) return const ContextCompaction();
    final user = item['role'] == 'user', body = str(item['text']);
    final reader = r;
    final answer = reader.answers[str(item['key'])];
    if (localChild) {
      // Leave the scrollable and public text interactive. No local item
      // may fall through to an online action, even without a saved slot.
      final local = pausedRows[item['key']];
      if (local != null) {
        return LocalMessage(
          local,
          r.w.preferences.fontSize.toDouble(),
          side: true,
        );
      }
      if (isProcess(item)) {
        return processFrames.preview(
              context,
              reader.view!.snapshot.binding,
              item,
              reader.w.preferences.fontSize.toDouble(),
            ) ??
            const SizedBox(height: 48);
      }
      return const SizedBox(height: 48);
    }
    void updateDraft() {
      if (!mounted || reader != r || !reader.current) return;
      setState(() {});
    }

    final c = Theme.of(context).colorScheme;
    void details() {
      final reading = Reading.side(r, item);
      Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => DetailPage(reading, item)),
      );
    }

    if (item['role'] == 'fileChanges') return ChangeTile(Reading.side(r, item));
    if (isProcess(item)) {
      return InlineProcess(
        Reading.side(reader, item),
        details,
        turnOpen: turnOpen,
        frames: processFrames,
        follow: following && item == reader.messages.lastOrNull,
        arrival: arrival,
        key: ValueKey(item['key']),
      );
    }
    Widget renderBody(String value) => user
        ? LayoutBuilder(
            builder: (inner, limits) => Container(
              constraints: BoxConstraints(maxWidth: limits.maxWidth * .84),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: c.primaryContainer.withValues(alpha: .58),
                borderRadius: BorderRadius.circular(18),
              ),
              child: SelectableText(
                value,
                onSelectionChanged: (v, _) =>
                    ReadingSelection.changed(inner, v),
                style: TextStyle(
                  fontSize: r.w.preferences.fontSize.toDouble(),
                  height: 1.55,
                ),
              ),
            ),
          )
        : Arrival(
            animate: arrival && !liveCandidate(item),
            child: ChatBody(
              row: item,
              text: value,
              follow: presentTail && item == reader.messages.lastOrNull,
              arrival: arrival,
              fontSize: r.w.preferences.fontSize.toDouble(),
            ),
          );
    final source = Reading.side(reader, item);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: Column(
        crossAxisAlignment: user
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (user) MessageHeader(item),
          if (item['kind'] == 'plan') PlanList(item),
          ...historyBadges(
            context,
            item,
            attachmentLabels(source),
            reading: source,
          ),
          if (source.bodyIdentity != null)
            InlineBody(source, renderBody, key: ValueKey(item['key']))
          else if (!user || body.isNotEmpty)
            MessagePaths.online(source, body, renderBody(body)),
          if (answer != null || legacyReply(item))
            Wrap(
              children: [
                if (answer != null)
                  AnswerActions(
                    reader.w,
                    answer,
                    key: ValueKey(answer.signature),
                    side: reader,
                    locked: submitting || marker != null,
                    onQuoted: updateDraft,
                  )
                else if (legacyReply(item))
                  copyButton(
                    context,
                    body,
                    resolve: () => source.current ? body : null,
                  ),
                if (answer == null &&
                    legacyReply(item) &&
                    r.view?.editable == true)
                  IconButton(
                    tooltip: '引用到侧聊草稿',
                    onPressed: submitting || marker != null
                        ? null
                        : () async {
                            try {
                              await reader.quote(body, row: item);
                              updateDraft();
                            } catch (e) {
                              if (mounted) setState(() => error = _error(e));
                            }
                          },
                    icon: const Icon(Icons.format_quote_outlined),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  SidePosition? searchOrigin;
  bool returnFromSearch() {
    final point = searchOrigin?.locate(r);
    if (searchOrigin != null && point == null) return false;
    reveal.cancel();
    final revision = ++motion;
    setState(() {
      searchHit = null;
      searchOrigin = null;
      saved = null;
      selectionHold = false;
      following = point == null;
      restoringFirst = point != null;
      pivot = point?.key;
      turns.reveal = point;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !r.current ||
          r.invalid ||
          revision != motion ||
          !scroll.hasClients) {
        return;
      }
      final p = scroll.position;
      scroll.jumpTo(
        point == null
            ? p.maxScrollExtent
            : point.offset.clamp(p.minScrollExtent, p.maxScrollExtent),
      );
    });
    return true;
  }

  Future<void> search() async {
    final target = r;
    final origin = capture();
    final mark = await Navigator.push<ReadingPosition>(
      context,
      MaterialPageRoute(builder: (_) => MessageSearch.side(target)),
    );
    if (!mounted || target != r || !r.current || r.invalid) return;
    if (mark == null || !r.messages.any(mark.matches)) {
      setState(() {});
      return;
    }
    searchOrigin = origin;
    locate(mark);
  }

  final reveal = SearchReveal();
  void locate(ReadingPosition mark) {
    final target = r;
    if (!mounted ||
        !target.current ||
        target.invalid ||
        !target.messages.any(mark.matches)) {
      return;
    }
    setState(() {
      following = false;
      selectionHold = false;
      saved = null;
      turns.reveal = mark;
      searchHit = mark;
      restoringFirst = true;
      pivot = mark.key;
    });
    final revision = ++motion;
    bool current() =>
        mounted &&
        r == target &&
        r.current &&
        !r.invalid &&
        revision == motion &&
        searchHit == mark &&
        !following;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (current() && scroll.hasClients) scroll.jumpTo(0);
    });
    reveal.schedule(current);
  }

  final turns = TurnChoices();
  int? _gapMotion;
  TailTracker tail = TailTracker();
  ReadingPosition? searchHit;
  Widget history() {
    const center = ValueKey('side-history');
    final s = r.view!.snapshot;
    if (!localChild) {
      lastStatus = timelineStatus(
        s,
        online: r.current && !r.invalid && !r.w.suspended && error.isEmpty,
      );
    }
    final locating = turns.reveal != null || scroll.restoreOffset != null;
    final layout = turns.project(
      s,
      r.messages,
      r.answers,
      complete: (row) => r.bodies.presentedComplete(s, row),
    );
    final arrival = tail.update(r.view!.snapshot, r.messages, r.w.generation);
    projectWindow(
      layout,
      retain:
          !locating &&
          !reveal.moving &&
          (recoveringChild || layout.differsFrom(projected)),
    );
    final items = projected;
    if (!localChild) r.session.viewportAnchor = following ? null : pivot;
    Widget render(Json item) {
      final cell = NotificationListener<ReferencePainted>(
        onNotification: (event) => referenceTracker.observe(
          event,
          viewport,
          rowKeys,
          localChild,
          localChild || recoveringChild ? referenceMark : null,
        ),
        child: layout.decorate(
          item,
          SearchMark.apply(
            searchHit,
            item,
            Builder(
              builder: (context) => row(
                context,
                item,
                layout.expanded.contains(item),
                arrival && item == items.last,
              ),
            ),
            reveal: reveal,
          ),
          localChild
              ? null
              : (header) => setState(() {
                  interruptMotion();
                  saved = null;
                  turns.toggle(header);
                  following = false;
                }),
          key: rowKeys.putIfAbsent(item['key'], () => GlobalKey()),
        ),
      );
      final key = str(item['key']);
      if (!r.session.timeline.gaps.contains(key)) return cell;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TimelineGap(
            key: ValueKey(key),
            local: localChild,
            automatic: () {
              if (_gapMotion == motion || touching) return false;
              _gapMotion = motion;
              return !following && !selectionHold && foreground;
            },
            load: loading || !foreground || !r.current
                ? null
                : () => load(gap: key),
          ),
          cell,
        ],
      );
    }

    final start = originIndex;
    final slivers = ReadingSlivers(items, start, (i) => render(items[i]));
    return Stack(
      key: viewport,
      children: [
        Listener(
          onPointerDown: (_) {
            touching = true;
            if (following &&
                scroll.hasClients &&
                (scroll.playback.presenting ||
                    scroll.position.extentAfter > .5)) {
              setState(() => following = false);
            }
            interruptMotion();
          },
          onPointerUp: (_) => touching = false,
          onPointerCancel: (_) => touching = false,
          child: NotificationListener<BodyComplete>(
            onNotification: (_) {
              setState(() {});
              return true;
            },
            child: NotificationListener<ReadingSelection>(
              onNotification: (event) {
                if (!event.active) return true;
                interruptMotion();
                saved = null;
                selectionHold = true;
                if (following) setState(() => following = false);
                return true;
              },
              child: NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  if (n.depth == 0 &&
                      n is ScrollStartNotification &&
                      n.dragDetails != null) {
                    interruptMotion();
                    saved = null;
                    selectionHold = false;
                  }
                  if (n.depth == 0 &&
                      n is ScrollUpdateNotification &&
                      n.dragDetails != null &&
                      following) {
                    setState(() => following = false);
                  }
                  if (n.depth == 0 &&
                      n is ScrollEndNotification &&
                      !selectionHold &&
                      !reveal.moving &&
                      !following) {
                    if (n.metrics.extentAfter <= 8) {
                      saved = null;
                      setState(() => following = true);
                    } else {
                      final ticket = motion;
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (!mounted ||
                            motion != ticket ||
                            following ||
                            touching) {
                          return;
                        }
                        if (localChild) saved = capture();
                        settleOrigin();
                        if (!localChild) r.session.viewportAnchor = pivot;
                      });
                    }
                  }
                  return false;
                },
                child: CustomScrollView(
                  controller: scroll,
                  center: center,
                  physics: FollowPhysics(() => canFollow, glides: () => glide),
                  slivers: [
                    if (r.before.isNotEmpty && (start > 0 || restoringFirst))
                      SliverToBoxAdapter(
                        child: TextButton(
                          onPressed: localChild || loading || submitting
                              ? null
                              : () => load(older: true),
                          child: const Text('加载更早的消息'),
                        ),
                      ),
                    if (start > 0) slivers.list(earlier: true),
                    SliverMainAxisGroup(
                      key: center,
                      slivers: [
                        if (start == 0 &&
                            r.before.isNotEmpty &&
                            !restoringFirst)
                          SliverToBoxAdapter(
                            child: TextButton(
                              onPressed: localChild || loading || submitting
                                  ? null
                                  : () => load(older: true),
                              child: const Text('加载更早的消息'),
                            ),
                          ),
                        slivers.list(),
                        if (lastStatus.isNotEmpty)
                          SliverToBoxAdapter(
                            child: TimelineStatus(
                              lastStatus,
                              pending: localChild,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (items.isEmpty) const Center(child: Text('在这里开始独立对话')),
        if (!following)
          Positioned(
            right: 14,
            bottom: 8,
            child: IconButton.filledTonal(
              tooltip: '回到底部',
              onPressed: () {
                motion++;
                saved = null;
                selectionHold = false;
                searchHit = null;
                setState(() => following = true);
                followEnd(immediate: true);
              },
              icon: const Icon(Icons.arrow_downward),
            ),
          )
        else if (presentTail)
          latestShortcut(),
      ],
    );
  }

  // While the root partition is being checked, the child may not acquire
  // edit permission independently. Later child binding checks still apply.
  bool get localEditing =>
      r.w.recovery.compose &&
      !r.w.suspended &&
      (!r.w.readingSame(r.space.root.binding) ||
          r.w.displayReading?.editable == true);

  Widget composer(SideView v) {
    final locked =
        submitting ||
        marker != null ||
        r.w.projectBusy ||
        r.w.busy ||
        r.w.pickerPaused ||
        localChild && !localEditing;
    final disabled = locked || loading || !r.current;
    final input = SlashInput(editor.text);
    final commands = [
      if (v.canModel) ...['model', 'reasoning'],
    ];
    void choose(String op) {
      if (!disabled && input.error(op, commands) == null) {
        run(() => selectModel(v, input: input, effortFirst: op == "reasoning"));
      }
    }

    final send =
        !input.reserved &&
        !disabled &&
        (editor.text.trim().isNotEmpty ||
            r.quotes.items.isNotEmpty ||
            r.files.isNotEmpty) &&
        r.ready &&
        r.quotes.fits(editor.text);
    if (send && visible && v.modes.contains('send')) {
      referenceMark?.call(Stage.sendReady);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (marker != null && r.canCheck(marker!))
            TextButton.icon(
              icon: const Icon(Icons.fact_check_outlined),
              label: const Text('查询侧聊发送回执'),
              onPressed: !r.current || submitting || loading
                  ? null
                  : () => run(() async {
                      final notice = await r.checkMessage(v, marker!);
                      if (mounted) {
                        ScaffoldMessenger.of(
                          context,
                        ).showSnackBar(SnackBar(content: Text(notice)));
                      }
                    }),
            ),
          if (marker != null)
            TextButton.icon(
              icon: const Icon(Icons.warning_amber),
              label: const Text('核对未确认的侧聊操作'),
              onPressed: !r.current || submitting
                  ? null
                  : () => run(() async {
                      await _ack(context, r.space, r.key, marker!);
                    }),
            ),
          if (v.cards.isNotEmpty && !r.questionForms.compact(v.cards))
            QuestionButton(
              r.questionForms,
              v.cards,
              side: true,
              disabled: disabled || r.invalid || !r.current,
              following:
                  following &&
                  !selectionHold &&
                  searchHit == null &&
                  error.isEmpty &&
                  saved == null,
              open: (card) => run(() => respondTo(v, card)),
            ),
          if (!v.editable)
            const Text('此侧聊当前仅可阅读')
          else
            Container(
              padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                color: Theme.of(context).colorScheme.surfaceContainerLow,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (editor.text.startsWith('/'))
                    CommandBar(input, commands, disabled ? null : choose),
                  if (r.quotes.items.isNotEmpty)
                    QuoteBar(
                      r.quotes,
                      editor.text,
                      changes: r.w,
                      latest: () => r.quotes,
                      current: () =>
                          mounted &&
                          r.current &&
                          !r.invalid &&
                          r.view?.snapshot.binding == v.snapshot.binding,
                      remove: disabled
                          ? null
                          : (item) => run(() => r.removeQuote(item)),
                    ),
                  if (r.files.isNotEmpty)
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final f in r.files)
                          InputChip(
                            label: Text(
                              '${f.label} · ${f.name}',
                              overflow: TextOverflow.ellipsis,
                            ),
                            onPressed: disabled || !f.checking
                                ? null
                                : () => run(() => r.checkFile(v, f)),
                            onDeleted: disabled
                                ? null
                                : () => run(() => r.removeFile(f)),
                          ),
                      ],
                    ),
                  TextField(
                    controller: editor,
                    readOnly: locked,
                    minLines: 1,
                    maxLines: 5,
                    decoration: InputDecoration(
                      hintText: localChild ? '正在恢复连接，可继续撰写' : '发消息到侧聊',
                      border: InputBorder.none,
                    ),
                    onChanged: (text) async {
                      if (localChild) {
                        if (!localEditing || locked) return;
                        r.session.editor.change(text, editor.selection);
                        return;
                      }
                      if (!r.current) return;
                      setState(() {});
                      try {
                        await r.edit(text, selection: editor.selection);
                      } catch (_) {
                        if (mounted) setState(() => error = '侧聊草稿未保存');
                      }
                    },
                  ),
                  Row(
                    children: [
                      if (r.questionForms.compact(v.cards))
                        QuestionButton(
                          r.questionForms,
                          v.cards,
                          side: true,
                          compact: true,
                          disabled: disabled,
                          following: false,
                          open: (card) => run(() => respondTo(v, card)),
                        )
                      else if (v.canUpload)
                        PopupMenuButton<bool>(
                          tooltip: '添加侧聊附件',
                          enabled: !disabled,
                          icon: const Icon(Icons.add_circle_outline),
                          onSelected: (image) => run(() => attach(v, image)),
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: true, child: Text('选择图片')),
                            PopupMenuItem(value: false, child: Text('选择文件')),
                          ],
                        ),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: retryRoot || retrySpace?.current == true
                              ? TextButton.icon(
                                  onPressed: retryRoot
                                      ? r.w.retryReading
                                      : retryChild,
                                  icon: const Icon(Icons.refresh, size: 18),
                                  label: const Text(
                                    '暂时离线，重试',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                )
                              : TextButton(
                                  onPressed: disabled || !v.canModel
                                      ? null
                                      : () => run(() => selectModel(v)),
                                  child: Text(
                                    [
                                      str(v.meta['model']),
                                      str(v.meta['effort']),
                                    ].where((e) => e.isNotEmpty).join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                        ),
                      ),
                      if (input.command.isNotEmpty)
                        IconButton.filledTonal(
                          tooltip: '打开侧聊指令',
                          onPressed:
                              disabled ||
                                  input.error(input.command, commands) != null
                              ? null
                              : () => choose(input.command),
                          icon: const Icon(Icons.arrow_forward_rounded),
                        )
                      else
                        for (final mode in v.modes)
                          IconButton.filledTonal(
                            tooltip: mode == 'send'
                                ? '发送到侧聊'
                                : mode == 'queue'
                                ? '侧聊排队'
                                : '补充到当前侧聊任务',
                            onPressed: send
                                ? () => run(() => r.act(v, mode))
                                : null,
                            icon: Icon(
                              mode == 'send'
                                  ? Icons.arrow_upward
                                  : mode == 'queue'
                                  ? Icons.playlist_add
                                  : Icons.add_comment_outlined,
                            ),
                          ),
                      if (v.canStop)
                        IconButton.filled(
                          tooltip: '停止侧聊任务',
                          icon: const Icon(Icons.stop),
                          onPressed: disabled
                              ? null
                              : () => run(() async {
                                  final target = r;
                                  if (await confirm(
                                        context,
                                        '停止侧聊任务？',
                                        '只停止当前侧聊任务，已执行的操作会保留。',
                                        '停止',
                                      ) &&
                                      mounted &&
                                      target == r) {
                                    await r.act(v, 'interrupt-turn');
                                  }
                                }),
                        ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: r.w,
    builder: (context, _) {
      final v = !r.current && !localChild || r.invalid ? null : r.view;
      recordLocalFrame();
      return Scaffold(
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(context).scale(16) > 23
              ? 72
              : null,
          title: v == null
              ? const Text('侧聊')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r.thread.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      r.thread.temporary ? '临时侧聊 · 结束后清除' : '普通侧聊 · 保存在电脑上',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ],
                ),
          actions: [
            if (widget.canReturn && v != null)
              IconButton(
                tooltip: '返回主聊',
                icon: const Icon(Icons.forum_outlined),
                onPressed: submitting || loading || v.account.isEmpty
                    ? null
                    : () {
                        if (!visible ||
                            r.invalid ||
                            r.view != v ||
                            submitting ||
                            loading) {
                          return;
                        }
                        Navigator.pop(context, SideReturn(r, capture()));
                      },
              ),
            if (r.current && v != null)
              IconButton(
                tooltip: '搜索侧聊内容',
                icon: const Icon(Icons.search),
                onPressed: loading || submitting ? null : search,
              ),
            if (r.current &&
                r.w.recovery.compose &&
                v?.grant('queueVersion') == true)
              IconButton(
                tooltip: '侧聊消息队列',
                icon: const Icon(Icons.playlist_play),
                onPressed: loading || submitting
                    ? null
                    : () async {
                        final target = r;
                        await Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => QueuePage.side(
                              target,
                              v!,
                              resumedSide: resumedSide,
                            ),
                          ),
                        );
                        if (mounted && target == r) await load();
                      },
              ),
            IconButton(
              tooltip: '刷新对话',
              onPressed: loading || submitting || !r.current ? null : load,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          child: !r.current && !localChild
              ? r.w.recovering
                    ? const SizedBox.expand()
                    : const Center(child: Text('主聊已变化，请返回重新打开'))
              : LayoutBuilder(
                  builder: (_, box) => Column(
                    children: [
                      if (loading && v == null) const LinearProgressIndicator(),
                      if (error.isNotEmpty)
                        Flexible(
                          flex: 0,
                          child: TextButton(
                            onPressed: loading || submitting ? null : load,
                            child: Text(
                              error,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      if (v != null) ...[
                        SearchControls(
                          searchHit,
                          messages: () =>
                              !r.current ||
                                  r.invalid ||
                                  r.view != v ||
                                  loading ||
                                  submitting
                              ? null
                              : r.bodies.searchable(v.snapshot, r.messages),
                          onMove: locate,
                          onReturn: returnFromSearch,
                          onClose: () => setState(() => searchHit = null),
                        ),
                        Expanded(child: history()),
                        if (!r.w.recovery.compose)
                          const ListTile(
                            leading: Icon(Icons.visibility_outlined),
                            title: Text('在线聊天操作已关闭'),
                          )
                        else
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight:
                                  (box.maxHeight -
                                          (searchHit is SearchCursor ? 48 : 0))
                                      .clamp(0, box.maxHeight) *
                                  .75,
                            ),
                            child: SingleChildScrollView(
                              reverse: true,
                              child: composer(v),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
        ),
      );
    },
  );
}
