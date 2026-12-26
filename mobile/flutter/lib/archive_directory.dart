part of 'session_menu.dart';

Future<void> showArchived(BuildContext context, Workbench w) async {
  final entry = w.entry;
  if (entry == null ||
      !(entry.codex || entry.deep) ||
      !w.connected ||
      w.pickerPaused ||
      w.suspended) {
    return;
  }
  final ticket = w.generation, scope = w.scope;
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => _ArchiveDirectory(w, entry, ticket, scope),
    ),
  );
}

class _ArchiveDirectory extends StatefulWidget {
  const _ArchiveDirectory(this.w, this.entry, this.ticket, this.scope);
  final Workbench w;
  final Entry entry;
  final int ticket;
  final String scope;
  @override
  State<_ArchiveDirectory> createState() => _ArchiveDirectoryState();
}

class _ArchiveDirectoryState extends State<_ArchiveDirectory> {
  Workbench get w => widget.w;
  bool get sameTarget =>
      mounted &&
      w.connected &&
      w.entry == widget.entry &&
      w.generation == widget.ticket &&
      w.scope == widget.scope;
  bool get active =>
      sameTarget && !w.suspended && !w.pickerPaused && !w.onlineActionsPaused;
  List<Chat> items = const [];
  bool loading = false, more = false, failed = false;
  int offset = 0, request = 0;

  @override
  void initState() {
    super.initState();
    load(0);
  }

  Future<void> load(int next) async {
    if (!active || loading) return;
    final call = ++request;
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final allowed = await w.api.authenticate();
      if (!active || !allowed.contains(widget.entry.id)) {
        throw StateError('接入已变化');
      }
      final result = await w.api.directory(
        widget.entry,
        archived: true,
        offset: next,
      );
      if (!active || call != request) return;
      // Codex responds with the whole prefix plus one lookahead. Replacing
      // the prefix also removes rows restored elsewhere, without duplication.
      items = result.chats;
      more = result.more;
      offset = next;
    } catch (error) {
      if (!sameTarget || call != request) return;
      if (error is GatewayHttpFailure && error.denied) {
        w.rejectUnscopedRead(widget.ticket, error);
      }
      items = const [];
      more = false;
      failed = true;
    } finally {
      if (mounted && call == request) setState(() => loading = false);
    }
  }

  Future<void> choose(Chat chat) async {
    final shown = request;
    bool current() =>
        active && shown == request && !loading && items.contains(chat);
    if (!current()) return;
    final changed = await sessionMenu(context, w, chat, sourceValid: current);
    if (changed && current()) await load(offset);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('已归档对话')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: w,
        builder: (ctx, _) {
          if (!sameTarget) return const ListTile(title: Text('接入已变化，请重新打开'));
          final enabled = active && !loading && !w.projectBusy && !w.busy;
          return ListView.builder(
            itemCount: items.length + 2,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: enabled ? () => load(0) : null,
                    child: const Text('刷新归档'),
                  ),
                );
              }
              if (index > items.length) {
                if (loading) return const LinearProgressIndicator();
                if (failed) return const ListTile(title: Text('读取失败，请刷新归档'));
                if (more) {
                  return TextButton(
                    onPressed: enabled ? () => load(offset + 100) : null,
                    child: const Text('加载更多对话'),
                  );
                }
                if (items.isEmpty) {
                  return const ListTile(title: Text('暂无已归档对话'));
                }
                return const SizedBox.shrink();
              }
              final chat = items[index - 1];
              final restore =
                  w.recovery.compose && SessionAction.archive.allowed(chat);
              return ListTile(
                key: ValueKey(chat.key),
                leading: const Icon(Icons.archive_outlined),
                title: Text(
                  chat.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  restore ? chat.project : '${chat.project} · 只读',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: restore
                    ? const Icon(Icons.chevron_right_rounded)
                    : null,
                enabled:
                    enabled &&
                    restore &&
                    w.pending.isEmpty &&
                    w.writePermit != null,
                onTap: () => choose(chat),
              );
            },
          );
        },
      ),
    ),
  );
}
