import 'dart:async';
import 'transport.dart';
import 'search_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliver;
import 'reading_position.dart';
import 'offline.dart';
import 'passive_scope.dart';
import 'side_chat.dart';
import 'agent_notice.dart';
import 'workbench.dart';

class MessageSearch extends StatefulWidget {
  const MessageSearch(
    this.w,
    this.ticket, {
    super.key,
    this.initialQuery = '',
    this.initialOrigin,
  }) : offline = null,
       side = null,
       window = null,
       onPage = null;
  MessageSearch.side(SideReader reader, {super.key, this.initialQuery = ''})
    : initialOrigin = null,
      offline = null,
      w = reader.w,
      ticket = reader.w.generation,
      side = reader,
      window = null,
      onPage = null;
  MessageSearch.window(
    WindowReader reader,
    this.onPage, {
    super.key,
    this.initialQuery = '',
  }) : initialOrigin = null,
       offline = null,
       w = reader.w,
       ticket = reader.ticket,
       window = reader,
       side = null;
  const MessageSearch.offline(
    this.w,
    this.ticket,
    SavedChat saved, {
    super.key,
    this.initialQuery = '',
  }) : initialOrigin = null,
       offline = saved,
       window = null,
       side = null,
       onPage = null;
  final String initialQuery;
  final ReadingPosition? initialOrigin;
  final SavedChat? offline;
  final WindowReader? window;
  final VoidCallback? onPage;
  final SideReader? side;
  final Workbench w;
  final int ticket;
  @override
  State<MessageSearch> createState() => _MessageSearchState();
}

class _MessageSearchState extends State<MessageSearch> {
  final editor = TextEditingController();
  String query = '';
  ReadingPosition? origin;
  Timer? pending;
  int revision = 0;
  final scroll = ScrollController();
  final bar = GlobalKey();
  final results = GlobalKey();
  final selected = ValueNotifier<ReadingPosition?>(null);
  int seeking = 0;

  @override
  void initState() {
    super.initState();
    query = editor.text = widget.initialQuery;
    // Capture before the search page can load older messages.
    if (widget.offline == null &&
        widget.window == null &&
        widget.side == null) {
      origin = query.isEmpty ? widget.w.location : widget.initialOrigin;
    }
  }

  void change(String text, {bool submit = false}) {
    pending?.cancel();
    selected.value = null;
    seeking++;
    final token = ++revision;
    if (scroll.hasClients && scroll.offset > 0) scroll.jumpTo(0);
    setState(() {
      query = text;
      pending = text.trim().isEmpty || submit
          ? null
          : Timer(const Duration(milliseconds: 120), () {
              if (mounted && revision == token) setState(() => pending = null);
            });
    });
  }

  bool get current {
    final w = widget.w, side = widget.side, window = widget.window;
    if (widget.offline != null) return widget.ticket == w.connection;
    return widget.ticket == w.generation &&
        w.connected &&
        !w.suspended &&
        !w.pickerPaused &&
        (window != null
            ? window.current && window.snapshot != null
            : w.view != null &&
                  (side == null || side.current && !side.invalid));
  }

  List<Json> messages({required bool withBodies}) =>
      visibleAgentRows(_source(withBodies), saved: widget.offline != null);

  List<Json> _source(bool withBodies) {
    final w = widget.w, side = widget.side;
    if (!current) return const [];
    if (widget.offline != null) return widget.offline!.readerRows;
    if (widget.window != null) return widget.window!.messages;
    if (side != null) {
      return withBodies && side.view != null
          ? side.bodies.searchable(side.view!.snapshot, side.messages)
          : side.messages;
    }
    return withBodies ? w.bodies.searchable(w.view!, w.messages) : w.messages;
  }

