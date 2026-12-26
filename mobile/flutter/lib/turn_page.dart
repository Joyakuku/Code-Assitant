import 'package:flutter/material.dart';
import 'turn_review.dart';
import 'reading.dart';
import 'transport.dart';

// The workspace has its own horizontal insets. Only conversation rows
// (including read-only restore frames) need the message gutter.
class ConversationChanges extends StatelessWidget {
  ConversationChanges(this.card, String? binding, Json row, {this.actions})
    : _slot = binding == null ? null : (binding, row['key'], row['version']),
      super(key: ValueKey((row['key'], row['version'], row['turnId'])));
  final Widget card;
  final Widget? actions;
  // A route-local display preference. It never contains paths, grants or
  // the answer, and a replacement version cannot inherit an expanded card.
  final Object? _slot;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [card, ?actions],
    ),
  );
}

class ChangeTile extends StatelessWidget {
  const ChangeTile(this.reading, {super.key});
  final Reading reading;
  @override
  Widget build(BuildContext context) {
    final changes = TurnChanges.parse(reading.root);
    if (changes == null) {
      return const ListTile(
        leading: Icon(Icons.info_outline),
        title: Text('变更摘要不可用'),
      );
    }
    final review = TurnReview(reading);
    final current = review.current;
    return ChangeSummary(
      changes.files.length,
      changes.added,
      changes.removed,
      changes.basis,
      current,
      files: changes.files,
      key: ValueKey((reading.root['key'], reading.root['version'])),
      onTap: !current
          ? null
          : () {
              if (review.current) {
                Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => TurnPage(review, changes),
                  ),
                );
              }
            },
    );
  }
}

class ChangeSummary extends StatelessWidget {
  const ChangeSummary(
    this.count,
    this.added,
    this.removed,
    this.basis,
    this.current, {
    this.files = const [],
    this.onTap,
    super.key,
  });

  final int count, added, removed;
  final String basis;
  final bool current;
  final List<Json> files;
  final VoidCallback? onTap;

