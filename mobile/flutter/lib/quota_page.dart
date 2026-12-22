import 'package:flutter/material.dart';

import 'provider_quota.dart';
import 'workbench.dart';

class QuotaShortcut extends StatelessWidget {
  const QuotaShortcut(this.controller, {required this.open, super.key});
  final QuotaController controller;
  final VoidCallback open;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final view = controller.view;
      final percent = view.percent;
      final c = Theme.of(context).colorScheme;
      final hint = controller.busy
          ? '正在读取额度'
          : percent != null
          ? '最低剩余 $percent%'
          : view.description;
      return IconButton(
        tooltip: '服务商额度${hint.isEmpty ? '' : '，$hint'}',
        onPressed: open,
        padding: const EdgeInsets.all(4),
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        icon: ExcludeSemantics(
          child: SizedBox.square(
            dimension: 40,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    strokeCap: StrokeCap.round,
                    strokeAlign: -1,
                    backgroundColor: c.outlineVariant,
                    color: percent == 0 ? c.error : c.primary,
                    value: controller.busy ? null : (percent ?? 0) / 100,
                  ),
                ),
                if (!controller.busy)
                  SizedBox(
                    width: 30,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        view.shortLabel,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: percent == null
                              ? c.onSurfaceVariant
                              : c.onSurface,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class QuotaDetails extends StatefulWidget {
  const QuotaDetails(this.controller, {super.key});
  final QuotaController controller;
  @override
  State<QuotaDetails> createState() => _QuotaDetailsState();
}

class _QuotaDetailsState extends State<QuotaDetails> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.controller.observe(this, true);
    });
  }

  @override
  void dispose() {
    widget.controller.observe(this, false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final w = widget.controller;
      final view = w.view;
      final theme = Theme.of(context), c = theme.colorScheme;
      final note = theme.textTheme.bodySmall?.copyWith(
        color: c.onSurfaceVariant,
      );
      final title = view.balance.isNotEmpty
          ? '维构 AI · 账户钱包'
          : view.source.isEmpty
          ? '当前接入'
          : view.source;
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleMedium),
                      if (view.updated.isNotEmpty)
                        Text('更新于 ${view.updated}', style: note),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '刷新额度',
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: w.busy || !w.available
                      ? null
                      : () => w.load(refresh: true),
                ),
              ],
            ),
            if (w.busy) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: 12),
              const Text('正在读取额度'),
            ] else ...[
              if (view.balance.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  view.balance,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              if (view.message.isNotEmpty || view.lifetime == 0)
                Text(
                  view.message.isNotEmpty
                      ? view.message
                      : w.available
                      ? '请刷新额度'
                      : '请先连接电脑并选择接入',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: c.onSurfaceVariant,
                  ),
                ),
              if (view.percent case final value?)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: SizedBox.square(
                      dimension: 144,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          Positioned.fill(
                            child: CircularProgressIndicator(
                              value: value / 100,
                              strokeWidth: 10,
                              strokeCap: StrokeCap.round,
                              strokeAlign: -1,
                              backgroundColor: c.surfaceContainerHighest,
                              color: value == 0 ? c.error : c.primary,
                              semanticsLabel:
                                  view.windows
                                          .where((v) => v.unit == '%')
                                          .length >
                                      1
                                  ? '最低剩余'
                                  : '剩余',
                              semanticsValue: '$value%',
                            ),
                          ),
                          ExcludeSemantics(
                            child: SizedBox(
                              width: 110,
                              height: 86,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      view.shortLabel,
                                      style: theme.textTheme.headlineLarge
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                    ),
                                    Text(
                                      view.windows
                                                  .where((v) => v.unit == '%')
                                                  .length >
                                              1
                                          ? '最低剩余'
                                          : '剩余',
                                      style: note,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              for (final window in view.windows) _window(context, window),
            ],
          ],
        ),
      );
    },
  );

  Widget _window(BuildContext context, QuotaWindow window) {
    final theme = Theme.of(context), c = theme.colorScheme;
    final percent = window.unit == '%';
    final tone = window.remaining == 0 ? c.error : c.primary;
    return Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(window.label, style: theme.textTheme.titleMedium),
                Text(
                  '剩余 ${window.remaining}${percent ? '%' : ' ${window.unit}'}',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: tone,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          if (percent)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(
                value: window.remaining / 100,
                color: tone,
                backgroundColor: c.surfaceContainerHighest,
                minHeight: 7,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          if (window.reset.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '重置于 ${window.reset}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: c.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
