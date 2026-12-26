import 'search_controls.dart';
import 'search_mark.dart';
import 'package:flutter/material.dart';
import 'conversation.dart';
import 'message_search.dart';
import 'turn_folding.dart';
import 'answers.dart';
import 'reading_position.dart';
import 'gateway.dart';
import 'passive_scope.dart';
import 'transport.dart';
import 'workbench.dart';

Map<String, String> copyChoices(Chat chat) {
  final host = chat.entry.host;
  return {
    if (!chat.entry.deep && !host.startsWith('wsl:'))
      '会话链接':
          'codex://threads/${chat.id}${host == 'local' ? '' : '?hostId=${Uri.encodeComponent(host)}'}',
    '会话 ID': chat.id,
    '会话标题': chat.title,
    if (str(chat.row['cwd']).isNotEmpty) '工作目录': chat.row['cwd'],
  };
}

// The nested navigator keeps details, patches and code previews inside the
// reader. Invalidating the parent route closes the entire stack together.
Future<void> showSessionWindow(
  BuildContext context,
  Workbench w,
  Chat chat, {
  String? expectedBinding,
}) async {
  final reader = WindowReader(w, chat, expectedBinding: expectedBinding);
  final navigator = Navigator.of(context);
  final inner = GlobalKey<NavigatorState>();
  late final DialogRoute<void> route;
  void close() {
    reader.cancelled = true;
    if (route.isActive) navigator.removeRoute(route);
  }

  void invalidate() {
    if (!reader.current) close();
  }

  route = DialogRoute<void>(
    context: context,
    builder: (ctx) {
      final compact = MediaQuery.sizeOf(ctx).shortestSide < 600;
      return Dialog(
        insetPadding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 40,
          vertical: compact ? 16 : 36,
        ),
        constraints: const BoxConstraints(maxWidth: 740, maxHeight: 940),
        clipBehavior: Clip.antiAlias,
        child: ScaffoldMessenger(
          child: NavigatorPopHandler<void>(
            onPopWithResult: (_) => inner.currentState?.pop(),
            child: Navigator(
              key: inner,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => SessionWindow(reader, close),
              ),
            ),
          ),
        ),
      );
    },
  );
  w.addListener(invalidate);
  try {
    await navigator.push(route);
  } finally {
    reader.cancelled = true;
    w.removeListener(invalidate);
  }
}

class SessionWindow extends StatefulWidget {
  const SessionWindow(this.reader, this.close, {super.key});
  final WindowReader reader;
  final VoidCallback close;
  @override
  State<SessionWindow> createState() => _SessionWindowState();
}

class _SessionWindowState extends State<SessionWindow> {
  final scroll = ScrollController(keepScrollOffset: false);
  bool failed = false;
  WindowReader get reader => widget.reader;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  Future<void> load({bool earlier = false}) async {
    if (reader.busy || !reader.current) return;
    setState(() => failed = false);
    try {
      await reader.load(earlier: earlier);
      if (!earlier && mounted && reader.current) latest();
    } catch (_) {
      failed = true;
    }
    if (mounted && reader.current) setState(() {});
  }

  final turns = TurnChoices();
  ReadingPosition? pivot;
  bool away = false;

  void latest() {
    motion++;
    setState(() {
      pivot = null;
      away = false;
    });
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  ReadingPosition? origin;
  double originPixels = 0;
  int motion = 0;
  bool returnFromSearch() {
    final point = origin;
    if (point != null && reader.messages.where(point.matches).length != 1) {
      return false;
    }
    reveal.cancel();
    final revision = ++motion;
    setState(() {
      pivot = turns.reveal = point;
      away = point != null || originPixels > 8;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !reader.current ||
          revision != motion ||
          !scroll.hasClients) {
        return;
      }
      final p = scroll.position;
      scroll.jumpTo(originPixels.clamp(p.minScrollExtent, p.maxScrollExtent));
    });
    return true;
  }

  Future<void> search([String term = '']) async {
    final initial = reader.snapshot;
    final point = pivot;
    final pixels = scroll.hasClients ? scroll.offset : 0.0;
    final found = await Navigator.push<ReadingPosition>(
      context,
      MaterialPageRoute(
        builder: (_) => MessageSearch.window(reader, () {
          if (mounted && reader.current) setState(() {});
        }, initialQuery: term),
      ),
    );
    if (!mounted || !reader.current || reader.snapshot != initial) return;
    if (found == null || !reader.messages.any(found.matches)) {
      setState(() {});
      return;
    }
    if (term.isEmpty) {
      origin = point == null
          ? null
          : ReadingPosition(point.key, point.version, point.offset);
      originPixels = pixels;
    }
    locate(found);
  }

