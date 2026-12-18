import 'package:flutter/material.dart';
import 'project.dart';

/// The text is a literal path under the original project, never a URL.
class DirectoryDialog extends StatefulWidget {
  const DirectoryDialog(this.path, this.reader, {super.key});
  final String path;
  final ProjectReader reader;
  @override
  State<DirectoryDialog> createState() => _DirectoryDialogState();
}

class _DirectoryDialogState extends State<DirectoryDialog> {
  late final input = TextEditingController(text: widget.path);
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void go(String path) {
    if (widget.reader.current &&
        (path.isEmpty || projectPath(path)) &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, path);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([input, widget.reader.w]),
    builder: (context, _) {
      final path = input.text, current = widget.reader.current;
      final valid = path.isEmpty || projectPath(path);
      final slash = widget.path.lastIndexOf('/');
      return AlertDialog(
        scrollable: true,
        title: const Text('前往目录'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!current)
              const Text('已离开原会话，请返回聊天')
            else ...[
              TextField(
                controller: input,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.go,
                onSubmitted: go,
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  labelText: '项目内的相对目录',
                  hintText: 'lib/src',
                  errorMaxLines: 4,
                  errorText: valid ? null : '请检查目录名，使用 / 分隔，不能包含上级目录或受限路径',
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                children: [
                  TextButton(
                    onPressed: () => go(''),
                    child: const Text('项目根目录'),
                  ),
                  if (slash >= 0)
                    TextButton(
                      onPressed: () => go(widget.path.substring(0, slash)),
                      child: const Text('上一级'),
                    ),
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: valid && current ? () => go(path) : null,
            child: const Text('前往'),
          ),
        ],
      );
    },
  );
}
