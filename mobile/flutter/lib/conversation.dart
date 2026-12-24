import 'dart:async';
import 'timeline_gap.dart';
import 'timing.dart';
import 'chat_timeline.dart';
import 'question_button.dart';
import 'search_controls.dart';
import 'search_mark.dart';
import 'message_paths.dart';
import 'reply_layout.dart';
import 'reply_badge.dart';
import 'message_header.dart';
import 'app_theme.dart';
export 'app_theme.dart' show CodeLayout;
import 'quote_bar.dart';
import 'draft_cursor.dart';
import 'outbox_page.dart';
import 'composer.dart';
import 'slash_input.dart';
import 'command_bar.dart';
import 'body_reader.dart';
import 'inline_body.dart';
import 'reply_thumbnail.dart';
import 'live_text.dart';
import 'turn_folding.dart';
import 'inline_process.dart';
import 'passive_scope.dart';
import 'turn_page.dart';
import 'reading_preview.dart';
import 'answer_controls.dart';
import 'answers.dart';
import 'reading_position.dart';
import 'queue_page.dart';
import 'composer_controls.dart';
import 'gateway.dart';
import 'history_image.dart';
import 'attachments.dart';
import 'file_controls.dart';
import 'reading.dart';
import 'details.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:highlight/highlight.dart' as syntax;
import 'dialogs.dart';
import 'follow_physics.dart';
import 'transport.dart';
import 'workbench.dart';

class Conversation extends StatefulWidget {
  const Conversation(this.w, {super.key});
  final Workbench w;
  @override
  State<Conversation> createState() => _ConversationState();
}

