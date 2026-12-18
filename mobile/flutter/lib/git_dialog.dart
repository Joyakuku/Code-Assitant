import 'package:flutter/material.dart';
import 'git_action.dart';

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
      await widget.intent.prepare();
    } catch (e) {
      error = e is StateError ? e.message : '无法核对项目，请返回刷新';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> execute() async {
    if (busy) return;
    final intent = widget.intent;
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
  Widget build(BuildContext context) {
    final intent = widget.intent, action = intent.action;
    final paths = intent.paths.toList();
    return PopScope(
      canPop: !busy || !intent.ready && !intent.reader.w.projectBusy,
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
              if (error.isNotEmpty)
                Text(error)
              else if (intent.detail.isNotEmpty) ...[
                Text(
                  intent.reader.snapshot.chat.project,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                Text(intent.detail),
                if (paths.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: Theme.of(
                        context,
                      ).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: SizedBox(
                      height: (paths.length * 40.0 + 24).clamp(68.0, 200.0),
                      child: ListView.builder(
                        primary: false,
                        padding: const EdgeInsets.all(12),
                        itemCount: paths.length,
                        itemBuilder: (_, i) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Text(paths[i]),
                        ),
                      ),
                    ),
                  ),
                ],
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
            onPressed: busy && intent.reader.w.projectBusy
                ? null
                : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          if (error.isEmpty)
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
