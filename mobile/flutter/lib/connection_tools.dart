import 'package:flutter/material.dart';

import 'workbench.dart';

class ConnectionTools extends StatelessWidget {
  const ConnectionTools(this.w, {super.key, this.privateDetails = false});
  final Workbench w;
  final bool privateDetails;

  @override
  Widget build(BuildContext context) {
    final ticket = w.connection, scope = w.scope;
    final title = privateDetails ? '私网连接' : '测试当前网络';
    bool active() =>
        w.connected &&
        !w.pickerPaused &&
        !w.suspended &&
        !w.recovering &&
        ticket == w.connection &&
        w.scope == scope;
    return ListTile(
      leading: Icon(
        privateDetails ? Icons.lock_outline_rounded : Icons.wifi_rounded,
      ),
      title: Text(title),
      trailing: const Icon(Icons.chevron_right),
      onTap: () {
        if (!active() || ModalRoute.of(context)?.isCurrent != true) return;
        Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => ListenableBuilder(
              listenable: w,
              builder: (context, _) => Scaffold(
                appBar: AppBar(title: Text(privateDetails ? title : '网络质量')),
                body: SafeArea(
                  child: !active()
                      ? const Center(child: Text('连接已变化，请返回重新核对。'))
                      : privateDetails
                      ? ListView(
                          children: [
                            ListTile(
                              title: const Text('当前电脑'),
                              subtitle: SelectableText(w.host),
                            ),
                            const ListTile(
                              title: Text('接入方式'),
                              subtitle: Text(
                                '内嵌 Tailscale · HTTPS · 系统 Serve · 443',
                              ),
                            ),
                          ],
                        )
                      : _NetworkTest(w),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _NetworkTest extends StatefulWidget {
  const _NetworkTest(this.w);
  final Workbench w;
  @override
  State<_NetworkTest> createState() => _NetworkTestState();
}

class _NetworkTestState extends State<_NetworkTest> {
  late final probe = NetworkProbeController(widget.w)..start();
  @override
  void dispose() {
    probe.dispose();
    super.dispose();
  }

  String milliseconds(double? value) =>
      value == null ? '—' : '${value.round()} ms';

  @override
  Widget build(BuildContext context) => PopScope<void>(
    onPopInvokedWithResult: (popped, _) {
      if (popped) probe.stop();
    },
    child: ListenableBuilder(
      listenable: probe,
      builder: (context, _) {
        final result = probe.result;
        const count = NetworkProbeResult.count;
        final issue =
            probe.issue.isNotEmpty ||
            result != null && result.successes < count;
        final theme = Theme.of(context);
        return ListView(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          children: [
            Text(
              '测试手机到这台电脑的私网往返延迟，不代表 Wi-Fi 信号格数或带宽。',
              style: theme.textTheme.bodySmall,
            ),
            if (probe.busy || result != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(
                  value: probe.completed / count,
                  semanticsLabel: '网络测试进度',
                ),
              ),
            if (probe.busy)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('测试中 · ${probe.completed}/$count'),
              ),
            if (issue || result != null)
              Semantics(
                liveRegion: true,
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    issue ? '网络测试异常' : result!.quality,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: issue ? theme.colorScheme.error : null,
                    ),
                  ),
                  subtitle: result == null
                      ? Text(probe.issue)
                      : Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            if (issue) Text(result.quality),
                            Text('平均延迟 ${milliseconds(result.average)}'),
                            Text('波动 ${milliseconds(result.variation)}'),
                            Text('成功 ${result.successes}/$count'),
                          ],
                        ),
                ),
              ),
            FilledButton(
              onPressed: probe.busy ? null : probe.start,
              child: const Text('重新测试'),
            ),
            if (issue)
              TextButton(
                onPressed: () => Navigator.maybePop(context),
                child: const Text('返回'),
              ),
          ],
        );
      },
    ),
  );
}