class _ConversationState extends State<Conversation>
    with ReadingViewport<Conversation> {
  late final TextEditingController editor;
  @override
  late final ReadingScrollController scroll;
  final turns = TurnChoices();
  int? _gapMotion;
  final tail = TailTracker();
  final reveal = SearchReveal();
  ReadingPosition? searchHit;
  late int searchTicket = widget.w.generation;
  final inputKey = GlobalKey();
  bool localFrame = false;
  String lastStatus = '';
  final processFrames = ProcessFrames();
  final measured = <String, double>{};
  (double, double)? measuredFor;
  double? extraHeight;
  void captureLayout() {
    measured.clear();
    measuredFor = (
      MediaQuery.sizeOf(context).width,
      MediaQuery.textScalerOf(context).scale(16),
    );
    for (final e in rowKeys.entries) {
      final box = e.value.currentContext?.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) {
        measured[e.key] = box.size.height;
      }
    }
    final box = footer.currentContext?.findRenderObject();
    final input = inputKey.currentContext?.findRenderObject();
    if (box is RenderBox &&
        input is RenderBox &&
        box.hasSize &&
        input.hasSize) {
      extraHeight =
          (input.localToGlobal(Offset.zero).dy -
                  box.localToGlobal(Offset.zero).dy -
                  11)
              .clamp(0, box.size.height);
    }
  }

  final footer = GlobalKey();
  double? previousFooter;
  void Function(Stage)? resumeMark;
  final references = ReferenceTracker();
  bool trackReference(ReferencePainted event) =>
      references.observe(event, viewport, rowKeys, localFrame, resumeMark);

  void trackFooter() {
    final box = footer.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final y = box.localToGlobal(Offset.zero).dy;
    if (previousFooter != null && previousFooter != y) {
      resumeMark?.call(Stage.layoutShift);
    }
    previousFooter = y;
  }

  Object? _projectionKey;
  bool _newTail = false;
  late TurnLayout _layout;
  @override
  void initState() {
    super.initState();
    final w = widget.w, local = w.displayReading;
    final mark = local?.moved == true
        ? local!.currentMark
        : local?.mark ?? w.location;
    turns.restore(
      local?.binding ?? w.view!.binding,
      local?.open ?? w.restoredTurns,
    );
    editor =
        TextEditingController.fromValue(
          DraftCursor.value(
            local?.input ?? w.draft,
            local?.selection ?? w.cursor,
          ),
        )..addListener(() {
          if (w.displayReading case final local? when !w.joiningWindow) {
            if (local.editable &&
                editor.text == local.input &&
                DraftCursor.valid(editor.text, editor.selection)) {
              local.selection = DraftCursor.position(
                editor.text,
                editor.selection,
              );
            }
          } else if (w.view != null && searchTicket == w.generation) {
            w.rememberCursor(
              searchTicket,
              w.draftKey,
              editor.text,
              editor.selection,
            );
          }
        });
    if (mark != null &&
        (local?.mountedRows ?? local?.rows ?? w.messages)
                .where(mark.matches)
                .length ==
            1) {
      if (local == null && w.takeReveal(mark)) turns.reveal = mark;
      if (mark.term.isNotEmpty) {
        searchHit = mark;
        reveal.schedule(
          () =>
              mounted &&
              searchHit == mark &&
              !following &&
              !selectionHold &&
              searchTicket == w.generation &&
              !w.suspended &&
              !w.pickerPaused &&
              w.connected,
        );
      }
      pivot = mark.key;
      following = false;
    }
    scroll = ReadingScrollController(
      initialScrollOffset: following ? 0 : mark!.offset,
    );
  }

  void savePosition() {
    if (!mounted || following || !scroll.hasClients) return;
    final w = widget.w;
    final point = visibleRow(viewport, rowKeys, projected);
    if (point == null) return;
    final local = w.displayReading;
    if (local != null) {
      final row = projected[point.index];
      // Inert rows may carry layout objects, never hash or serialize them.
      local.moveTo(
        str(row['version']).isEmpty
            ? null
            : ReadingPosition.at(row, point.offset.clamp(0, 1000000)),
      );
      return;
    }
    if (searchTicket != w.generation || w.suspended || w.pickerPaused) return;
    w.session.viewportAnchor = str(projected[point.index]['key']);
    unawaited(
      w.remember(ReadingPosition.capture(projected, point.index, point.offset)),
    );
  }

  @override
  void dispose() {
    widget.w.releaseScreen(searchTicket);
    editor.dispose();
    scroll.dispose();
    super.dispose();
  }

  void clearPosition() {
    final w = widget.w, local = w.displayReading;
    if (local != null) {
      local.moveTo(null);
    } else if (searchTicket == w.generation) {
      w.session.viewportAnchor = null;
      unawaited(w.remember(null));
    }
  }

  void jump() {
    if (!mounted || !scroll.hasClients) return;
    selectionHold = false;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    if (!following) {
      clearPosition();
      searchHit = null;
      setState(() => following = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w, local = w.displayReading;
    final s = local == null ? w.view : null;
    if (w.joiningWindow) searchTicket = w.generation;
    if (measuredFor != null &&
        measuredFor !=
            (
              MediaQuery.sizeOf(context).width,
              MediaQuery.textScalerOf(context).scale(16),
            )) {
      measured.clear();
      references.reset();
      measuredFor = null;
      extraHeight = null;
    }
    if (local == null && s == null) {
      processFrames.clear();
      lastStatus = '';
      return const SizedBox.shrink();
    }
    final handingOff =
        s != null && (localFrame || searchTicket != w.generation);
    final returning =
        local != null &&
        w.resumeTiming != null &&
        !identical(resumeMark, w.resumeTiming);
    if (local != null && (!localFrame || returning)) {
      if (!localFrame) captureLayout();
      interruptMotion();
      resumeMark = w.resumeTiming ?? w.timing.start(Stage.localFrame);
      final frame = local;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(frame, w.displayReading)) {
          resumeMark = w.resumeTiming ?? resumeMark;
          resumeMark?.call(Stage.displayed);
          trackFooter();
        }
      });
    }
    if (handingOff) {
      resumeMark = w.resumeTiming ?? resumeMark;
      // Only a bookmark crosses a connection boundary. Search terms belong
      // to the previous online reader and never to its replacement.
      if (!w.resumedTarget(w.draftKey)) {
        processFrames.clear();
        searchHit = null;
        turns.reveal = null;
      }
      searchTicket = w.generation;
      _composerKey = null;
      final session = w.generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            session == w.generation &&
            w.displayReading == null &&
            w.view != null) {
          trackFooter();
          resumeMark?.call(Stage.onlineFrame);
        }
      });
    }
    localFrame = local != null;
    if (s != null) {
      lastStatus = timelineStatus(
        s,
        online:
            w.connected &&
            !w.suspended &&
            !w.pickerPaused &&
            !w.error.startsWith('更新失败'),
      );
    }
    final key = (s, local, local?.revision, w.messages, w.answers);
    final changed = _projectionKey != key;
    if (changed && local != null) {
      _layout = TurnLayout.local(local.mountedRows ?? local.rows);
      _projectionKey = key;
    } else if (changed && s != null) {
      _layout = turns.project(
        s,
        w.messages,
        w.answers,
        complete: (row) => w.bodies.presentedComplete(s, row),
      );
      _projectionKey = key;
      w.screenRows(_layout);
    }
    final layout = _layout;
    final retained = projectWindow(
      layout,
      retain:
          changed &&
          (s != null || local?.mountedRows != null) &&
          !reveal.moving &&
          (handingOff || layout.differsFrom(projected)),
      fallback: handingOff
          ? w.location?.resolve(layout.items, earlier: w.before.isNotEmpty)
          : null,
    );
    if (s != null && retained != null && !w.seeking && searchHit == null) {
      final ticket = motion;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            ticket == motion &&
            !touching &&
            identical(projected, layout.items)) {
          savePosition();
        }
      });
    }
    final arrival = s != null && tail.update(s, w.messages, w.generation);
    final localArrival = local?.newTail == true;
    if (following) {
      _newTail = false;
      if (local != null) local.newTail = false;
    } else if (arrival || local?.newTail == true) {
      _newTail = true;
    }
    final presentTail =
        s != null &&
        tail.canAnimate &&
        following &&
        !w.seeking &&
        !handingOff &&
        !w.suspended &&
        !w.pickerPaused &&
        !w.error.startsWith('更新失败');
    final items = projected;
    final c = Theme.of(context).colorScheme;
    if (following && changed && (local?.mountedRows == null || localArrival)) {
      followTail();
    }
    if (pivot == null &&
        following &&
        (items.length > 24 || local != null && items.length == 10)) {
      tailOrigin = true;
      pivot = items.last['key'];
    }

    if (s != null && !following && scroll.hasClients) {
      w.session.viewportAnchor = pivot;
    } else if (s != null && following) {
      w.session.viewportAnchor = null;
    }
    final start = originIndex;
    const center = ValueKey('recent');
    Widget row(int i) {
      final rowKey = str(items[i]['key']);
      final height =
          local?.mountedRows == null || local!.resized.contains(rowKey)
          ? null
          : measured[rowKey];
      final cell = layout.decorate(
        items[i],
        local != null
            ? processFrames.preview(
                    context,
                    local.binding,
                    items[i],
                    local.prefs.fontSize.toDouble(),
                  ) ??
                  LocalMessage(items[i], local.prefs.fontSize.toDouble())
            : SearchMark.apply(
                following ? null : searchHit,
                items[i],
                Message(
                  w,
                  items[i],
                  processFrames: processFrames,
                  turnOpen: layout.expanded.contains(items[i]),
                  follow: presentTail && w.messages.lastOrNull == items[i],
                  arrival: arrival && i == items.length - 1,
                ),
                reveal: reveal,
              ),
        local != null
            ? null
            : (header) => setState(() {
                interruptMotion();
                turns.toggle(header);
                _projectionKey = null;
                following = false;
              }),
        key: height == null
            ? rowKeys.putIfAbsent(rowKey, () => GlobalKey())
            : null,
      );
      if (height == null) {
        return NotificationListener<ReferencePainted>(
          onNotification: trackReference,
          child:
              (local?.mountedGaps ?? w.session.timeline.gaps).contains(rowKey)
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TimelineGap(
                      key: ValueKey(rowKey),
                      local: local != null,
                      automatic: () {
                        if (_gapMotion == motion || touching) return false;
                        _gapMotion = motion;
                        return !following &&
                            !selectionHold &&
                            !w.pickerPaused &&
                            !w.suspended;
                      },
                      load:
                          local != null ||
                              w.reading ||
                              w.pickerPaused ||
                              w.suspended
                          ? null
                          : () => w.older(gap: rowKey),
                    ),
                    cell,
                  ],
                )
              : cell,
        );
      }
      return NotificationListener<ReferencePainted>(
        onNotification: trackReference,
        child: SizedBox(
          key: rowKeys[rowKey],
          height: height,
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: 0,
              maxHeight: double.infinity,
              child: cell,
            ),
          ),
        ),
      );
    }

    final slivers = ReadingSlivers(items, start, row);
    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, room) => Column(
          children: [
            SearchControls(
              searchHit,
              messages: () =>
                  !mounted ||
                      searchTicket != w.generation ||
                      !w.connected ||
                      w.view == null ||
                      w.suspended ||
                      w.pickerPaused
                  ? null
                  : w.bodies.searchable(w.view!, w.messages),
              onMove: (next) => w.locate(searchTicket, next),
              onReturn: () {
                final hit = searchHit;
                if (hit is! SearchCursor || searchTicket != w.generation) {
                  return false;
                }
                final origin = hit.origin;
                if (origin != null) return w.locate(searchTicket, origin);
                reveal.cancel();
                jump();
                return true;
              },
              onClose: () {
                if (mounted && searchTicket == w.generation) {
                  setState(() => searchHit = null);
                  w.endSearch();
                }
              },
            ),
            Expanded(
              child: Stack(
                key: viewport,
                children: [
                  if (items.isEmpty)
                    Center(
                      child: Text(
                        '从一条消息开始',
                        style: TextStyle(color: c.onSurfaceVariant),
                      ),
                    ),
                  Listener(
                    onPointerDown: (_) {
                      touching = true;
                      if (!localFrame) resumeMark = null;
                      if (glide &&
                          following &&
                          scroll.hasClients &&
                          (scroll.playback.presenting ||
                              scroll.position.extentAfter > .5)) {
                        setState(() => following = false);
                      }
                      interruptMotion();
                    },
                    onPointerUp: (_) {
                      touching = false;
                    },
                    onPointerCancel: (_) {
                      touching = false;
                    },
                    child: NotificationListener<BodyComplete>(
                      onNotification: (_) {
                        setState(() {
                          _projectionKey = null;
                        });
                        return true;
                      },
                      child: NotificationListener<ReadingSelection>(
                        onNotification: (event) {
                          if (!event.active) return true;
                          interruptMotion();
                          w.cancelSeek();
                          selectionHold = true;
                          if (following) {
                            setState(() => following = false);
                            WidgetsBinding.instance.addPostFrameCallback(
                              (_) => savePosition(),
                            );
                          }
                          return true;
                        },
                        child: NotificationListener<ScrollNotification>(
                          onNotification: (n) {
                            if (n.depth == 0 &&
                                n is ScrollStartNotification &&
                                n.dragDetails != null) {
                              reveal.cancel();
                              local?.moveTo(null);
                              selectionHold = false;
                              w.cancelSeek();
                            }
                            if (n.depth == 0 &&
                                n is ScrollUpdateNotification &&
                                n.dragDetails != null &&
                                following) {
                              setState(() => following = false);
                            }
                            if (n.depth == 0 &&
                                n is ScrollEndNotification &&
                                !following) {
                              if (!reveal.moving &&
                                  !selectionHold &&
                                  n.metrics.extentAfter <= 8) {
                                clearPosition();
                                searchHit = null;
                                setState(() => following = true);
                              } else {
                                final ticket = motion;
                                WidgetsBinding.instance.addPostFrameCallback((
                                  _,
                                ) {
                                  if (!mounted ||
                                      ticket != motion ||
                                      reveal.moving) {
                                    return;
                                  }
                                  savePosition();
                                  settleOrigin();
                                });
                              }
                            }
                            return false;
                          },
                          child: CustomScrollView(
                            controller: scroll,
                            center: center,
                            anchor: tailOrigin ? 1 : 0,
                            cacheExtent: 100,
                            physics: FollowPhysics(
                              () => canFollow,
                              glides: () => glide,
                            ),
                            slivers: [
                              if (w.before.isNotEmpty && !w.pickerPaused)
                                SliverToBoxAdapter(
                                  child: TextButton(
                                    onPressed: w.reading ? null : w.older,
                                    child: Text(w.reading ? '读取中…' : '加载更早的消息'),
                                  ),
                                ),
                              if (start > 0) slivers.list(earlier: true),
                              slivers.list(key: center),
                              if (lastStatus.isNotEmpty)
                                SliverToBoxAdapter(
                                  child: TimelineStatus(
                                    lastStatus,
                                    pending: localFrame,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (w.seeking)
                    Positioned(
                      top: 4,
                      left: 8,
                      right: 8,
                      child: Center(
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            backgroundColor: c.surfaceContainerHigh,
                          ),
                          onPressed: w.cancelSeek,
                          icon: const Icon(Icons.close),
                          label: const Text('正在找回阅读位置，点按取消'),
                        ),
                      ),
                    )
                  else if (!following)
                    Positioned(
                      bottom: 10,
                      right: 18,
                      child: IconButton.filledTonal(
                        tooltip: _newTail ? '有新消息，回到底部' : '回到底部',
                        onPressed: jump,
                        icon: Badge(
                          isLabelVisible: local?.newTail == true || _newTail,
                          child: const Icon(Icons.arrow_downward_rounded),
                        ),
                      ),
                    )
                  else if (presentTail)
                    latestShortcut(),
                ],
              ),
            ),
            if (!w.recovery.compose)
              const ListTile(
                leading: Icon(Icons.visibility_outlined),
                title: Text('在线聊天操作已关闭'),
                subtitle: Text('可在连接页的故障排查中重新开启'),
              )
            else
              KeyedSubtree(
                key: footer,
                child: local == null || w.joiningWindow
                    ? composer(room, c)
                    : ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: room.maxHeight * .82,
                        ),
                        child: RestoringComposer(
                          w,
                          local,
                          editor,
                          inputKey,
                          extraHeight,
                          tools: local.mountedRows == null
                              ? null
                              : _toolDisplay,
                        ),
                      ),
              ),
          ],
        ),
      ),
    );
  }

  // The disabled/active editor is expensive to rebuild at each process tick.
  // Cache only while the whole control proof, layout and local edits match.
  // On tap, Workbench still obtains a fresh authoritative target.
  RestoringTools? _toolDisplay;
  Object? _composerKey;
  Widget? _composer;
  Widget composer(BoxConstraints room, ColorScheme c) {
    final w = widget.w, s = w.view!;
    final reuse =
        s.active &&
        s.cards.isEmpty &&
        w.pending.isEmpty &&
        !w.busy &&
        !w.projectBusy &&
        !w.picking &&
        !w.pickerPaused &&
        !w.suspended &&
        !w.reading &&
        w.error.isEmpty &&
        w.draft.isEmpty &&
        w.quotes.items.isEmpty &&
        w.files.isEmpty &&
        !w.outbox.occupied;
    final key = reuse
        ? (
            room,
            c,
            s.proof,
            s.canStop,
            s.writable,
            s.canModel,
            s.canAttachSession,
            s.desktopReadHint,
            canUpload(s),
            canReferenceProject(s),
            w.canSubmit,
            w.preferences,
            w.composition,
            w.editorRevision.value,
            following,
            searchHit,
          )
        : null;
    if (key != null && key == _composerKey && _composer != null) {
      return _composer!;
    }
    _composerKey = key;
    return _composer = ValueListenableBuilder<int>(
      valueListenable: w.editorRevision,
      builder: (context, _, _) {
        final s = w.view;
        if (s == null || w.generation != searchTicket) {
          return const SizedBox.shrink();
        }
        if (editor.text != w.draft) {
          editor.value = DraftCursor.value(w.draft, w.cursor);
        }
        final controls = ComposerControls(w), input = SlashInput(w.draft);
        final tools = _toolDisplay = (
          hint: s.connectOnSend
              ? (s.desktopReadHint.isEmpty
                    ? '发消息给 Codex，发送时连接原会话'
                    : s.desktopReadHint)
              : s.writable
              ? '发消息给 ${s.chat.entry.deep ? 'DeepSeek' : 'Codex'}'
              : s.desktopReadHint.isNotEmpty && !s.canAttachSession
              ? s.desktopReadHint
              : '当前只读，可编辑草稿',
          label: [
            str(s.meta['model']).isEmpty ? '模型' : str(s.meta['model']),
            if (str(s.meta['effort']).isNotEmpty) str(s.meta['effort']),
          ].join(' · '),
          attach:
              !s.cards.any(w.questionForms.manual) &&
              (canUpload(s) || canReferenceProject(s)),
          stop: s.canStop,
        );
        final locked = w.busy || w.projectBusy || w.pending.isNotEmpty;
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight:
                (room.maxHeight - (searchHit is SearchCursor ? 48 : 0)).clamp(
                  0,
                  room.maxHeight,
                ) *
                .82,
          ),
          child: SingleChildScrollView(
            reverse: true,
            primary: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (s.canAttachSession && !s.connectOnSend && w.pending.isEmpty)
                  TextButton.icon(
                    onPressed: locked || w.reading || w.picking
                        ? null
                        : () async {
                            final ticket = w.generation;
                            if (!await confirm(
                                  context,
                                  s.chat.entry.wsl ? '恢复 WSL 会话？' : '连接原桌面会话？',
                                  s.chat.entry.wsl
                                      ? '将在「${s.chat.entry.name}」中启动或恢复原 Codex CLI 会话「${s.chat.title}」。不会发送草稿。'
                                      : '${s.desktopReadHint}将连接「${s.chat.title}」的原桌面运行环境。不会发送草稿。已有桌面草稿会优先保留。',
                                  '连接',
                                ) ||
                                !context.mounted ||
                                ticket != w.generation) {
                              return;
                            }
                            try {
                              await w.attachSession(s, ticket);
                            } on StateError catch (e) {
                              if (context.mounted && ticket == w.generation) {
                                noticeAnswer(context, e.message);
                              }
                            }
                          },
                    icon: const Icon(Icons.link_rounded),
                    label: Text(
                      w.attachingSession
                          ? '正在连接…'
                          : s.chat.entry.wsl
                          ? '恢复 WSL 会话'
                          : '连接原桌面会话',
                    ),
                  ),
                if (s.cards.isNotEmpty && !w.questionForms.compact(s.cards))
                  QuestionButton(
                    w.questionForms,
                    s.cards,
                    disabled:
                        locked ||
                        w.pickerPaused ||
                        w.picking ||
                        !w.connected ||
                        w.suspended,
                    following:
                        following &&
                        !selectionHold &&
                        searchHit == null &&
                        !w.reading &&
                        w.error.isEmpty,
                    open: (card) async {
                      if (!mounted ||
                          w.generation != searchTicket ||
                          w.view?.proof != s.proof) {
                        return;
                      }
                      if (card['method'] == planMethod) {
                        await reviewPlan(context, w, s, card);
                      } else {
                        await respond(context, w, s, card);
                      }
                    },
                  ),
                if (w.canCheckMessage && s.rootWriter)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      icon: const Icon(Icons.playlist_play),
                      label: const Text('查看队列与本机记录'),
                      onPressed: w.busy || w.projectBusy
                          ? null
                          : () {
                              final ticket = w.generation;
                              Navigator.push<void>(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => QueuePage(w, s, ticket),
                                ),
                              );
                            },
                    ),
                  ),
                if (w.pending.isNotEmpty)
                  TextButton(
                    onPressed: w.busy || w.projectBusy
                        ? null
                        : () => inspectPending(context, w),
                    child: Text(
                      w.canCheckMessage
                          ? '查询发送回执 · 不会自动重发'
                          : '操作结果待核对 · 不会自动重发',
                    ),
                  ),
                if (w.outbox.occupied)
                  TextButton.icon(
                    onPressed: w.busy || w.projectBusy
                        ? null
                        : () => showOutbox(context, w),
                    icon: const Icon(Icons.outbox_outlined),
                    label: Text(
                      w.outbox.damaged
                          ? '待发记录异常'
                          : '本机待发 ${w.outbox.items.length} 条 · 手动处理',
                    ),
                  ),
                if (!input.reserved) LiveSend(w, s),
                Container(
                  margin: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                  padding: const EdgeInsets.fromLTRB(12, 4, 8, 7),
                  decoration: BoxDecoration(
                    color: c.surfaceContainerLow,
                    border: Border.all(color: c.outlineVariant),
                    borderRadius: BorderRadius.circular(26),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (w.draft.startsWith('/'))
                        CommandBar(
                          input,
                          controls.commands.keys,
                          locked
                              ? null
                              : (op) => controls.invoke(context, op, input),
                        ),
                      if (w.composition.plan(s) ||
                          w.composition.skills.isNotEmpty)
                        DraftOptions(controls, locked),
                      if (w.quotes.items.isNotEmpty)
                        QuoteBar(
                          w.quotes,
                          w.draft,
                          changes: w,
                          latest: () => w.quotes,
                          current: () =>
                              mounted &&
                              w.view?.binding == s.binding &&
                              w.connected,
                          remove: locked || !s.writable
                              ? null
                              : (item) => w.changeQuotes(
                                  w.quotes.remove(item),
                                  w.generation,
                                ),
                        ),
                      if (w.files.isNotEmpty)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: AttachmentBar(w),
                        ),
                      if (w.projectBusy) const LinearProgressIndicator(),
                      TextField(
                        key: inputKey,
                        controller: editor,
                        readOnly: locked,
                        onTap: w.cancelSeek,
                        onChanged: (text) =>
                            w.edit(text, selection: editor.selection),
                        minLines: 1,
                        maxLines: MediaQuery.sizeOf(context).height < 520
                            ? 2
                            : 5,
                        decoration: InputDecoration(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 12,
                          ),
                          hintText: tools.hint,
                        ),
                      ),
                      Row(
                        children: [
                          if (w.questionForms.compact(s.cards))
                            QuestionButton(
                              w.questionForms,
                              s.cards,
                              disabled:
                                  locked || w.pickerPaused || !w.connected,
                              following: false,
                              open: (card) async {
                                if (w.generation != searchTicket ||
                                    w.view?.proof != s.proof) {
                                  return;
                                }
                                if (card['method'] == planMethod) {
                                  await reviewPlan(context, w, s, card);
                                } else {
                                  await respond(context, w, s, card);
                                }
                              },
                              compact: true,
                            )
                          else if (tools.attach)
                            IconButton(
                              tooltip: '添加附件',
                              icon: const Icon(Icons.add_circle_outline),
                              onPressed: locked || w.files.length >= 10
                                  ? null
                                  : () => chooseAttachment(context, w),
                            ),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: locked || !s.canModel
                                    ? null
                                    : () => models(context, w, s),
                                icon: const Icon(Icons.tune_rounded, size: 18),
                                label: Text(
                                  tools.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '对话工具',
                            onPressed: locked
                                ? null
                                : () => controls.menu(context),
                            icon: const Icon(Icons.grid_view_rounded, size: 21),
                          ),
                          if (input.command.isNotEmpty && !s.canStop)
                            IconButton.filled(
                              tooltip: '打开指令',
                              onPressed:
                                  locked ||
                                      input.error(
                                            input.command,
                                            controls.commands.keys,
                                          ) !=
                                          null
                                  ? null
                                  : () => controls.invoke(
                                      context,
                                      input.command,
                                      input,
                                    ),
                              icon: const Icon(Icons.arrow_forward_rounded),
                            )
                          else if (s.canStop)
                            IconButton.filled(
                              tooltip: '停止任务',
                              onPressed: locked
                                  ? null
                                  : () async {
                                      if (await confirm(
                                            context,
                                            '停止当前任务？',
                                            '已执行的操作会保留。',
                                            '停止',
                                          ) &&
                                          mounted) {
                                        await w.act(s, 'stop');
                                      }
                                    },
                              icon: const Icon(Icons.stop_rounded),
                            )
                          else
                            IconButton.filled(
                              tooltip: '发送',
                              onPressed: w.canSubmit && w.draft != "/"
                                  ? () => w.sendFromComposer(s)
                                  : null,
                              icon: w.busy || w.attachingSession
                                  ? const SizedBox.square(
                                      dimension: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.arrow_upward_rounded),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class Message extends StatelessWidget {
  const Message(
    this.w,
    this.item, {
    super.key,
    this.window,
    this.processFrames,
    this.follow = false,
    this.arrival = false,
    this.turnOpen = false,
  });
  final bool turnOpen, follow, arrival;
  final WindowReader? window;
  final ProcessFrames? processFrames;
  final Workbench w;
  final Json item;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    if (isContextCompaction(item)) return const ContextCompaction();
    final user = item['role'] == 'user', text = str(item['text']);
    final process = isProcess(item);
    final answer = window == null ? w.answers[str(item['key'])] : null;
    Reading sourceReading() =>
        window == null ? Reading(w, item) : Reading.window(window!, item);
    final ticket = w.generation;
    void details() {
      final reading = sourceReading();
      Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => DetailPage(reading, item)),
      );
    }

    if (item['role'] == 'fileChanges') return ChangeTile(sourceReading());
    if (process) {
      return InlineProcess(
        sourceReading(),
        details,
        turnOpen: turnOpen,
        frames: processFrames,
        follow: follow,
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
                  fontSize: w.preferences.fontSize.toDouble(),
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
              follow: follow,
              arrival: arrival,
              fontSize: w.preferences.fontSize.toDouble(),
            ),
          );
    final source = sourceReading();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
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
          if (!user && item['role'] != 'assistant')
            Text(
              str(item['title'] ?? item['kind'] ?? item['role']),
              style: TextStyle(color: c.primary, fontWeight: FontWeight.w600),
            ),
          if (source.bodyIdentity != null)
            InlineBody(source, renderBody, key: ValueKey(item['key']))
          else if (!user || text.isNotEmpty)
            MessagePaths.online(source, text, renderBody(text)),
          if (answer != null || legacyReply(item))
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (answer != null)
                  AnswerActions(w, answer, key: ValueKey(answer.signature))
                else if (legacyReply(item)) ...[
                  copyButton(
                    context,
                    text,
                    resolve: () => source.current ? text : null,
                  ),
                  if (window == null)
                    IconButton(
                      tooltip: '引用到草稿',
                      icon: const Icon(Icons.format_quote_rounded, size: 20),
                      onPressed:
                          w.view?.writable != true ||
                              w.busy ||
                              w.projectBusy ||
                              w.pending.isNotEmpty
                          ? null
                          : () async {
                              try {
                                await quoteText(
                                  w,
                                  ticket,
                                  text,
                                  source: str(item['key']),
                                );
                              } on StateError catch (e) {
                                if (context.mounted) {
                                  noticeAnswer(context, e.message);
                                }
                              }
                            },
                    ),
                ],
              ],
            ),
        ],
      ),
    );
  }
}

