import 'package:flutter/material.dart';
import 'network_timing.dart';

class NetworkTimingView extends StatelessWidget {
  const NetworkTimingView(this.log, this.changed, {super.key});
  final NetworkTiming log;
  final VoidCallback changed;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final requests = log.requests.reversed.toList();
    final traffic = log.traffic;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('网络诊断', style: text.titleMedium),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final level in NetworkLevel.values)
              ChoiceChip(
                label: Text(level.label),
                selected: log.level == level,
                onSelected: (_) {
                  log.select(level);
                  changed();
                },
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(switch (log.level) {
          NetworkLevel.off => '网络诊断已关闭。操作耗时仍保留在内存中。',
          NetworkLevel.light => '记录最近 96 次请求的类别、状态、接收量和耗时。切档清空网络记录。',
          NetworkLevel.detailed => '附加随机采样编号，记录响应阶段和最近 30 个完整秒的接收量。切档清空网络记录。',
        }, style: text.bodySmall),
        if (log.level != NetworkLevel.off) ...[
          const SizedBox(height: 10),
          if (log.level == NetworkLevel.detailed) _Traffic(traffic),
          if (requests.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('暂无已结束的请求，操作后点刷新查看。'),
            )
          else
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              initiallyExpanded: true,
              title: Text('网络请求 · ${requests.length}'),
              children: [for (final request in requests) _RequestRow(request)],
            ),
        ],
        const Divider(height: 30),
        Text('操作耗时', style: text.titleMedium),
        const SizedBox(height: 6),
      ],
    );
  }
}

class _Traffic extends StatelessWidget {
  const _Traffic(this.seconds);
  final List<TrafficSecond> seconds;
  @override
  Widget build(BuildContext context) {
    final peak = seconds.fold<int>(1, (p, b) => b.bytes > p ? b.bytes : p);
    final total = seconds.fold<int>(0, (n, b) => n + b.bytes);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text('接收量 · $total B'),
      subtitle: Text(
        seconds.isEmpty ? '等待首个完整秒，稍后点刷新' : '最近 ${seconds.length} 秒 · 应用收到的正文',
      ),
      children: [
        const Text('按秒倒序，展开可查看请求分布。未计入请求头、加密和隧道开销。'),
        for (final bin in seconds.reversed)
          ExpansionTile(
            key: ValueKey(bin.second),
            enabled: bin.groups.isNotEmpty,
            showTrailingIcon: bin.groups.isNotEmpty,
            tilePadding: EdgeInsets.zero,
            title: Text('第 ${bin.second} 秒 · ${bin.bytes} B'),
            subtitle: ExcludeSemantics(
              child: LinearProgressIndicator(value: bin.bytes / peak),
            ),
            children: [
              for (final field in bin.groups.entries)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text('${field.key}　${field.value} B'),
                ),
            ],
          ),
      ],
    );
  }
}

class _RequestRow extends StatelessWidget {
  const _RequestRow(this.record);
  final RequestRecord record;
  @override
  Widget build(BuildContext context) {
    final r = record;
    final status = [
      if (r.status > 0) r.status.toString(),
      if (r.end == TransferEnd.failed) '请求失败',
      if (r.end == TransferEnd.cancelled) '读取已取消',
    ].join(' · ');
    final title = Text(
      '${r.post ? "POST" : "GET"} · ${r.kind.label} · $status',
    );
    final details = Text('${r.bytes} B · ${r.elapsed} ms');
    if (r.id == null) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: title,
        subtitle: details,
      );
    }
    return ExpansionTile(
      key: ValueKey(r.id),
      tilePadding: EdgeInsets.zero,
      title: title,
      subtitle: details,
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: SelectableText(
            [
              '采样编号 ${r.id}',
              if (r.headersMs != null) '收到响应头 ${r.headersMs} ms',
              if (r.firstMs != null) '收到首段正文 ${r.firstMs} ms',
              if (r.gateway case final g?) ...[
                '网关核验 ${g.verifyUs} μs · 准备响应 ${g.prepareUs} μs',
                '网关原始正文 ${g.rawBytes} B · 传输正文 ${g.sentBytes} B',
                if (g.connection case final conn?)
                  '网关连接 ${conn.split(",").first} · 第 ${conn.split(",").last} 次采样',
              ],
            ].join('\n'),
          ),
        ),
      ],
    );
  }
}
