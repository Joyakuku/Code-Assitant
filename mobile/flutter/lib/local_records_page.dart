import 'composer.dart';
import 'package:flutter/material.dart';
import 'queue_page.dart';
import 'workbench.dart';

/// Account totals have no target authority. Bind actions only to the reader
/// which was already active when the local-records route opened.
class LocalRecordsPage extends StatelessWidget {
  LocalRecordsPage(this.w, {super.key})
    : ticket = w.generation,
      owner = w.scope,
      keyAtOpen = w.draftKey;

  final Workbench w;
  final int ticket;
  final String owner, keyAtOpen;

  bool get current =>
      w.connected &&
      w.scope == owner &&
      w.generation == ticket &&
      !w.suspended &&
      !w.recovering &&
      !w.pickerPaused &&
      w.view != null &&
      w.draftKey == keyAtOpen;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('本机记录')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: Listenable.merge([w, w.editorRevision]),
        builder: (context, child) {
          final s = w.view;
          if (!current || s == null) {
            return const Center(child: Text('请先打开原对话，再查看本机记录。'));
          }
          final next = w.session.editor.next;
          final open = !w.busy && !w.projectBusy;
          Widget manager(
            String label,
            IconData icon,
            MessageSection section, {
            String? detail,
          }) => ListTile(
            leading: Icon(icon),
            title: Text(label),
            subtitle: detail == null ? null : Text(detail),
            trailing: const Icon(Icons.chevron_right),
            enabled: open,
            onTap: !open
                ? null
                : () {
                    if (current &&
                        w.view?.binding == s.binding &&
                        ModalRoute.of(context)?.isCurrent == true) {
                      showMessageManager(
                        context,
                        w,
                        s,
                        ticket,
                        section: section,
                      );
                    }
                  },
          );
          return ListView(
            children: [
              ExpansionTile(
                key: ValueKey((w.generation, w.draftKey)),
                leading: const Icon(Icons.description_outlined),
                title: const Text('输入框草稿'),
                subtitle: Text(
                  [
                    w.draft.isEmpty
                        ? '无文字草稿'
                        : '${w.draft.characters.length} 字',
                    if (w.quotes.items.isNotEmpty)
                      '${w.quotes.items.length} 条引用',
                    if (w.files.isNotEmpty) '${w.files.length} 个附件',
                    if (w.pending.isNotEmpty) '待核对',
                  ].join(' · '),
                ),
                enabled: w.draft.isNotEmpty,
                children: [
                  if (w.draft.isNotEmpty)
                    ListTile(title: SelectableText(w.draft)),
                ],
              ),
              if (s.rootWriter)
                manager('消息管理', Icons.inbox_outlined, MessageSection.queue),
              if (s.rootWriter || s.writable || w.outbox.occupied)
                manager(
                  '本机待发',
                  Icons.watch_later_outlined,
                  MessageSection.local,
                  detail: w.outbox.damaged
                      ? '记录暂时无法核验'
                      : '${w.outbox.items.length} 条',
                ),
              if (s.rootWriter)
                manager('本机待核对', Icons.history, MessageSection.review),
              // Editing the next draft uses the original mounted composer. A
              // second controller would drop its selection or overwrite edits.
              if (w.canCheckMessage || next.text.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.edit_note_outlined),
                  title: const Text('保留下一条'),
                  subtitle: Text(
                    next.text.isEmpty
                        ? '可先写下一条'
                        : '${next.text.characters.length} 字 · 仅暂存于当前会话',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    if (current &&
                        identical(next, w.session.editor.next) &&
                        ModalRoute.of(context)?.isCurrent == true) {
                      Navigator.of(context).popUntil((route) => route.isFirst);
                    }
                  },
                ),
            ],
          );
        },
      ),
    ),
  );
}