Widget copyButton(
  BuildContext context,
  String text, {
  String? Function()? resolve,
  String tooltip = '复制',
}) => IconButton(
  tooltip: tooltip,
  icon: const Icon(Icons.copy_rounded, size: 17),
  onPressed: () async {
    var result = '已复制';
    try {
      final value = resolve == null ? text : resolve();
      if (value == null) return;
      await Clipboard.setData(ClipboardData(text: value));
    } catch (_) {
      result = '无法访问剪贴板';
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(result), duration: const Duration(seconds: 1)),
        );
    }
  },
);

class ChatBody extends StatelessWidget {
  const ChatBody({
    super.key,
    required this.row,
    required this.text,
    required this.follow,
    required this.arrival,
    required this.fontSize,
    this.openFile,
  });
  final Json row;
  final String text;
  final bool follow, arrival;
  final double fontSize;
  final ValueChanged<String>? openFile;
  @override
  Widget build(BuildContext context) {
    final live = liveCandidate(row);
    Widget render(String visible) => _Prose(visible, fontSize, openFile, live);
    if (!live) return render(text);
    return StreamingProse(
      key: ValueKey((row['turnId'], row['key'], row['phase'])),
      row: row,
      text: text,
      follow: follow,
      arrival: arrival,
      render: render,
    );
  }
}

