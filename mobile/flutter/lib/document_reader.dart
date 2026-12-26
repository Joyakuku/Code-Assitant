import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'document_markdown.dart';
import 'documents.dart';

const maxDocumentDepth = 12;
bool markdownDocument(String name) =>
    RegExp(r'\.(md|markdown)$', caseSensitive: false).hasMatch(name);

// Never map an attachment name to a path. Only verified archive bytes enter
// this decoder. HTML and scripts use the same inert source view as plain text.
String? offlineText(Uint8List bytes) {
  if (bytes.length > 2 * mib) return null;
  try {
    final value = utf8.decode(bytes);
    return RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]').hasMatch(value)
        ? null
        : value;
  } on FormatException {
    return null;
  }
}

// A line may span multiple visual rows. Store offsets instead of duplicating
// large bodies or allocating an object per newline. Filtering is performed on
// logical lines so a match can straddle the boundary between two pieces.
class SourceIndex {
  SourceIndex(this.text) {
    final offsets = <int>[0];
    int start = 0;
    while (start < text.length) {
      final end = text.indexOf('\n', start);
      if (end < 0 || end + 1 == text.length) break;
      offsets.add(end + 1);
      start = end + 1;
    }
    starts = Uint32List.fromList(offsets);
  }
  final String text;
  late final Uint32List starts;
  int get length => text.isEmpty ? 0 : starts.length;
  int end(int index) {
    int stop = index + 1 < length ? starts[index + 1] : text.length;
    if (stop > starts[index] && text.codeUnitAt(stop - 1) == 10) {
      stop--;
      if (stop > starts[index] && text.codeUnitAt(stop - 1) == 13) stop--;
    }
    return stop;
  }

  String line(int index) => text.substring(starts[index], end(index));
  List<int>? matches(String needle) {
    if (needle.isEmpty) return null;
    final pattern = needle.toLowerCase();
    return [
      for (int i = 0; i < length; i++)
        if (line(i).toLowerCase().contains(pattern)) i,
    ];
  }

  int pieceEnd(int pos, int stop) {
    int limit = min(pos + 2048, stop);
    if (limit < stop && (text.codeUnitAt(limit - 1) & 0xfc00) == 0xd800) {
      limit--;
    }
    return limit;
  }
}

// Only very long lines need extra entries. The slivers can lazily lay out
// a single multi-megabyte line without first building all of its fragments.
class SourceRows {
  SourceRows(this.index, String query) : matches = index.matches(query) {
    int extra = 0;
    for (int i = 0; i < count; i++) {
      final n = matches?[i] ?? i;
      int pos = index.starts[n];
      final stop = index.end(n);
      while (stop - pos > 2048) {
        pos = index.pieceEnd(pos, stop);
        continuations.add((row: i + (++extra), offset: pos));
      }
    }
  }
  final SourceIndex index;
  final List<int>? matches;
  final continuations = <({int row, int offset})>[];
  int get count => matches?.length ?? index.length;
  int get length => count + continuations.length;
  int firstRow(int logical) {
    int row = logical;
    for (final part in continuations) {
      if (part.row > row) break;
      row++;
    }
    return row;
  }

  ({int line, bool first, String text}) at(int row) {
    int lo = 0, hi = continuations.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (continuations[mid].row <= row) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final n = matches?[row - lo] ?? row - lo;
    final first = lo == 0 || continuations[lo - 1].row != row;
    final start = first ? index.starts[n] : continuations[lo - 1].offset;
    return (
      line: n,
      first: first,
      text: index.text.substring(start, index.pieceEnd(start, index.end(n))),
    );
  }
}

enum DocumentMode { rendered, plain, filtered }

class DocumentReader extends StatefulWidget {
  const DocumentReader({
    super.key,
    required this.text,
    required this.source,
    required this.fontSize,
    this.onLink,
    this.onReload,
    this.initialFilter = '',
    this.initialRendered = 0,
    this.initialPlain = 0,
    this.initialFiltered = 0,
    this.onPosition,
    this.diff = false,
    this.compactDiff = false,
    this.line = 0,
  });
  final String text;
  final String initialFilter;
  final double initialRendered, initialPlain, initialFiltered;
  final void Function(DocumentMode mode, double offset, String filter)?
  onPosition;
  final bool source, diff, compactDiff;
  final int line;
  final double fontSize;
  final ValueChanged<String>? onLink;
  final VoidCallback? onReload;
  @override
  State<DocumentReader> createState() => _DocumentReaderState();
}

