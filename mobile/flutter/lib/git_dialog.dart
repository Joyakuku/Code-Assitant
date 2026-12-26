import 'package:flutter/material.dart';
import 'git_action.dart';
import 'project.dart' show ProjectResult;
import 'document_reader.dart' show DocumentReader;

class GitDialog extends StatefulWidget {
  const GitDialog(this.intent, {super.key});
  final GitIntent intent;
  @override
  State<GitDialog> createState() => _GitDialogState();
}

class _GitDialogState extends State<GitDialog> {
  final input = TextEditingController();
  bool busy = true;
  String error = '';
  String? invalid;
  int page = 0;
  ProjectResult? diff;

  @override
  void initState() {
    super.initState();
    prepare();
  }

  @override
  void dispose() {
    widget.intent.cancelled = true;
    input.dispose();
    super.dispose();
  }

  Future<void> prepare() async {
    try {
      final intent = widget.intent;
      await intent.prepare();
      if (mounted && intent.valid && intent.stagedPages > 0) {
        diff = await intent.stagedDiff(0, intent.stagedFiles(0).first);
      }
    } catch (e) {
      error = e is StateError ? e.message : '无法核对项目，请返回刷新';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> review(int index, {String? path}) async {
    final intent = widget.intent;
    if (!mounted ||
        busy ||
        !intent.valid ||
        index < 0 ||
        index > intent.stagedPages ||
        index == intent.stagedPages && !intent.moreStaged) {
      return;
    }
    setState(() {
      busy = true;
      diff = null;
    });
    try {
      if (index == intent.stagedPages) await intent.nextStaged();
      if (!mounted || !intent.valid) return;
      final file = path ?? intent.stagedFiles(index).first;
      final result = await intent.stagedDiff(index, file);
      if (mounted && intent.valid) {
        diff = result;
        page = index;
      }
    } catch (e) {
      error = e is StateError ? e.message : '暂存内容无法核对，请返回刷新';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void cancel() {
    widget.intent.cancelled = true;
    Navigator.pop(context);
  }

  Future<void> chooseFile(List<String> paths) async {
    final intent = widget.intent, current = page;
    final path = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => ListenableBuilder(
        listenable: intent.reader.w,
        builder: (_, _) => !intent.valid
            ? const Center(child: Text('原仓库已变化，请返回刷新'))
            : SafeArea(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: paths.length,
                  itemBuilder: (_, i) => ListTile(
                    title: Text(paths[i]),
                    selected: paths[i] == diff?.query.path,
                    onTap: () => Navigator.pop(ctx, paths[i]),
                  ),
                ),
              ),
      ),
    );
    if (mounted &&
        intent.valid &&
        path != null &&
        page == current &&
        paths.contains(path)) {
      await review(current, path: path);
    }
  }

  Widget staged(ProjectResult result) {
    final intent = widget.intent;
    final paths = intent.stagedFiles(page);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '暂存文件 · 第 ${page + 1} 页',
          style: Theme.of(context).textTheme.labelLarge,
        ),
        if (paths.length == 1)
          Text(result.query.path)
        else
          TextButton.icon(
            style: TextButton.styleFrom(alignment: Alignment.centerLeft),
            icon: const Icon(Icons.expand_more_rounded),
            onPressed: busy ? null : () => chooseFile(paths),
            label: Text(result.query.path),
          ),
        if (result.source.isNotEmpty)
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: SizedBox(
              height: (MediaQuery.sizeOf(context).height * .19).clamp(96, 180),
              child: DocumentReader(
                key: ObjectKey(result),
                text: result.source,
                fontSize: intent.reader.w.preferences.fontSize.toDouble(),
                source: true,
                diff: true,
                compactDiff: true,
              ),
            ),
          )
        else
          Text(result.note),
        Wrap(
          children: [
            if (page > 0)
              TextButton(
                onPressed: busy ? null : () => review(page - 1),
                child: const Text('上一页'),
              ),
            if (page + 1 < intent.stagedPages || intent.moreStaged)
              TextButton(
                onPressed: busy ? null : () => review(page + 1),
                child: const Text('查看下一页暂存文件'),
              ),
          ],
        ),
      ],
    );
  }

  Future<void> execute() async {
    final intent = widget.intent;
    if (busy || !intent.ready) return;
    final issue = intent.action.validate(input.text);
    if (issue != null) {
      setState(() => invalid = issue);
      return;
    }
    setState(() => busy = true);
    String message;
    try {
      message = await intent.execute(input.text);
    } catch (e) {
      message = intent.posted
          ? 'Git 操作结果待核对，未自动重试'
          : e is StateError
          ? e.message
          : '未提交，请刷新后重试';
    }
    if (mounted) Navigator.pop(context, message);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.intent.reader.w,
    builder: (context, _) => dialog(),
  );

  Widget dialog() {
    final intent = widget.intent, action = intent.action;
    final issue = error.isNotEmpty
        ? error
        : !intent.valid
        ? '原仓库或会话已变化，请返回重新核对'
        : '';
    final submitting = busy && intent.reader.w.projectBusy;
    return PopScope(
      canPop: !submitting,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) intent.cancelled = true;
      },
      child: AlertDialog(
        title: Text(intent.title),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (busy) const LinearProgressIndicator(),
              if (issue.isNotEmpty)
                Text(issue)
              else if (intent.detail.isNotEmpty) ...[
                Text(
                  intent.reader.snapshot.chat.project,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                Text(intent.detail),
                if (diff case final result?) staged(result),
                if (action.needsInput) ...[
                  const SizedBox(height: 16),
                  TextField(
                    controller: input,
                    enabled: !busy,
                    minLines: action == GitAction.commit ? 2 : 1,
                    maxLines: action == GitAction.commit ? 5 : 1,
                    onChanged: (_) {
                      if (invalid != null) setState(() => invalid = null);
                    },
                    decoration: InputDecoration(
                      labelText: action == GitAction.commit ? '提交说明' : '新分支名',
                      errorText: invalid,
                      errorMaxLines: 3,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: submitting ? null : cancel,
            child: const Text('取消'),
          ),
          if (issue.isEmpty)
            FilledButton(
              onPressed: busy || !intent.ready ? null : execute,
              style: action == GitAction.abort
                  ? FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                    )
                  : null,
              child: const Text('确认执行'),
            ),
        ],
      ),
    );
  }
}