  final reveal = SearchReveal();
  void locate(ReadingPosition found) {
    if (!mounted ||
        !reader.current ||
        reader.busy ||
        !reader.messages.any(found.matches)) {
      return;
    }
    setState(() {
      turns.reveal = found;
      pivot = found;
      away = true;
    });
    reveal.schedule(() => mounted && reader.current && pivot == found);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && reader.current && scroll.hasClients && pivot == found) {
        scroll.jumpTo(0);
      }
    });
  }

  Widget history(List<Json> original) {
    final snapshot = reader.snapshot;
    if (snapshot == null) return const SizedBox.shrink();
    final layout = turns.project(snapshot, original, collectAnswers(original));
    final data = layout.items;
    final parent = layout.hiddenBy[pivot?.key];
    if (parent != null) pivot = ReadingPosition.at(parent);
    final target = pivot;
    final start = target == null ? -1 : data.indexWhere(target.matches);
    const center = ValueKey('window-center');
    Widget row(Json item) => layout.decorate(
      item,
      SearchMark.apply(
        target,
        item,
        Message(
          reader.w,
          item,
          window: reader,
          turnOpen: layout.expanded.contains(item),
        ),
        reveal: reveal,
      ),
      (header) => setState(() => turns.toggle(header)),
      key: ValueKey((item['key'], item['version'])),
    );
    final earlier = SliverToBoxAdapter(
      child: Center(
        child: TextButton(
          onPressed: reader.busy ? null : () => load(earlier: true),
          child: const Text('读取更早消息'),
        ),
      ),
    );
    // Keep the latest view bottom-anchored. A search result becomes the
    // center sliver so earlier pages cannot shift the selected message.
    return Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: (event) {
            if (event.depth == 0 &&
                event is ScrollStartNotification &&
                event.dragDetails != null) {
              motion++;
              reveal.cancel();
            }
            if (event.depth == 0 && event is ScrollUpdateNotification) {
              final distance = start < 0
                  ? event.metrics.extentBefore
                  : event.metrics.extentAfter;
              if (away != (distance > 8)) setState(() => away = distance > 8);
            }
            return false;
          },
          child: start < 0
              ? Align(
                  alignment: Alignment.topCenter,
                  child: CustomScrollView(
                    key: const ValueKey('latest'),
                    shrinkWrap: true,
                    reverse: true,
                    controller: scroll,
                    slivers: [
                      const SliverToBoxAdapter(child: SizedBox(height: 16)),
                      SliverList.builder(
                        itemCount: data.length,
                        itemBuilder: (_, i) => row(data[data.length - 1 - i]),
                      ),
                      if (reader.before.isNotEmpty) earlier,
                    ],
                  ),
                )
              : CustomScrollView(
                  key: ValueKey(target!.encoded),
                  controller: scroll,
                  center: center,
                  slivers: [
                    if (reader.before.isNotEmpty) earlier,
                    if (start > 0)
                      SliverList.builder(
                        itemCount: start,
                        itemBuilder: (_, i) => row(data[start - 1 - i]),
                      ),
                    SliverList.builder(
                      key: center,
                      itemCount: data.length - start,
                      itemBuilder: (_, i) => row(data[start + i]),
                    ),
                    const SliverToBoxAdapter(child: SizedBox(height: 16)),
                  ],
                ),
        ),
        if (away || start >= 0)
          Positioned(
            right: 12,
            bottom: 10,
            child: IconButton.filledTonal(
              tooltip: '回到最新消息',
              onPressed: latest,
              icon: const Icon(Icons.arrow_downward),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = reader.messages;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              reader.chat.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(
              '只读 · ${reader.chat.project}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ],
        ),
        toolbarHeight: MediaQuery.textScalerOf(context).scale(14) > 22
            ? 86
            : 60,
        actions: [
          IconButton(
            tooltip: '搜索窗口内容',
            onPressed: reader.busy || failed || data.isEmpty ? null : search,
            icon: const Icon(Icons.search),
          ),
          IconButton(
            tooltip: '刷新只读窗口',
            onPressed: reader.busy ? null : load,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: '关闭只读窗口',
            onPressed: widget.close,
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      body: Column(
        children: [
          if (!failed)
            SearchControls(
              pivot,
              messages: () =>
                  reader.current && !reader.busy ? reader.messages : null,
              onMove: locate,
              onSearch: search,
              onReturn: returnFromSearch,
              onClose: () {
                final old = pivot;
                if (old != null) {
                  setState(
                    () => pivot = ReadingPosition(
                      old.key,
                      old.version,
                      old.offset,
                    ),
                  );
                }
              },
            ),
          if (reader.busy) const LinearProgressIndicator(),
          if (failed)
            Expanded(
              child: Center(
                child: TextButton.icon(
                  onPressed: load,
                  icon: const Icon(Icons.refresh),
                  label: const Text('无法核对原会话，点此重试'),
                ),
              ),
            )
          else if (data.isEmpty && !reader.busy)
            const Expanded(child: Center(child: Text('暂无消息')))
          else
            Expanded(child: history(data)),
        ],
      ),
    );
  }
}