class _DocumentReaderState extends State<DocumentReader> {
  // Route-local storage. Switching modes removes the hidden view and its
  // focus/selection, while retaining independent offsets for both modes.
  PageStorageBucket storage = PageStorageBucket();
  final search = TextEditingController();
  SourceIndex? index;
  DocumentBlocks? blocks;
  Future<DocumentBlocks?>? pending;
  bool failed = false;

  void preparePreview() {
    if (widget.source || blocks != null || failed || pending != null) return;
    if (widget.text.length <= DocumentBlocks.backgroundThreshold) {
      try {
        blocks = DocumentBlocks.parse(widget.text);
      } catch (_) {
        failed = true;
      }
    } else {
      final work = DocumentBlocks.load(
        widget.text,
      ).then<DocumentBlocks?>((result) => result, onError: (Object _) => null);
      pending = work;
      work.then((result) {
        if (!mounted || pending != work) return;
        setState(() {
          pending = null;
          blocks = result;
          failed = result == null;
        });
      });
    }
  }

  Widget rendered() {
    final data = blocks;
    if (failed) {
      return const Center(child: Text('无法渲染该文档，请切换到源码查看。'));
    }
    if (data == null) {
      return const Center(
        child: CircularProgressIndicator(semanticsLabel: '正在排版文档'),
      );
    }
    return ListView.builder(
      key: const PageStorageKey('rendered'),
      controller: _controller(DocumentMode.rendered),
      padding: const EdgeInsets.all(16),
      itemCount: data.nodes.length,
      itemBuilder: (context, i) => Padding(
        padding: EdgeInsets.only(top: i == 0 ? 0 : 12),
        // SelectableText has its own scroll position. Keep it from
        // reading or overwriting the outer list's PageStorageKey.
        child: PageStorage(
          bucket: PageStorageBucket(),
          child: data.render(i, widget.fontSize, widget.onLink),
        ),
      ),
    );
  }

  SourceRows? visible, unfiltered;
  int revision = 0;
  final _controllers = <DocumentMode, ScrollController>{};

  @override
  void initState() {
    super.initState();
    preparePreview();
    if (widget.initialFilter.isNotEmpty) {
      search.text = widget.initialFilter;
      index = SourceIndex(widget.text);
      visible = SourceRows(index!, search.text);
    }
  }

  ScrollController? _controller(DocumentMode mode) {
    if (widget.onPosition == null) return null;
    return _controllers.putIfAbsent(mode, () {
      final controller = ScrollController(
        initialScrollOffset: switch (mode) {
          DocumentMode.rendered => widget.initialRendered,
          DocumentMode.plain => widget.initialPlain,
          DocumentMode.filtered => revision == 0 ? widget.initialFiltered : 0,
        },
      );
      controller.addListener(() {
        if (!mounted || controller.positions.length != 1) return;
        widget.onPosition?.call(mode, controller.offset, search.text);
      });
      return controller;
    });
  }