// Keep only the current visible cell. With explicit file callbacks, always
// rebuild so that an old access grant cannot be retained by this cache.
class _Prose extends StatefulWidget {
  const _Prose(this.text, this.fontSize, this.openFile, this.live);
  final bool live;
  final String text;
  final double fontSize;
  final ValueChanged<String>? openFile;
  @override
  State<_Prose> createState() => _ProseState();
}

class _ProseState extends State<_Prose> {
  Widget? _cached;
  final _prefix = <(String, Widget)>[];
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cached = null;
    _prefix.clear();
  }

  @override
  void didUpdateWidget(_Prose oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.live != oldWidget.live ||
        widget.fontSize != oldWidget.fontSize ||
        widget.openFile != null ||
        oldWidget.openFile != null) {
      _prefix.clear();
      _cached = null;
    } else if (widget.text != oldWidget.text) {
      _cached = null;
    }
  }

  // A blank line closes a plain paragraph. Keep its parser mounted and
  // leave the first possibly structured paragraph and everything following
  // it together, so references, lists, tables and fences retain context.
  List<Widget> _blocks() {
    final text = widget.text;
    final children = <Widget>[];
    int start = 0, count = 0;
    if (widget.live && widget.openFile == null) {
      while (start < text.length && count < 128) {
        final boundary = text.indexOf('\n\n', start);
        final end = boundary < 0 ? text.length : boundary;
        if (end - start > 8192) break;
        final part = text.substring(start, end);
        if (count < _prefix.length && _prefix[count].$1 != part) {
          _prefix.length = count;
        }
        if (count == _prefix.length) {
          if (plainTail(part) != 0) break;
          final body = markdown(
            context,
            part,
            fontSize: widget.fontSize,
          ).single;
          _prefix.add((part, _spaced(body, count)));
        }
        children.add(_prefix[count++].$2);
        start = boundary < 0 ? end : end + 2;
      }
    }
    _prefix.length = count;
    if (start < text.length) {
      for (final child in markdown(
        context,
        text.substring(start),
        fontSize: widget.fontSize,
        openFile: widget.openFile,
      )) {
        children.add(_spaced(child, count));
        count = 0;
      }
    }
    return children;
  }

  Widget _spaced(Widget body, int previous) => previous == 0
      ? body
      : Padding(padding: const EdgeInsets.only(top: 12), child: body);

  @override
  Widget build(BuildContext context) => _cached ??= Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: _blocks(),
  );
}