  bool paging = false, failed = false;
  Future<void> olderReader() async {
    if (paging) return;
    setState(() {
      paging = true;
      failed = false;
    });
    try {
      if (widget.window != null) {
        await widget.window!.load(earlier: true);
      } else {
        await widget.side!.older();
      }
    } catch (_) {
      failed = true;
    } finally {
      widget.onPage?.call();
      if (mounted) setState(() => paging = false);
    }
  }

  Future<void> seek() async {
    final w = widget.w;
    FocusScope.of(context).unfocus();
    final route = ModalRoute.of(context);
    final mark = w.location;
    final epoch = ++seeking;
    bool valid() =>
        mounted && epoch == seeking && current && route?.isCurrent == true;
    while (valid() &&
        w.location == mark &&
        w.before.isNotEmpty &&
        !w.historyPaused &&
        !w.reading &&
        !w.seeking) {
      final before = w.before;
      final found = await w.seekBookmark(stillHere: valid);
      if (!mounted || !valid()) return;
      if (found) {
        Navigator.pop(context);
        return;
      }
      if (w.historyPaused ||
          w.location != mark ||
          w.readableLocation != null ||
          w.messages.any((row) => row['key'] == mark?.key)) {
        return;
      }
      final more = w.before.isNotEmpty && w.before != before;
      final again = await searchIssue(
        context,
        title: '跨页未找到原位置',
        detail: more ? '未找到上次阅读的消息，每次最多读取 10 页。可继续查找。' : '未找到上次阅读的消息，已保留当前位置。',
        action: more ? '继续查找' : null,
      );
      if (!again || !more) return;
    }
  }

  Future<void> changedHit() async {
    final epoch = revision;
    if (await searchIssue(context) &&
        mounted &&
        current &&
        epoch == revision &&
        ModalRoute.of(context)?.isCurrent == true) {
      change(editor.text, submit: true);
    }
  }

