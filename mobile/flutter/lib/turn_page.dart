import 'package:flutter/material.dart';
import 'turn_review.dart';
import 'reading.dart';
import 'transport.dart';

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
    this.onTap,
    super.key,
  });
  final int count, added, removed;
  final String basis;
  final bool current;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.difference_outlined),
    title: Text('${current ? '本轮变更' : '历史变更'} · $count 个文件'),
    subtitle: Text('$basis    +$added    −$removed'),
    trailing: current ? const Icon(Icons.chevron_right) : null,
    onTap: onTap,
  );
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
