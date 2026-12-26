import 'package:flutter/material.dart';
import 'message_header.dart' show messageClock;
import 'reading.dart';
import 'transport.dart';

bool approvalRecord(Json row) =>
    row['processAlert'] == 'approval' ||
    const ['pendingApproval', 'waitingForApproval'].contains(row['status']) ||
    row['kind'] == 'approval' ||
    row['role'] == 'user' && row['interaction'] == 'response';

/// The source is an explicit, already-loaded turn. A historical row does
/// not carry a current request grant, even if it once said "waiting".
class ApprovalRecords extends StatelessWidget {
  const ApprovalRecords(this.sources, {super.key});
  final List<Reading> sources;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.fact_check_outlined),
    title: const Text('审批记录'),
    subtitle: const Text('只读记录'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () {
      final valid = [
        for (final source in sources)
          if (source.current) source,
      ];
      if (valid.isEmpty) return;
      Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => _History(valid)),
      );
    },
  );
}

class _History extends StatelessWidget {
  const _History(this.sources);
  final List<Reading> sources;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('审批记录')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: sources.first.w,
        builder: (_, _) {
          if (sources.any((source) => !source.current)) {
            return const Center(child: Text('原审批记录已变化，请返回核对'));
          }
          return ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            itemCount: sources.length,
            itemBuilder: (_, index) {
              final source = sources[index];
              return isProcess(source.root)
                  ? _NestedRecords(source)
                  : _Record(source.root);
            },
          );
        },
      ),
    ),
  );
}

class _Record extends StatelessWidget {
  const _Record(this.row);
  final Json row;

  @override
  Widget build(BuildContext context) {
    final title = str(row['title']).trim();
    final time = messageClock(row['timestamp']);
    final text = str(row['text']).trim();
    final response = row['interaction'] == 'response';
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              if (title.isNotEmpty) title else if (response) '回答记录' else '审批记录',
              if (time.isNotEmpty) time,
            ].join(' · '),
            style: Theme.of(context).textTheme.labelLarge,
          ),
          if (text.isNotEmpty)
            Container(
              width: double.infinity,
              padding: response ? EdgeInsets.zero : const EdgeInsets.all(14),
              margin: const EdgeInsets.only(top: 8),
              decoration: response
                  ? null
                  : BoxDecoration(
                      color: colors.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(16),
                    ),
              child: SelectableText(text),
            ),
          if (row['truncated'] == true) const Text('仅显示已加载片段'),
        ],
      ),
    );
  }
}

class _NestedRecords extends StatefulWidget {
  const _NestedRecords(this.source);
  final Reading source;
  @override
  State<_NestedRecords> createState() => _NestedState();
}

class _NestedState extends State<_NestedRecords> {
  bool loading = false, failed = false;
  Json? page;
  String before = '', after = '';

  Future<void> load({String previous = '', String next = ''}) async {
    final source = widget.source;
    if (loading || !source.current) return;
    setState(() {
      before = previous;
      after = next;
      failed = false;
      loading = true;
    });
    try {
      final result = await source.process(previous: previous, next: next);
      if (mounted && source.current) page = result;
    } catch (_) {
      page = null;
      failed = true;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.source.current) return const SizedBox.shrink();
    if (loading) return const LinearProgressIndicator();
    if (page == null) {
      return TextButton(
        onPressed: () => load(previous: before, next: after),
        child: Text(failed ? '读取中断，重新查看审批记录' : '查看步骤中的审批记录'),
      );
    }
    final records = rows(page!['rows']).where(approvalRecord);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (records.isEmpty) const Text('这页步骤没有审批记录'),
        for (final row in records) _Record(row),
        Wrap(
          children: [
            if (page!['hasEarlier'] == true)
              TextButton(
                onPressed: () => load(previous: str(page!['previous'])),
                child: const Text('上一页步骤'),
              ),
            if (page!['hasMore'] == true)
              TextButton(
                onPressed: () => load(next: str(page!['next'])),
                child: const Text('下一页步骤'),
              ),
          ],
        ),
      ],
    );
  }
}