Iterable<Widget> markdown(
  BuildContext context,
  String text, {
  ValueChanged<String>? openFile,
  bool localOnly = false,
  double fontSize = 16,
}) sync* {
  final fence = RegExp(
    r'^ {0,3}(([`~])\2{2,})([^\n]*)\n([\s\S]*?)(?:(^ {0,3}\1\2*[ \t]*\r?$)|(?![\s\S]))',
    multiLine: true,
  );
  final style = MarkdownStyleSheet.fromTheme(
    Theme.of(context),
  ).copyWith(p: TextStyle(fontSize: fontSize, height: 1.6), blockSpacing: 12);
  Widget prose(String value) => MarkdownBody(
    data: value.trim(),
    styleSheet: style,
    selectable: true,
    onSelectionChanged: (_, selection, _) =>
        ReadingSelection.changed(context, selection),
    onTapLink: (_, href, _) {
      if (localOnly) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(const SnackBar(content: Text('离线附件不打开链接')));
        return;
      }
      if (href == null) return;
      if (openFile != null) {
        openFile(href);
      } else {
        MessagePaths.open(context, href);
      }
    },
    imageBuilder: (uri, title, alt) {
      if (localOnly || uri.hasScheme || uri.hasAuthority) {
        return Text(alt ?? '图片');
      }
      // MarkdownBody caches parsed widgets when only the file grants change.
      // Resolve against the live scope instead of retaining the old reader.
      return Builder(
        builder: (context) {
          final media = ReplyMedia.of(context);
          if (media != null) return media.image(uri, alt);
          if (openFile == null &&
              context.findAncestorWidgetOfExactType<MessagePaths>() == null) {
            return Text(alt ?? '图片');
          }
          return TextButton.icon(
            onPressed: () => openFile == null
                ? MessagePaths.open(context, uri.toString())
                : openFile(uri.toString()),
            icon: const Icon(Icons.image_outlined),
            label: Text(alt?.isNotEmpty == true ? alt! : '查看图片'),
          );
        },
      );
    },
  );
  Iterable<Widget> paragraphs(String value) sync* {
    final display = RegExp(
      r'^(?:\$\$([\s\S]{1,4096}?)\$\$|\\\[([\s\S]{1,4096}?)\\\])[ \t]*\r?$',
      multiLine: true,
    );
    int start = 0;
    for (final match in display.allMatches(value)) {
      final inner = match[1] ?? match[2]!;
      if (inner.trim().isEmpty ||
          inner.contains(match[1] != null ? r'$$' : r'\]')) {
        continue;
      }
      final before = value.substring(start, match.start);
      if (before.trim().isNotEmpty) yield prose(before);
      yield CodeBlock('math', inner, size: fontSize - 2, closed: true);
      start = match.end;
    }
    final tail = value.substring(start);
    if (tail.trim().isNotEmpty) yield prose(tail);
  }

  var pos = 0;
  for (final m in fence.allMatches(text)) {
    if (m.start > pos) yield* paragraphs(text.substring(pos, m.start));
    final language = m[3]!.trim(), source = m[4]!.trimRight();
    yield CodeBlock(language, source, size: fontSize - 2, closed: m[5] != null);
    pos = m.end;
  }
  if (pos < text.length) yield* paragraphs(text.substring(pos));
}