  void move(MessageHit hit, int index, double extent, int epoch) {
    if (!mounted ||
        !current ||
        epoch != revision ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final rows = messages(withBodies: true);
    final row = rows.where(hit.position.matches).singleOrNull;
    if (row == null || findMessages([row], query).isEmpty) {
      changedHit();
      return;
    }
    selected.value = hit.position;
    final list = results.currentContext?.findRenderObject();
    if (list is! RenderSliver || !list.attached || !scroll.hasClients) return;
    final pin = bar.currentContext?.size?.height ?? 0;
    final top = list.constraints.precedingScrollExtent + index * extent;
    final pos = scroll.position;
    final desired = top < pos.pixels + pin
        ? top - pin
        : top + extent > pos.pixels + pos.viewportDimension
        ? top + extent - pos.viewportDimension
        : pos.pixels;
    if (desired != pos.pixels) {
      scroll.jumpTo(desired.clamp(pos.minScrollExtent, pos.maxScrollExtent));
    }
  }

  @override
  void dispose() {
    pending?.cancel();
    editor.dispose();
    selected.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w;
    final color = Theme.of(context).colorScheme;
    final side = widget.side, window = widget.window;
    final offline = widget.offline;
    final primary = side == null && window == null && offline == null;
    void open(ReadingPosition mark) {
      if (!mounted ||
          ModalRoute.of(context)?.isCurrent != true ||
          !current ||
          paging ||
          pending != null) {
        return;
      }
      if (mark is SearchCursor &&
          (mark.term != query.trim() ||
              mark.move(0, messages(withBodies: true)) == null)) {
        changedHit();
        return;
      }
      if (!primary) {
        Navigator.pop(context, mark);
        return;
      }
      if (w.locate(widget.ticket, mark)) {
        Navigator.pop(context);
      } else {
        changedHit();
      }
    }

    return ListenableBuilder(
      listenable: w,
      builder: (context, _) {
        final live = current;
        final ready = pending == null && query.trim().isNotEmpty;
        final data = messages(withBodies: ready);
        final token = revision;
        final before = offline != null
            ? ''
            : window?.before ?? side?.before ?? w.before;
        final loading = primary ? w.reading : paging;
        final hits = live && ready
            ? findMessages(data, query)
            : const <MessageHit>[];
        final paused = primary && w.historyPaused;
        final scaler = MediaQuery.textScalerOf(context);
        final extent = (scaler.scale(13) * 1.3 + scaler.scale(16) * 2.6 + 20)
            .ceilToDouble();
        final location = primary ? w.location : null;
        final target = primary ? w.readableLocation : null;
        final canRestore = target != null;
        final changed =
            location != null &&
            !canRestore &&
            w.messages.any((r) => r['key'] == location.key);
        return Scaffold(
          appBar: AppBar(
            title: Text(
              offline != null
                  ? '查找离线内容'
                  : window != null
                  ? '搜索窗口内容'
                  : primary
                  ? '搜索对话内容'
                  : '搜索侧聊内容',
            ),
          ),
          body: SafeArea(
            child: !live
                ? const Center(child: Text('会话已变化，请返回聊天'))
                : CustomScrollView(
                    key: ValueKey(widget.ticket),
                    controller: scroll,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    slivers: [
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          child: TextField(
                            controller: editor,
                            autofocus: true,
                            maxLength: 200,
                            textInputAction: TextInputAction.search,
                            onChanged: change,
                            onSubmitted: (text) => change(text, submit: true),
                            decoration: InputDecoration(
                              hintText: '搜索已载入的消息',
                              prefixIcon: const Icon(Icons.search),
                              counterText: '',
                              filled: true,
                              border: const OutlineInputBorder(
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                      ),
                      PinnedHeaderSliver(
                        child: Material(
                          key: bar,
                          color: Theme.of(context).scaffoldBackgroundColor,
                          child: ValueListenableBuilder<ReadingPosition?>(
                            valueListenable: selected,
                            builder: (context, mark, _) {
                              final index = mark == null
                                  ? 0
                                  : hits.indexWhere(
                                      (h) =>
                                          h.position.key == mark.key &&
                                          h.position.version == mark.version,
                                    );
                              void step(int delta) {
                                final next = (index + delta) % hits.length;
                                move(hits[next], next, extent, token);
                              }

                              if (index < 0 && ready) {
                                return ListTile(
                                  title: const Text('搜索结果已变化'),
                                  onTap: () =>
                                      change(editor.text, submit: true),
                                  trailing: const Text('重新搜索'),
                                );
                              }
                              final enabled = hits.length > 1 && !loading;
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    TextButton(
                                      onPressed: enabled
                                          ? () => step(-1)
                                          : null,
                                      child: const Text('上一条'),
                                    ),
                                    Text(
                                      hits.isEmpty
                                          ? '0 / 0'
                                          : '${index + 1} / ${hits.length}',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.labelLarge,
                                    ),
                                    TextButton(
                                      onPressed: enabled ? () => step(1) : null,
                                      child: const Text('下一条'),
                                    ),
                                    Tooltip(
                                      message: '清空搜索',
                                      child: TextButton(
                                        onPressed: query.isEmpty
                                            ? null
                                            : () {
                                                editor.clear();
                                                change('');
                                              },
                                        child: const Text('清空'),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      if (pending != null)
                        const SliverToBoxAdapter(
                          child: LinearProgressIndicator(
                            semanticsLabel: '正在查找',
                          ),
                        )
                      else
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 4, 16, 10),
                            child: Text(
                              offline != null
                                  ? '本机副本 · ${query.trim().isEmpty ? data.length : hits.length} 条记录，点按结果查看上下文'
                                  : '已加载 ${data.length} 条${query.trim().isEmpty ? '' : ' · 匹配 ${hits.length} 条'}\n仅搜索已加载的内容，长消息以当前可见正文为准。',
                              style: TextStyle(color: color.onSurfaceVariant),
                            ),
                          ),
                        ),
                      if (location != null && query.trim().isEmpty)
                        SliverToBoxAdapter(
                          child: ListTile(
                            leading: const Icon(Icons.bookmark_border),
                            title: Text(
                              w.seeking
                                  ? '正在查找，点按取消'
                                  : canRestore
                                  ? '返回上次阅读位置'
                                  : changed
                                  ? '上次阅读的消息已变化'
                                  : w.before.isEmpty
                                  ? '未找到上次阅读的消息'
                                  : '跨页查找上次阅读位置',
                            ),
                            subtitle:
                                !w.seeking &&
                                    !changed &&
                                    !canRestore &&
                                    w.before.isNotEmpty
                                ? const Text('每次最多读取 10 页，可继续查找')
                                : null,
                            onTap: w.seeking
                                ? () {
                                    seeking++;
                                    w.cancelSeek();
                                  }
                                : canRestore
                                ? () => open(target)
                                : !changed &&
                                      !paused &&
                                      !w.reading &&
                                      w.before.isNotEmpty
                                ? seek
                                : null,
                          ),
                        ),
                      if (primary ? w.inlineHistoryError : failed)
                        const SliverToBoxAdapter(
                          child: Center(child: Text('加载失败，请稍后重试')),
                        ),
                      if (paused)
                        SliverToBoxAdapter(
                          child: TextButton(
                            onPressed: loading ? null : w.retryHistory,
                            child: Text(w.historyPrompt),
                          ),
                        )
                      else if (before.isNotEmpty)
                        SliverToBoxAdapter(
                          child: TextButton.icon(
                            onPressed: loading
                                ? null
                                : primary
                                ? w.older
                                : olderReader,
                            icon: const Icon(Icons.history),
                            label: Text(loading ? '读取中…' : '加载更早的消息并搜索'),
                          ),
                        ),
                      if (ready && hits.isEmpty)
                        const SliverToBoxAdapter(
                          child: Center(child: Text('已加载内容中没有匹配项')),
                        ),
                      ValueListenableBuilder<ReadingPosition?>(
                        valueListenable: selected,
                        builder: (context, mark, _) =>
                            SliverFixedExtentList.builder(
                              key: results,
                              itemExtent: extent,
                              itemCount: hits.length,
                              itemBuilder: (_, i) {
                                final hit = hits[i];
                                final active = mark == null
                                    ? i == 0
                                    : hit.position.key == mark.key &&
                                          hit.position.version == mark.version;
                                return ListTile(
                                  dense: true,
                                  selected: active,
                                  selectedTileColor: color.primaryContainer
                                      .withValues(alpha: .32),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  title: Text(
                                    hit.label,
                                    style: TextStyle(
                                      color: color.primary,
                                      fontSize: 13,
                                      height: 1.3,
                                    ),
                                  ),
                                  subtitle: Text.rich(
                                    TextSpan(
                                      children: [
                                        TextSpan(
                                          text: hit.preview.substring(
                                            0,
                                            hit.start,
                                          ),
                                        ),
                                        TextSpan(
                                          text: hit.preview.substring(
                                            hit.start,
                                            hit.end,
                                          ),
                                          style: TextStyle(
                                            backgroundColor:
                                                color.primaryContainer,
                                            color: color.onPrimaryContainer,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        TextSpan(
                                          text: hit.preview.substring(hit.end),
                                        ),
                                      ],
                                    ),
                                    style: TextStyle(
                                      color: color.onSurface,
                                      fontSize: 16,
                                      height: 1.3,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  onTap: paging
                                      ? null
                                      : () {
                                          if (token == revision) {
                                            open(
                                              SearchCursor.at(
                                                hits,
                                                i,
                                                origin: origin,
                                              ),
                                            );
                                          }
                                        },
                                );
                              },
                            ),
                      ),
                      SliverToBoxAdapter(
                        child: ListTile(
                          title: const Text('返回查找前的位置'),
                          onTap: () => Navigator.maybePop(context),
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
