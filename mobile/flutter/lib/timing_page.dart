export 'connection_diagnostics.dart' show ConnectionDiagnosticTile;
import 'network_timing_view.dart';
import 'package:flutter/material.dart';
import 'timing.dart';
import 'choice_strip.dart';

class TimingTile extends StatelessWidget {
  const TimingTile(this.log, {super.key, this.details = false});
  final bool details;
  final TimingLog log;
  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(details ? '操作记录与网络诊断' : '本次运行耗时'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => TimingPage(log, details: details),
      ),
    ),
  );
}

class TimingPage extends StatefulWidget {
  const TimingPage(this.log, {super.key, this.details = false});
  final bool details;
  final TimingLog log;
  @override
  State<TimingPage> createState() => _TimingPageState();
}

enum _Section { operations, network, alerts }

class _TimingPageState extends State<TimingPage> {
  _Section section = _Section.operations;
  @override
  Widget build(BuildContext context) {
    final operations = !widget.details || section == _Section.operations;
    final events = widget.log.events.reversed.toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.details ? '操作记录与网络诊断' : '本次运行耗时',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: '刷新耗时',
            onPressed: () => setState(() {}),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: '清除耗时',
            onPressed:
                events.isEmpty &&
                    widget.log.alertEvents.isEmpty &&
                    !widget.log.network.hasData &&
                    widget.log.ui.visits.isEmpty
                ? null
                : () => setState(widget.log.clear),
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
          key: ValueKey(section),
          itemCount: operations ? events.length + 2 : 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.details)
                    ChoiceStrip<_Section>(
                      options: const {
                        _Section.operations: '操作耗时',
                        _Section.network: '网络诊断',
                        _Section.alerts: '任务提醒记录',
                      },
                      value: section,
                      onChanged: (v) => setState(() => section = v),
                    ),
                  if (!widget.details || section == _Section.network) ...[
                    if (widget.details)
                      const ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text('网络诊断档位'),
                      ),
                    NetworkTimingView(
                      widget.log.network,
                      () => setState(() {}),
                    ),
                    if (widget.log.network.offered > 0)
                      Text(
                        '热恢复消息复用 ${widget.log.network.reused} / ${widget.log.network.offered}（${(100 * widget.log.network.reused / widget.log.network.offered).toStringAsFixed(1)}%）',
                      ),
                  ],
                  if (operations) ...[
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('界面性能'),
                      subtitle: const Text(
                        String.fromEnvironment(
                          'PERF_LABEL',
                          defaultValue: '仅在本次运行中记录',
                        ),
                      ),
                      value: widget.log.ui.enabled,
                      onChanged: (v) => setState(() => widget.log.ui.enable(v)),
                    ),
                    if (widget.log.ui.enabled) ...[
                      const Text(
                        '点刷新查看 P95（毫秒）。首帧计至绘制结束，内容计至布局完成。超预算按构建或绘制超过一帧计算。关闭会清空界面统计。',
                      ),
                      for (final line in widget.log.ui.summary())
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(line),
                        ),
                    ],
                  ] else if (section == _Section.alerts) ...[
                    const ListTile(
                      contentPadding: EdgeInsets.zero,
                      subtitle: Text('仅本次运行，按事件摘要与网关核对'),
                    ),
                    if (widget.log.alertEvents.isEmpty) const Text('暂无任务提醒记录'),
                    for (final event in widget.log.alertEvents)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(event),
                      ),
                  ],
                ],
              );
            }
            if (index == 1) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text(
                  events.isEmpty
                      ? '暂无运行耗时记录'
                      : '按记录时间倒序。相同编号属于同一次操作，耗时从该操作开始计算。仅保存在内存中，不含地址或聊天内容。',
                ),
              );
            }
            final e = events[index - 2];
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  Text(
                    '#${e.id}',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  Text(e.stage.label),
                  Text(
                    '+${e.ms} ms',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