class CodeBlock extends StatefulWidget {
  const CodeBlock(
    this.language,
    this.source, {
    super.key,
    this.size = 14,
    this.closed = false,
    this.copySource,
  });
  // Very long document listings are laid out in slices. Copy the original.
  final String? copySource;
  final bool closed;
  final double size;
  final String language, source;
  @override
  State<CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<CodeBlock> {
  String get source => widget.source;
  String get language => widget.language;
  String? get copySource => widget.copySource;
  double get size => widget.size;
  bool get closed => widget.closed;
  List<TextSpan>? spans;
  Object? _highlightKey;
  TextSpan span(syntax.Node node) {
    const colors = {
      'keyword': 0xffc4a0ff,
      'string': 0xff98e8ba,
      'number': 0xfff8bd91,
      'comment': 0xffa4acbe,
      'title': 0xff92ccff,
      'built_in': 0xff7edcdd,
    };
    final color = colors[node.className];
    return TextSpan(
      text: node.value,
      style: color == null ? null : TextStyle(color: Color(color)),
      children: node.children?.map(span).toList(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final kind = closed ? previewKind(language, source) : null;
    final key = (language, source, copySource == null);
    if (_highlightKey != key) {
      _highlightKey = key;
      spans = null;
      if (copySource == null && source.length < 30000 && language.isNotEmpty) {
        try {
          spans = syntax.highlight
              .parse(source, language: language)
              .nodes
              ?.map(span)
              .toList();
        } catch (_) {
          spans = null;
        }
      }
    }
    final code = SelectableText.rich(
      TextSpan(
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: size,
          height: 1.6,
          color: Color(0xffe6ebf7),
        ),
        text: spans == null ? source : null,
        children: spans,
      ),
      onSelectionChanged: (selection, _) =>
          ReadingSelection.changed(context, selection),
    );
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xff1c202b),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 14),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    language.isEmpty ? '代码' : language,
                    style: const TextStyle(color: Colors.white70),
                  ),
                ),
                if (kind != null)
                  IconButton(
                    tooltip: kind == 'math' ? '预览公式' : '预览图表',
                    color: Colors.white,
                    icon: Icon(
                      kind == 'math'
                          ? Icons.functions
                          : Icons.account_tree_outlined,
                    ),
                    onPressed: () {
                      final preview = ReadingPreview(kind, source, size + 3);
                      final local = context
                          .findAncestorWidgetOfExactType<ReadingTheme>();
                      Navigator.push(
                        context,
                        local == null
                            ? MaterialPageRoute<void>(builder: (_) => preview)
                            : readingRoute<void>(local.prefs, preview),
                      );
                    },
                  ),
                IconTheme(
                  data: const IconThemeData(color: Colors.white70),
                  child: copyButton(context, copySource ?? source),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
            child:
                context
                        .dependOnInheritedWidgetOfExactType<CodeLayout>()
                        ?.wrap ==
                    true
                ? code
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: code,
                  ),
          ),
        ],
      ),
    );
  }
}

