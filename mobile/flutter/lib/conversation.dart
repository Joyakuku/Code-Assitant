import 'chat_timeline.dart';
import 'question_button.dart';
import 'search_controls.dart';
import 'search_mark.dart';
import 'message_paths.dart';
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

class _ConversationState extends State<Conversation> {
  late final TextEditingController editor;
  late final ScrollController scroll;
  final turns = TurnChoices();
  final tail = TailTracker();
  final reveal = SearchReveal();
  ReadingPosition? searchHit;
  late final int searchTicket = widget.w.generation;
  bool selectionHold = false;
  final viewport = GlobalKey();
  final rowKeys = <String, GlobalKey>{};
  List<Json> projected = const [];
  Object? _projectionKey;
  late TurnLayout _layout;
  @override
  void initState() {
    super.initState();
    final w = widget.w, mark = w.location;
    turns.restore(w.view!.binding, w.restoredTurns);
    final ticket = w.generation, key = w.draftKey;
    editor =
        TextEditingController.fromValue(DraftCursor.value(w.draft, w.cursor))
          ..addListener(
            () => w.rememberCursor(ticket, key, editor.text, editor.selection),
          );
    if (mark != null && w.messages.where(mark.matches).length == 1) {
      turns.reveal = mark;
      searchHit = mark;
      if (mark.term.isNotEmpty) {
        reveal.schedule(
          () =>
              mounted &&
              searchHit == mark &&
              !following &&
              !selectionHold &&
              ticket == w.generation &&
              !w.suspended &&
              !w.pickerPaused &&
              w.connected,
        );
      }
      anchor = mark.key;
      following = false;
    }
    scroll = ScrollController(
      keepScrollOffset: false,
      initialScrollOffset: following ? 0 : mark!.offset,
    );
  }

  void savePosition() {
    if (!mounted ||
        following ||
        !scroll.hasClients ||
        searchTicket != widget.w.generation ||
        widget.w.suspended ||
        widget.w.pickerPaused) {
      return;
    }
    final box = viewport.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    int selected = -1;
    var best = double.infinity;
    for (final (index, row) in projected.indexed) {
      final element = rowKeys[row['key']]?.currentContext?.findRenderObject();
      if (element is! RenderBox || !element.attached || !element.hasSize) {
        continue;
      }
      final y = element.localToGlobal(Offset.zero, ancestor: box).dy;
      if (y + element.size.height > 0 && y < box.size.height && y < best) {
        best = y;
        selected = index;
      }
    }
    if (selected >= 0 && best.isFinite) {
      widget.w.remember(ReadingPosition.capture(projected, selected, -best));
    }
  }

  // For a fresh long timeline, lay out the tail first. Older rows grow
  // upwards from that stable pivot. Bookmarks always retain their own origin.
  bool tailOrigin = false;
  bool following = true;
  String? anchor;
  @override
  void dispose() {
    widget.w.releaseScreen(searchTicket);
    editor.dispose();
    scroll.dispose();
    super.dispose();
  }

