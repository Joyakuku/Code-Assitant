import 'package:flutter/material.dart';
import 'composer.dart';
import 'gateway.dart';
import 'transport.dart';
import 'workbench.dart';

/// Showing a verified objective is independent from granting a write.
bool showGoalSummary(Snapshot s) =>
    s.meta['archived'] != true &&
    s.cards.isEmpty &&
    rows(s.meta['requests']).isEmpty &&
    (s.deep
        ? s.caps['goal'] == true
        : s.access['canUseGoal'] == true &&
              s.meta['goalRuntimeAvailable'] == true) &&
    goalNames.containsKey(s.goalState) &&
    s.goalState != 'complete' &&
    str(s.goal['objective']).trim().isNotEmpty;

class GoalSummary extends StatelessWidget {
  const GoalSummary(this.snapshot, this.open, {super.key});
  final Snapshot snapshot;
  final VoidCallback? open;

  @override
  Widget build(BuildContext context) {
    final name = goalNames[snapshot.goalState]!;
    final text = str(snapshot.goal['objective']);
    final colors = Theme.of(context).colorScheme;
    const style = TextStyle(fontSize: 14, height: 22 / 14);
    return LayoutBuilder(
      builder: (context, size) => Padding(
        padding: EdgeInsets.symmetric(
          horizontal: size.maxWidth >= 540 ? 34 : 12,
        ),
        child: Semantics(
          button: true,
          enabled: open != null,
          label: '管理目标，$name，$text',
          onTap: open,
          excludeSemantics: true,
          child: InkWell(
            onTap: open,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              constraints: BoxConstraints(
                minHeight: MediaQuery.sizeOf(context).height <= 560 ? 36 : 48,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth:
                          (size.maxWidth - 70).clamp(0, double.infinity) * .68,
                    ),
                    child: Text(
                      '目标 · $name',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style.copyWith(
                        color: colors.onSurface,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.keyboard_arrow_down,
                    color: colors.onSurfaceVariant,
                    size: 13,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      text.replaceAll(RegExp(r'[\r\n]+'), ' '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style.copyWith(color: colors.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const goalPlainText = '目标只支持纯文本，请先处理引用、附件和技能';

bool supportsGoalText(Workbench w) =>
    w.quotes.items.isEmpty && w.files.isEmpty && w.composition.skills.isEmpty;

typedef GoalChoice = ({String action, String text});

/// Only the objective is edited here. The actual conversation editor remains
/// mounted with its own draft, plan, selection and keyboard state.
Future<GoalChoice?> goalPanel(
  BuildContext context,
  Workbench w,
  Snapshot s,
  bool Function() valid, {
  String argument = '',
}) {
  final original = str(s.goal['objective']);
  final edit = s.commands.contains('edit');
  final create = s.commands.contains('create');
  final initial = create ? argument : original;
  var objective = initial;
  return showModalBottomSheet<GoalChoice>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    requestFocus: argument.isNotEmpty,
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : null,
    builder: (ctx) => ListenableBuilder(
      listenable: w,
      builder: (ctx, _) => StatefulBuilder(
        builder: (ctx, change) {
          if (!valid()) {
            return const SafeArea(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Text('目标或会话已变化，请重新打开'),
              ),
            );
          }
          final locked =
              w.pending.isNotEmpty ||
              w.busy ||
              w.projectBusy ||
              w.onlineActionsPaused ||
              w.suspended ||
              w.pickerPaused;
          final plain = supportsGoalText(w);
          final text = objective.trim();
          final style = Theme.of(ctx).textTheme;
          final colors = Theme.of(ctx).colorScheme;
          final canSave =
              !locked &&
              plain &&
              text.isNotEmpty &&
              text.length <= 4000 &&
              (!edit || text != original.trim());
          void choose(String op) => Navigator.pop(ctx, (
            action: op,
            text: op == 'create' || op == 'edit' ? text : '',
          ));
          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(ctx).bottom,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text('管理目标', style: style.titleLarge)),
                        if (argument.isNotEmpty)
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('取消'),
                          )
                        else
                          IconButton(
                            tooltip: '关闭',
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.pop(ctx),
                          ),
                      ],
                    ),
                    if (goalNames.containsKey(s.goalState))
                      Text(goalNames[s.goalState]!, style: style.labelLarge),
                    if (!edit && original.isNotEmpty) SelectableText(original),
                    if (edit || create)
                      TextFormField(
                        initialValue: initial,
                        autofocus: argument.isNotEmpty,
                        readOnly: locked || !plain,
                        minLines: 2,
                        maxLines: 7,
                        maxLength: 4000,
                        decoration: const InputDecoration(hintText: '输入目标'),
                        onChanged: (value) => change(() => objective = value),
                      ),
                    if (w.pending.isNotEmpty)
                      const Text('操作结果待核对，请先查看原目标')
                    else if (!plain && (create || edit))
                      const Text(goalPlainText)
                    else if (s.active &&
                        s.canGoal &&
                        (s.goalState.isEmpty || s.goalState == 'complete'))
                      const Text('当前任务结束后可以设置目标'),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final op in s.commands.where(
                          (op) => op != 'compact',
                        ))
                          if (op == 'create' || op == 'edit')
                            FilledButton(
                              onPressed: canSave ? () => choose(op) : null,
                              child: Text(
                                op == 'edit'
                                    ? '保存修改'
                                    : argument.isEmpty
                                    ? '开始执行'
                                    : '创建并开始',
                              ),
                            )
                          else
                            TextButton(
                              style: op == 'cancel'
                                  ? TextButton.styleFrom(
                                      foregroundColor: colors.error,
                                    )
                                  : null,
                              onPressed:
                                  locked ||
                                      op == 'resume' &&
                                          edit &&
                                          text != original.trim()
                                  ? null
                                  : () => choose(op),
                              child: Text(
                                op == 'resume' ? '继续执行' : commandLabels[op]!,
                              ),
                            ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}