class LocalMessage extends StatelessWidget {
  const LocalMessage(this.row, this.size, {this.side = false, super.key});
  final bool side;
  final Json row;
  final double size;
  @override
  Widget build(BuildContext context) {
    final user = row['role'] == 'user';
    if (row['role'] == 'fileChanges') {
      if (row['changes'] case [
        int count,
        int added,
        int removed,
        bool net,
        bool current,
      ]) {
        return ChangeSummary(
          count,
          added,
          removed,
          net ? '净变更' : '累计修改',
          current,
        );
      }
      return const ListTile(
        leading: Icon(Icons.info_outline),
        title: Text('变更摘要不可用'),
      );
    }
    if (row['comments'] is List<Json>) {
      return ProcessComments(row['comments'], size);
    }
    if (row['slot'] == true && str(row['text']).isEmpty) {
      return const SizedBox(height: 48);
    }
    final c = Theme.of(context).colorScheme;
    final text = str(row['text']);
    final layout = row['parsePaths'] == true
        ? ReplyLayout([], rowPaths(row, text).length, {})
        : row['layout'] as ReplyLayout? ??
              ReplyLayout.decode(row) ??
              ReplyLayout.none;
    final badges =
        row['badges'] as List<FileLabel>? ??
        ReplyLayout.readLabels(row['labels'] ?? [], text) ??
        const <FileLabel>[];
    return Padding(
      padding: side
          ? const EdgeInsets.fromLTRB(16, 10, 16, 2)
          : const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: user
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (user) MessageHeader(row),
          ...historyBadges(context, row, badges),
          if (!user || text.isNotEmpty)
            MessagePaths.local(
              row,
              text,
              user
                  ? LayoutBuilder(
                      builder: (_, limits) => Container(
                        constraints: BoxConstraints(
                          maxWidth: limits.maxWidth * .84,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: c.primaryContainer.withValues(alpha: .58),
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: SelectableText(
                          text,
                          onSelectionChanged: (value, _) =>
                              ReadingSelection.changed(context, value),
                          style: TextStyle(fontSize: size, height: 1.55),
                        ),
                      ),
                    )
                  : ChatBody(
                      row: row,
                      text: text,
                      follow: false,
                      arrival: false,
                      fontSize: size,
                    ),
              layout,
            ),
          if (row['partial'] == true)
            Text('正文尚未接收完整', style: Theme.of(context).textTheme.labelSmall),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (row['actions'] == true)
                const IconButton(
                  onPressed: null,
                  icon: Icon(Icons.copy_rounded, size: 17),
                ),
              if (row['actions'] == true &&
                  (row['answer'] == true || row['paged'] != true))
                const IconButton(
                  onPressed: null,
                  icon: Icon(Icons.format_quote_rounded, size: 20),
                ),
              if (row['answer'] == true)
                const IconButton(onPressed: null, icon: Icon(Icons.more_vert)),
            ],
          ),
        ],
      ),
    );
  }
}

