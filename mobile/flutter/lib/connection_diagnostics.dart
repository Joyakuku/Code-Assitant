import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'timing.dart';

class ConnectionDiagnosticTile extends StatelessWidget {
  const ConnectionDiagnosticTile(this.log, {super.key});
  final TimingLog log;

  @override
  Widget build(BuildContext context) => ListTile(
    title: const Text('连接诊断'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => _DiagnosticPage(log)),
    ),
  );
}

/// A truncated journal can contain the tail of an older operation. Ignore
/// those tails instead of attributing their success to a later foreground.
class ConnectionReport {
  ConnectionReport(TimingLog log) {
    int? resumeId, historyId;
    for (final event in log.events) {
      switch (event.stage) {
        case Stage.resume:
        case Stage.sideResume:
          resumeId = event.id;
          resume.clear();
        case Stage.older:
          historyId = event.id;
          history.clear();
        default:
          break;
      }
      if (event.id == resumeId) resume[event.stage] = event.ms;
      if (event.id == historyId) history[event.stage] = event.ms;
    }
  }

  final resume = <Stage, int>{}, history = <Stage, int>{};
  String get resumeStatus => _outcome(resume, resumed ? '已恢复' : null);
  String get historyStatus =>
      _outcome(history, history.containsKey(Stage.history) ? '已加载' : null);
  bool get resumed =>
      resume.containsKey(Stage.onlineFrame) ||
      resume.containsKey(Stage.historyReady) &&
          resume.containsKey(Stage.sessionVerified);

  static String _outcome(Map<Stage, int> stages, String? success) {
    if (stages.isEmpty) return '未记录';
    if (stages.containsKey(Stage.failed)) return '未成功';
    if (stages.containsKey(Stage.cancelled)) return '已取消';
    return success ?? '待核对';
  }

  Map<String, int?> get phases => {
    '原文可读': resume[Stage.displayed],
    '身份已确认': resume[Stage.identity] ?? resume[Stage.authenticated],
    '内容已同步': resume[Stage.onlineFrame] ?? resume[Stage.historyReady],
  };

  static String elapsed(int? ms) => ms == null ? '未记录' : '$ms ms';

  // Only static labels and monotonic durations may leave this page. In
  // particular never include alert traces, request samples or operation ids.
  String get summary => [
    '返回前台 · $resumeStatus',
    for (final phase in phases.entries)
      '${phase.key} · ${elapsed(phase.value)}',
    '历史消息加载 · $historyStatus',
  ].join('\n');
}

class _DiagnosticPage extends StatelessWidget {
  const _DiagnosticPage(this.log);
  final TimingLog log;

  Future<void> _copy(BuildContext context, String summary) async {
    try {
      await Clipboard.setData(ClipboardData(text: summary));
      if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已复制脱敏摘要')));
      }
    } catch (_) {
      if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('脱敏摘要'),
          content: SingleChildScrollView(child: SelectableText(summary)),
          actions: [
            TextButton(
              onPressed: Navigator.of(context).pop,
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = ConnectionReport(log);
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final ok = report.resumeStatus == '已恢复';
    final accent = theme.brightness == Brightness.dark
        ? Colors.tealAccent
        : Colors.teal.shade700;
    Widget record(String title, String status, Map<Stage, int> stages) =>
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 10,
            children: [
              Text(title),
              Text(status, style: theme.textTheme.bodySmall),
            ],
          ),
          enabled: stages.isNotEmpty,
          showTrailingIcon: stages.isNotEmpty,
          children: [
            for (final e in stages.entries)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(e.key.label),
                trailing: Text(ConnectionReport.elapsed(e.value)),
              ),
          ],
        );
    return Scaffold(
      appBar: AppBar(title: const Text('连接诊断')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                ok ? Icons.check_circle_outline : Icons.info_outline,
                color: ok ? accent : muted,
                size: 30,
              ),
              title: Text(
                ok ? '上次连接已恢复' : '上次恢复 · ${report.resumeStatus}',
                style: theme.textTheme.titleLarge,
              ),
              subtitle: const Text('本次运行 · 最近一次记录'),
            ),
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('恢复过程', style: theme.textTheme.titleMedium),
            ),
            for (final e in report.phases.entries)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(
                  Icons.circle,
                  color: e.value == null ? muted : accent,
                  size: 8,
                ),
                minLeadingWidth: 8,
                title: Text(e.key),
                trailing: Text(ConnectionReport.elapsed(e.value)),
              ),
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('最近记录', style: theme.textTheme.titleSmall),
            ),
            record('返回前台', report.resumeStatus, report.resume),
            record('历史消息加载', report.historyStatus, report.history),
            OutlinedButton.icon(
              onPressed: () => _copy(context, report.summary),
              icon: const Icon(Icons.copy_outlined, size: 18),
              label: const Text('复制脱敏摘要'),
            ),
          ],
        ),
      ),
    );
  }
}
