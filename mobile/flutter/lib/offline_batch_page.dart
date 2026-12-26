import 'package:flutter/material.dart';
import 'offline_capture.dart';

class OfflineBatchPage extends StatefulWidget {
  const OfflineBatchPage(this.job, {super.key});
  final OfflineBatch job;
  @override
  State<OfflineBatchPage> createState() => _OfflineBatchPageState();
}

class _OfflineBatchPageState extends State<OfflineBatchPage> {
  OfflineBatch get job => widget.job;
  final selected = <String>{};
  String query = '', issue = '';
  bool running = false, done = false;
  bool processes = false, attachments = false;
  void refresh() {
    if (mounted) setState(() {});
  }

  Future<void> start() async {
    if (running || done || selected.isEmpty || !job.current) return;
    FocusScope.of(context).unfocus();
    setState(() => running = true);
    try {
      await job.run(
        selected,
        refresh,
        processes: processes,
        attachments: attachments,
      );
    } catch (_) {
      issue = '无法核对离线存储或当前连接';
    }
    if (mounted) {
      setState(() {
        running = false;
        done = true;
      });
    }
  }

  Widget options() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('同时保存执行详情'),
        value: processes,
        onChanged: (v) => setState(() => processes = v == true),
      ),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('同时保存附件'),
        value: attachments,
        onChanged: (v) => setState(() => attachments = v == true),
      ),
    ],
  );

  @override
  void dispose() {
    job.cancelled = true;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: job.w,
    builder: (context, _) {
      final current = job.current;
      final choosing = !done && !running && current;
      final keyboard = MediaQuery.viewInsetsOf(context).bottom;
      final height =
          MediaQuery.sizeOf(context).height -
          MediaQuery.paddingOf(context).vertical -
          keyboard;
      final scrollOptions = choosing && height < 520;
      final rows = job.candidates
          .where(
            (c) =>
                current &&
                (choosing
                    ? '${c.project} ${c.title}'.toLowerCase().contains(query)
                    : selected.contains(c.key)),
          )
          .toList();
      final all =
          rows.isNotEmpty && rows.every((c) => selected.contains(c.key));
      final completed =
          job.saved.length + job.skipped.length + job.failed.length;
      return PopScope(
        canPop: !running,
        child: Scaffold(
          appBar: AppBar(title: const Text('批量保存对话')),
          body: SafeArea(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: rows.length + (scrollOptions ? 2 : 1),
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (choosing) ...[
                          Text(
                            '${job.entry.name} · 已加载 ${job.candidates.length} 条对话',
                          ),
                          const SizedBox(height: 8),
                          const Text('逐个读取历史，默认只保留执行摘要和附件名称。跳过已有副本，不会打开或接续对话。'),
                          const SizedBox(height: 16),
                          TextField(
                            onChanged: (v) =>
                                setState(() => query = v.trim().toLowerCase()),
                            decoration: const InputDecoration(
                              hintText: '搜索项目或对话',
                              filled: true,
                              prefixIcon: Icon(Icons.search),
                            ),
                          ),
                          TextButton(
                            onPressed: rows.isEmpty
                                ? null
                                : () => setState(() {
                                    final keys = rows.map((c) => c.key);
                                    if (all) {
                                      selected.removeAll(keys);
                                    } else {
                                      selected.addAll(keys);
                                    }
                                  }),
                            child: Text(
                              rows.isEmpty
                                  ? '没有匹配的对话'
                                  : all
                                  ? '取消选择本页'
                                  : '全选本页',
                            ),
                          ),
                        ] else ...[
                          if (running) ...[
                            LinearProgressIndicator(
                              value: completed / selected.length,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              !current
                                  ? '正在停止…'
                                  : job.title.isEmpty
                                  ? job.status
                                  : '${job.title} · ${job.status}',
                            ),
                          ],
                          if (issue.isNotEmpty) Text(issue),
                          if (!current && !running)
                            Text(
                              job.cancelled
                                  ? '已停止，已保存的副本仍可阅读。'
                                  : '连接或对话已变化，已停止读取。',
                            ),
                          Text(
                            '已保存 ${job.saved.length} 份 · 已跳过 ${job.skipped.length} 份 · 未确认 ${job.failed.length} 份',
                          ),
                          if (done && job.saved.isNotEmpty) ...[
                            if (processes) Text('已保存 ${job.stepCount} 条执行详情。'),
                            if (attachments)
                              Text('已保存 ${job.savedFiles} 个附件。未匹配或超限的附件仅保留名称。'),
                          ],
                        ],
                      ],
                    ),
                  );
                }
                if (index > rows.length) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: options(),
                  );
                }
                final c = rows[index - 1];
                if (choosing) {
                  return CheckboxListTile(
                    value: selected.contains(c.key),
                    title: Text(c.title),
                    subtitle: Text(c.project),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        selected.add(c.key);
                      } else {
                        selected.remove(c.key);
                      }
                    }),
                  );
                }
                final ok = job.saved.contains(c.key),
                    failed = job.failed.contains(c.key),
                    skip = job.skipped.contains(c.key);
                return ListTile(
                  leading: Icon(
                    ok
                        ? Icons.offline_pin_outlined
                        : failed
                        ? Icons.error_outline
                        : skip
                        ? Icons.skip_next
                        : Icons.schedule,
                  ),
                  title: Text(c.title),
                  subtitle: Text(
                    ok
                        ? '已保存'
                        : failed
                        ? '未确认，未自动重试。请核对权限、历史和本机空间。'
                        : skip
                        ? '已有本机副本'
                        : running
                        ? '等待完成'
                        : '未完成',
                  ),
                );
              },
            ),
          ),
          bottomNavigationBar: SafeArea(
            top: false,
            minimum: EdgeInsets.only(bottom: keyboard),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: choosing
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!scrollOptions) options(),
                        FilledButton(
                          onPressed: selected.isEmpty ? null : start,
                          child: Text('保存所选对话（${selected.length}）'),
                        ),
                      ],
                    )
                  : running
                  ? OutlinedButton(
                      onPressed: !current
                          ? null
                          : () => setState(() => job.cancelled = true),
                      child: const Text('停止读取'),
                    )
                  : FilledButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('完成'),
                    ),
            ),
          ),
        ),
      );
    },
  );
}