// These values live only in the mounted conversation, outside the encrypted
// launch excerpt. A hot resume paints disabled controls without any grants.
typedef RestoringTools = ({String hint, String label, bool attach, bool stop});

class RestoringComposer extends StatelessWidget {
  const RestoringComposer(
    this.w,
    this.local,
    this.editor,
    this.fieldKey,
    this.extraHeight, {
    this.tools,
    this.showStatus = false,
    super.key,
  });
  final Workbench w;
  final LaunchReading? local;
  final bool showStatus;
  final TextEditingController editor;
  final GlobalKey fieldKey;
  final double? extraHeight;
  final RestoringTools? tools;

  @override
  Widget build(BuildContext context) {
    final local = this.local, tools = this.tools;
    final c = Theme.of(context).colorScheme;
    if (local != null && local.input != null && editor.text != local.input) {
      editor.value = DraftCursor.value(local.input!, local.selection);
    }
    final failed = w.error.isNotEmpty && !w.connected && w.phase.isEmpty;
    return SingleChildScrollView(
      primary: false,
      reverse: true,
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        padding: const EdgeInsets.fromLTRB(12, 4, 8, 7),
        decoration: BoxDecoration(
          color: c.surfaceContainerLow,
          border: Border.all(color: c.outlineVariant),
          borderRadius: BorderRadius.circular(26),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if ((extraHeight ?? 0) > 0)
              SizedBox(
                height: extraHeight,
                child: ClipRect(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      [
                        if (local?.quotes?.items.isNotEmpty == true)
                          '引用 ${local!.quotes!.items.length} 条',
                        ...?local?.fileNames,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            TextField(
              key: fieldKey,
              controller: editor,
              readOnly: local?.editable != true,
              canRequestFocus: local != null,
              onChanged: local == null
                  ? null
                  : (text) => w.typeLocally(local, text, editor.selection),
              minLines: 1,
              maxLines: MediaQuery.sizeOf(context).height < 520 ? 2 : 5,
              decoration: InputDecoration(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 12,
                ),
                hintText: local?.editable == true
                    ? tools?.hint ?? '暂时无法发送'
                    : '暂时无法发送',
              ),
            ),
            Row(
              children: [
                if (tools?.attach == true)
                  const IconButton(
                    onPressed: null,
                    icon: Icon(Icons.add_circle_outline),
                  ),
                if (failed)
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: w.retryReading,
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('重试', maxLines: 1),
                      ),
                    ),
                  )
                else if (tools != null)
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: null,
                        icon: const Icon(Icons.tune_rounded, size: 18),
                        label: Text(
                          tools.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: Text(
                      local == null
                          ? (showStatus ? '正在恢复上次连接' : '')
                          : local.editable
                          ? '可继续撰写'
                          : '正在核对',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (local != null)
                  const IconButton(
                    onPressed: null,
                    icon: Icon(Icons.grid_view_rounded, size: 21),
                  ),
                IconButton.filled(
                  onPressed: null,
                  tooltip: '暂时无法发送',
                  icon: Icon(
                    tools?.stop == true
                        ? Icons.stop_rounded
                        : Icons.arrow_upward_rounded,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