  Widget _counts(ColorScheme colors, int plus, int minus) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: Alignment.centerLeft,
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '+$plus',
            style: TextStyle(
              color: colors.brightness == Brightness.dark
                  ? const Color(0xff6cd997)
                  : const Color(0xff008342),
            ),
          ),
          TextSpan(
            text: ' -$minus',
            style: TextStyle(color: colors.error),
          ),
        ],
      ),
      maxLines: 1,
      semanticsLabel: '增加 $plus 行，删除 $minus 行',
      style: const TextStyle(
        fontSize: 13,
        height: 1.3,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    ),
  );

  Widget _file(ColorScheme colors, Json file) {
    final path = str(file['path']);
    final split = path.lastIndexOf(RegExp(r'[/\\]')) + 1;
    return Row(
      children: [
        Expanded(
          child: Tooltip(
            message: path,
            excludeFromSemantics: true,
            child: Semantics(
              label: path,
              excludeSemantics: true,
              child: LayoutBuilder(
                builder: (context, bounds) => Row(
                  children: [
                    if (split > 0)
                      Flexible(
                        child: Text(
                          path.substring(0, split),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: bounds.maxWidth * (split == 0 ? 1 : .85),
                      ),
                      child: Text(
                        path.substring(split),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: colors.onSurface),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 104),
          child: _counts(colors, file['added'] as int, file['removed'] as int),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final heading = '已编辑 $count 个文件';
    final info = current ? '本轮变更 · $basis' : '历史变更 · $basis';
    final lineHeight = (MediaQuery.textScalerOf(context).scale(14) * 1.5 + 12)
        .ceilToDouble();
    return Container(
      decoration: BoxDecoration(
        border: Border.all(width: .7, color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: LayoutBuilder(
              builder: (context, box) {
                // Keep the count and the action at their normal text size.
                // Reserve 82 + 5 for the action and 38 + 9 for the optional icon.
                final titleWidth =
                    MediaQuery.textScalerOf(context).scale(14) *
                    (heading.length - 1);
                return Row(
                  children: [
                    if (box.maxWidth >= 87 + 47 + titleWidth) ...[
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(9),
                          child: Icon(
                            Icons.difference_outlined,
                            size: 20,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: 9),
                    ],
                    Expanded(
                      child: Tooltip(
                        message: info,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              heading,
                              style: TextStyle(
                                fontSize: 14,
                                height: 1.4,
                                color: colors.onSurface,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            _counts(colors, added, removed),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    SizedBox(
                      width: 82,
                      height: 48,
                      child: onTap == null
                          ? Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  basis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            )
                          : Center(
                              child: OutlinedButton(
                                onPressed: onTap,
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: colors.onSurface,
                                  side: BorderSide(
                                    color: colors.outlineVariant,
                                    width: .7,
                                  ),
                                  minimumSize: const Size(76, 30),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(11),
                                  ),
                                  textStyle: const TextStyle(fontSize: 13),
                                ),
                                child: const FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text('查看变更'),
                                ),
                              ),
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
          Divider(height: 1, thickness: .7, color: colors.outlineVariant),
          // A retained screen stores counts, never file routes. Reserve the
          // same rows while the verified live projection is being reacquired.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: _ChangeFiles(
              count,
              files.length == count,
              lineHeight,
              (context, i) => i < files.length
                  ? _file(colors, files[i])
                  : Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: i.isEven ? .68 : .46,
                        child: Container(
                          height: 9,
                          decoration: BoxDecoration(
                            color: colors.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChangeFiles extends StatefulWidget {
  const _ChangeFiles(this.count, this.available, this.lineHeight, this.row);

  final int count;
  final bool available;
  final double lineHeight;
  final IndexedWidgetBuilder row;

  @override
  State<_ChangeFiles> createState() => _ChangeFilesState();
}

class _ChangeFilesState extends State<_ChangeFiles> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    final slot = context
        .findAncestorWidgetOfExactType<ConversationChanges>()
        ?._slot;
    final bucket = slot == null ? null : PageStorage.maybeOf(context);
    final open = bucket == null
        ? widget.available && expanded
        : bucket.readState(context, identifier: slot) == true;
    final count = widget.count;
    return Column(
      children: [
        if (open && count > 10 && widget.available)
          SizedBox(
            height: widget.lineHeight * 10,
            child: ListView.builder(
              primary: false,
              itemExtent: widget.lineHeight,
              itemCount: count,
              itemBuilder: widget.row,
            ),
          )
        else
          for (var i = 0; i < count && i < (open ? 10 : 5); i++)
            SizedBox(height: widget.lineHeight, child: widget.row(context, i)),
        if (count > 5)
          SizedBox(
            height: 48,
            child: widget.available
                ? TextButton(
                    onPressed: () => setState(() {
                      expanded = !open;
                      bucket?.writeState(context, expanded, identifier: slot);
                    }),
                    child: Text(
                      open ? '收起文件清单' : '查看全部 $count 个文件',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  )
                : Center(
                    child: Text(
                      open ? '共 $count 个文件' : '另有 ${count - 5} 个文件',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
          ),
      ],
    );
  }
}

class TurnPage extends StatefulWidget {
  const TurnPage(this.review, this.changes, {super.key});
  final TurnReview review;
  final TurnChanges changes;
  @override
  State<TurnPage> createState() => _TurnPageState();
}

class _TurnPageState extends State<TurnPage> {
  TurnPatch? patch;
  bool loading = false;
  String error = '';
  final scroll = ScrollController();
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  Future<void> read(int index) async {
    if (loading || !widget.review.current) return;
    final target = patch ?? TurnPatch(widget.changes, index);
    setState(() {
      patch = target;
      loading = true;
      error = '';
    });
    try {
      await widget.review.load(target);
    } catch (e) {
      if (mounted && patch == target) {
        error = e is StateError && e.message == '补丁超过阅读上限'
            ? '补丁超过 200 万字符，请在电脑查看。'
            : '未能核对变更，请返回对话刷新。';
      }
    } finally {
      if (mounted && patch == target) setState(() => loading = false);
    }
  }

  void back() {
    if (scroll.hasClients) scroll.jumpTo(0);
    setState(() {
      patch = null;
      loading = false;
      error = '';
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.review.reading.w,
    builder: (context, _) {
      final current = widget.review.current;
      final data = widget.changes;
      final diff = patch;
      final scheme = Theme.of(context).colorScheme;
      final dark = Theme.of(context).brightness == Brightness.dark;
      final file = diff == null ? null : data.files[diff.index];
      return PopScope(
        canPop: diff == null || !current,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) back();
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              file == null || !current ? '本轮变更' : str(file['path']),
              overflow: TextOverflow.ellipsis,
            ),
            leading: diff == null || !current
                ? null
                : BackButton(onPressed: back),
          ),
          body: SafeArea(
            child: !current
                ? const Center(child: Text('回合已更新，请返回对话'))
                : diff == null
                ? ListView.builder(
                    itemCount: data.files.length + 1,
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        return ListTile(
                          title: Text(
                            '${data.basis} · ${data.files.length} 个文件    +${data.added}    −${data.removed}',
                          ),
                          subtitle: const Text('来自本轮执行记录。工作区后续修改不会显示在这里。'),
                        );
                      }
                      final f = data.files[i - 1];
                      return ListTile(
                        title: Text(str(f['path'])),
                        subtitle: Text('+${f['added']}    −${f['removed']}'),
                        leading: const Icon(Icons.description_outlined),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => read(i - 1),
                      );
                    },
                  )
                : ListView.builder(
                    controller: scroll,
                    itemCount: diff.lines.length + 1,
                    itemBuilder: (context, i) {
                      if (i == diff.lines.length) {
                        if (loading) return const LinearProgressIndicator();
                        if (error.isNotEmpty) {
                          return ListTile(title: Text(error));
                        }
                        if (diff.next != null) {
                          return TextButton(
                            onPressed: () => read(diff.index),
                            child: const Text('继续读取变更'),
                          );
                        }
                        return diff.lines.isEmpty
                            ? const ListTile(title: Text('没有可显示的文本差异'))
                            : const SizedBox(height: 24);
                      }
                      final line = diff.lines[i];
                      final bg = switch (line.kind) {
                        'add' =>
                          dark
                              ? const Color(0xff133927)
                              : const Color(0xffdcf7e6),
                        'remove' =>
                          dark
                              ? const Color(0xff4a2026)
                              : const Color(0xffffe6e9),
                        'header' => scheme.surfaceContainerHigh,
                        _ => scheme.surface,
                      };
                      return Container(
                        color: bg,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 3,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 72,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Text(
                                  '${line.before ?? '·'}    ${line.after ?? '·'}',
                                  style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: SelectableText(
                                line.text,
                                textDirection: TextDirection.ltr,
                                style: TextStyle(
                                  color: scheme.onSurface,
                                  fontFamily: 'monospace',
                                  height: 1.45,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ),
      );
    },
  );
}

class PlanList extends StatelessWidget {
  const PlanList(this.row, {super.key, this.body});
  final Json row;
  final Json? body;
  @override
  Widget build(BuildContext context) {
    final steps = planSteps(row, body: body);
    if (steps.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '计划记录 · 已完成 ${steps.where((e) => e.status == 'completed').length}/${steps.length}',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (row['role'] != 'assistant')
          for (final step in steps)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: switch (step.status) {
                'completed' => const Icon(
                  Icons.check_circle_outline,
                  semanticLabel: '已完成',
                ),
                'in_progress' => const Icon(
                  Icons.timelapse,
                  semanticLabel: '进行中',
                ),
                _ => const Icon(
                  Icons.radio_button_unchecked,
                  semanticLabel: '待处理',
                ),
              },
              title: Text(step.text),
            ),
      ],
    );
  }
}
