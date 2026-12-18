import 'dart:async';
import 'transport.dart';
import 'search_controls.dart';
import 'package:flutter/material.dart';
import 'reading_position.dart';
import 'offline.dart';
import 'passive_scope.dart';
import 'side_chat.dart';
import 'workbench.dart';

class MessageSearch extends StatefulWidget {
  const MessageSearch(this.w, this.ticket, {super.key})
    : offline = null,
      side = null,
      window = null,
      onPage = null;
  MessageSearch.side(SideReader reader, {super.key})
    : offline = null,
      w = reader.w,
      ticket = reader.w.generation,
      side = reader,
      window = null,
      onPage = null;
  MessageSearch.window(WindowReader reader, this.onPage, {super.key})
    : offline = null,
      w = reader.w,
      ticket = reader.ticket,
      window = reader,
      side = null;
  const MessageSearch.offline(this.w, this.ticket, SavedChat saved, {super.key})
    : offline = saved,
      window = null,
      side = null,
      onPage = null;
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

  @override
  void initState() {
    super.initState();
    // Capture before the search page can load older messages.
    if (widget.offline == null &&
        widget.window == null &&
        widget.side == null) {
      origin = widget.w.location;
    }
  }

  void change(String text, {bool submit = false}) {
    pending?.cancel();
    final token = ++revision;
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

  List<Json> messages({required bool withBodies}) {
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
    final found = await w.seekBookmark(
      stillHere: () => mounted && route?.isCurrent == true,
    );

    if (!mounted || widget.ticket != w.generation || !found) return;
    if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
  }

  @override
  void dispose() {
    pending?.cancel();
    editor.dispose();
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
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('消息已变化，请重新搜索')));
        return;
      }
      if (!primary) {
        Navigator.pop(context, mark);
        return;
      }
      if (w.locate(widget.ticket, mark)) {
        Navigator.pop(context);
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('消息已变化，请重新搜索')));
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
                              hintText: '搜索消息和附件名称',
                              prefixIcon: const Icon(Icons.search),
                              counterText: '',
                              suffixIcon: query.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: '清空搜索',
                                      onPressed: () {
                                        editor.clear();
                                        change('');
                                      },
                                      icon: const Icon(Icons.clear),
                                    ),
                              filled: true,
                              border: const OutlineInputBorder(
                                borderSide: BorderSide.none,
                              ),
                            ),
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
                                ? w.cancelSeek
                                : canRestore
                                ? () => open(target)
                                : !changed && !w.reading && w.before.isNotEmpty
                                ? seek
                                : null,
                          ),
                        ),
                      if (primary ? w.error == '无法加载更早的消息' : failed)
                        const SliverToBoxAdapter(
                          child: Center(child: Text('加载失败，请稍后重试')),
                        ),
                      if (before.isNotEmpty)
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
                      SliverList.builder(
                        itemCount: hits.length,
                        itemBuilder: (_, i) {
                          final hit = hits[i];
                          return ListTile(
                            title: Text(
                              hit.label,
                              style: TextStyle(
                                color: color.primary,
                                fontSize: 13,
                              ),
                            ),
                            subtitle: Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: hit.preview.substring(0, hit.start),
                                  ),
                                  TextSpan(
                                    text: hit.preview.substring(
                                      hit.start,
                                      hit.end,
                                    ),
                                    style: TextStyle(
                                      backgroundColor: color.primaryContainer,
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
                              ),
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
                    ],
                  ),
          ),
        );
      },
    );
  }
}