  void _clearControllers() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    _controllers.clear();
  }

  @override
  void didUpdateWidget(DocumentReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.line != widget.line ||
        oldWidget.diff != widget.diff) {
      _clearControllers();
      storage = PageStorageBucket();
      index = null;
      blocks = null;
      pending = null;
      failed = false;
      visible = unfiltered = null;
      filterStorage = PageStorageBucket();
      search.clear();
      revision++;
    }
    preparePreview();
  }

  @override
  void dispose() {
    _clearControllers();
    search.dispose();
    super.dispose();
  }

  void filter(String value) {
    _controllers.remove(DocumentMode.filtered)?.dispose();
    widget.onPosition?.call(DocumentMode.filtered, 0, value);
    setState(() {
      visible = value.isEmpty ? unfiltered : SourceRows(index!, value);
      filterStorage = PageStorageBucket();
      revision++;
    });
  }

  @override
  Widget build(BuildContext context) {
    return PageStorage(
      key: ObjectKey(storage),
      bucket: storage,
      child: widget.source ? source(context) : rendered(),
    );
  }

  // Open a compact review at its first actual change. The preamble and
  // context remain reachable by scrolling back, with no synthetic selection.
  int _firstChange(SourceIndex lines) {
    bool hunk = false;
    for (final (index, start) in lines.starts.indexed) {
      if (lines.text.startsWith('@@', start)) hunk = true;
      if (hunk &&
          (lines.text.startsWith('-', start) ||
              lines.text.startsWith('+', start))) {
        return index;
      }
    }
    return 0;
  }

  Widget source(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final lines = index ??= SourceIndex(widget.text);
    final all = unfiltered ??= SourceRows(lines, '');
    final rows = visible ?? all;
    final matches = rows.matches;
    final count = rows.count;
    final selected = widget.line;
    final pivot = matches == null && selected > 0 && selected <= lines.length
        ? rows.firstRow(selected - 1)
        : widget.compactDiff && widget.diff
        ? rows.firstRow(_firstChange(lines))
        : 0;
    const center = ValueKey('line');
    final style = TextStyle(
      fontSize: widget.fontSize - 2,
      height: 1.55,
      fontFamily: 'monospace',
    );
    final digits = lines.length.toString().length;
    final gutter = max(
      32.0,
      MediaQuery.textScalerOf(context).scale(12) * digits * .65 + 6,
    );
    Widget row(int i) {
      final part = rows.at(i);
      final n = part.line;
      final prefix = widget.diff
          ? lines.text.substring(
              lines.starts[n],
              min(lines.starts[n] + 2, lines.end(n)),
            )
          : '';
      final selectedRow = n + 1 == selected;
      final color = selectedRow || prefix == '@@'
          ? colors.primaryContainer
          : prefix.startsWith('+')
          ? const Color(0x2528ad5b)
          : prefix.startsWith('-')
          ? colors.error.withValues(alpha: .12)
          : Colors.transparent;
      return ColoredBox(
        color: color,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: gutter,
                child: SelectionContainer.disabled(
                  child: !part.first
                      ? const SizedBox.shrink()
                      : Text(
                          '${n + 1}',
                          textAlign: TextAlign.right,
                          semanticsLabel:
                              '第 ${n + 1} 行${selectedRow ? '，已定位' : ''}',
                          style: TextStyle(
                            color: colors.onSurfaceVariant,
                            fontSize: 12,
                            height: 1.75,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(part.text, style: style)),
            ],
          ),
        ),
      );
    }

    final scroll = CustomScrollView(
      controller: _controller(
        matches == null ? DocumentMode.plain : DocumentMode.filtered,
      ),
      key: matches == null
          ? const PageStorageKey('source')
          : ValueKey(revision),
      primary: false,
      center: center,
      slivers: [
        if (pivot > 0)
          SliverList.builder(
            itemCount: pivot,
            itemBuilder: (_, i) => row(pivot - 1 - i),
          ),
        SliverList.builder(
          key: center,
          itemCount: rows.length - pivot,
          itemBuilder: (_, i) => row(pivot + i),
        ),
      ],
    );
    if (widget.compactDiff && widget.diff) return scroll;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: search,
                  onChanged: filter,
                  decoration: InputDecoration(
                    hintText: '筛选行',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: matches == null
                        ? null
                        : IconButton(
                            tooltip: '清除行筛选',
                            onPressed: () {
                              search.clear();
                              filter('');
                            },
                            icon: const Icon(Icons.clear),
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * .32,
                ),
                child: Text(
                  '$count 行',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
            ],
          ),
        ),
        if (selected > lines.length &&
            matches == null &&
            widget.onReload != null)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '文件中已没有第 $selected 行',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              TextButton(onPressed: widget.onReload, child: const Text('重新读取')),
            ],
          )
        else if (selected > 0 && matches == null)
          Text(
            selected > lines.length ? '第 $selected 行超出文件范围' : '第 $selected 行',
            style: Theme.of(context).textTheme.labelLarge,
          ),
        Expanded(
          child: count == 0
              ? const Center(child: Text('没有匹配的行'))
              : SelectionArea(
                  child: matches == null
                      ? scroll
                      : PageStorage(
                          bucket: filterStorage,
                          child: KeyedSubtree(
                            key: PageStorageKey(revision),
                            child: scroll,
                          ),
                        ),
                ),
        ),
      ],
    );
  }

  PageStorageBucket filterStorage = PageStorageBucket();
}