  void jump() {
    if (!mounted || !scroll.hasClients) return;
    selectionHold = false;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    if (!following) {
      widget.w.remember(null);
      searchHit = null;
      setState(() => following = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w, s = w.view!;
    final status = timelineStatus(
      s,
      online:
          w.connected &&
          !w.suspended &&
          !w.pickerPaused &&
          !w.error.startsWith('更新失败'),
    );
    final key = (s, w.messages, w.answers);
    final changed = _projectionKey != key;
    if (changed) {
      _layout = turns.project(
        s,
        w.messages,
        w.answers,
        complete: (row) => w.bodies.lookup(s, row)?.complete == true,
      );
      _projectionKey = key;
      w.screenRows(
        _layout.items,
        {
          for (final e in _layout.headers.entries)
            str(e.key['key']): e.value.count == 0
                ? e.value.label
                : '思考与执行${e.value.label.isEmpty ? "" : " · ${e.value.label}"}',
        },
        [
          for (final h in _layout.headers.values.where((h) => h.open).take(10))
            (h.id.$2, h.id.$3),
        ],
      );
    }
    final layout = _layout;
    final arrival = tail.update(s, w.messages, w.generation);
    final items = projected = layout.items;
    anchor = layout.hiddenBy[anchor]?['key'] ?? anchor;
    final c = Theme.of(context).colorScheme;
    if (following && changed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (following &&
            mounted &&
            scroll.hasClients &&
            scroll.position.extentAfter > 0) {
          jump();
        }
      });
    }
    if (anchor == null && following && items.length > 24) {
      tailOrigin = true;
      anchor = items.last['key'];
    }
    final pivot = items.indexWhere((m) => m['key'] == anchor);
    final start = pivot < 0 ? 0 : pivot;
    if (items.isNotEmpty) anchor = items[start]['key'];
    const center = ValueKey('recent');
    rowKeys.removeWhere((_, k) => k.currentContext == null);
    Widget row(int i) => layout.decorate(
      items[i],
      SearchMark.apply(
        following ? null : searchHit,
        items[i],
        Message(
          w,
          items[i],
          turnOpen: layout.expanded.contains(items[i]),
          follow:
              tail.canAnimate &&
              following &&
              !w.seeking &&
              w.messages.lastOrNull == items[i],
          arrival: arrival && i == items.length - 1,
        ),
        reveal: reveal,
      ),
      (header) => setState(() {
        turns.toggle(header);
        _projectionKey = null;
        following = false;
      }),
      key: rowKeys.putIfAbsent(items[i]['key'], () => GlobalKey()),
    );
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
                  NotificationListener<BodyComplete>(
                    onNotification: (_) {
                      setState(() {
                        _projectionKey = null;
                      });
                      return true;
                    },
                    child: NotificationListener<ReadingSelection>(
                      onNotification: (event) {
                        if (!event.active) return true;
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
                              w.remember(null);
                              searchHit = null;
                              setState(() => following = true);
                            } else {
                              WidgetsBinding.instance.addPostFrameCallback(
                                (_) => savePosition(),
                              );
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
                            () => following,
                            glides: () => false,
                          ),
                          slivers: [
                            if (w.before.isNotEmpty)
                              SliverToBoxAdapter(
                                child: TextButton(
                                  onPressed: w.reading ? null : w.older,
                                  child: Text(w.reading ? '读取中…' : '加载更早的消息'),
                                ),
                              ),
                            if (start > 0)
                              SliverList.builder(
                                itemCount: start,
                                itemBuilder: (_, i) => row(start - 1 - i),
                              ),
                            SliverList.builder(
                              key: center,
                              itemCount: items.length - start,
                              itemBuilder: (_, i) => row(start + i),
                            ),
                            if (status.isNotEmpty)
                              SliverToBoxAdapter(child: TimelineStatus(status)),
                          ],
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
                        tooltip: '回到底部',
                        onPressed: jump,
                        icon: const Icon(Icons.arrow_downward_rounded),
                      ),
                    ),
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
              composer(room, c),
          ],
        ),
      ),
    );
  }

  // The disabled/active editor is expensive to rebuild at each process tick.
  // Cache only while the whole control proof, layout and local edits match.
  // On tap, Workbench still obtains a fresh authoritative target.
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
                if (s.canAttachSession && w.pending.isEmpty)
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
                                      : '将连接「${s.chat.title}」的原桌面运行环境。不会发送草稿。已有桌面草稿会优先保留。',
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
                    label: Text(s.chat.entry.wsl ? '恢复 WSL 会话' : '连接原桌面会话'),
                  ),
                if (s.cards.isNotEmpty)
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
                          hintText: s.writable
                              ? '发消息给 ${s.chat.entry.deep ? 'DeepSeek' : 'Codex'}'
                              : '当前只读，可编辑草稿',
                        ),
                      ),
                      Row(
                        children: [
                          if (canUpload(s) || canReferenceProject(s))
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
                                  [
                                    str(s.meta['model']).isEmpty
                                        ? '模型'
                                        : str(s.meta['model']),
                                    if (str(s.meta['effort']).isNotEmpty)
                                      str(s.meta['effort']),
                                  ].join(' · '),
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
                                  ? () => w.act(s, 'send')
                                  : null,
                              icon: w.busy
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
    this.follow = false,
    this.arrival = false,
    this.turnOpen = false,
  });
  final bool turnOpen, follow, arrival;
  final WindowReader? window;
  final Workbench w;
  final Json item;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    if (isContextCompaction(item)) return const ContextCompaction();
    final user = item['role'] == 'user', text = str(item['text']);
    final process = isProcess(item);
    final answer = window == null ? w.answers[str(item['key'])] : null;
    final index = window?.replyFiles ?? w.replyFiles;
    final files = index.files(item);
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
            animate: arrival,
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
          for (final (i, attachment) in rows(item['attachments']).indexed)
            Builder(
              builder: (context) {
                final source = HistoryImage(sourceReading(), i);
                if (source.path.isEmpty) {
                  return Chip(
                    avatar: const Icon(Icons.attach_file, size: 17),
                    label: Text(
                      str(attachment['name']).isEmpty
                          ? '附件'
                          : str(attachment['name']),
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                }
                return ActionChip(
                  avatar: const Icon(Icons.photo_outlined, size: 17),
                  label: Text(source.name, overflow: TextOverflow.ellipsis),
                  tooltip: '查看图片 · ${source.name}',
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => HistoryImagePage(source),
                    ),
                  ),
                );
              },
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
          for (final file in files)
            OutlinedButton.icon(
              onPressed: () => openReplyFile(context, sourceReading(), file),
              icon: Icon(
                file.image ? Icons.image_outlined : Icons.description_outlined,
                size: 18,
              ),
              label: Text(
                file.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (answer != null ||
              item['truncated'] == true ||
              item['role'] != 'assistant' && !user ||
              item['role'] == 'assistant' &&
                  item['turnStatus'] == null &&
                  item['phase'] == null)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (answer != null)
                  AnswerActions(w, answer, key: ValueKey(answer.signature))
                else if (item['role'] != 'assistant' ||
                    item['turnStatus'] == null && item['phase'] == null) ...[
                  copyButton(
                    context,
                    text,
                    resolve: () => window != null
                        ? (source.current ? text : null)
                        : source.current
                        ? source.bodies.lookup(source.snapshot, item)?.text ??
                              text
                        : null,
                  ),
                  if (window == null &&
                      !user &&
                      text.isNotEmpty &&
                      item['truncated'] != true &&
                      item['role'] == 'assistant')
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
                if (item['truncated'] == true)
                  TextButton(onPressed: details, child: const Text('展开正文')),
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
    Widget render(String visible) => _Prose(visible, fontSize, openFile);
    if (!liveCandidate(row)) return render(text);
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
  const _Prose(this.text, this.fontSize, this.openFile);
  final String text;
  final double fontSize;
  final ValueChanged<String>? openFile;
  @override
  State<_Prose> createState() => _ProseState();
}

class _ProseState extends State<_Prose> {
  Widget? _cached;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cached = null;
  }

  @override
  void didUpdateWidget(_Prose oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text ||
        widget.fontSize != oldWidget.fontSize ||
        widget.openFile != null ||
        oldWidget.openFile != null) {
      _cached = null;
    }
  }

  @override
  Widget build(BuildContext context) => _cached ??= Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: markdown(
      context,
      widget.text,
      fontSize: widget.fontSize,
      openFile: widget.openFile,
    ).toList(),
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
    r'^```([^\n]*)\n([\s\S]*?)(?:(^```[ \t]*\r?$)|(?![\s\S]))',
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
    final language = m[1]!.trim(), source = m[2]!.trimRight();
    yield CodeBlock(language, source, size: fontSize - 2, closed: m[3] != null);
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
