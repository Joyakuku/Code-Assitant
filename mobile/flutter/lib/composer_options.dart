import 'package:flutter/material.dart';

import 'composer.dart';
import 'gateway.dart';
import 'transport.dart';

/// Only display a state reported by the selected session. Read-only sessions
/// may still name their mode without obtaining a configuration grant.
String composerPermission(Snapshot s) => s.deep
    ? str(s.meta['permissionLabel']).trim()
    : permissionNames[s.meta['permissionMode']] ?? '';

class ComposerOptions extends StatelessWidget {
  const ComposerOptions({
    required this.model,
    required this.permission,
    this.chooseModel,
    this.choosePermission,
    this.restoring = false,
    super.key,
  });
  final String model, permission;
  final VoidCallback? chooseModel, choosePermission;
  final bool restoring;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final style = TextButton.styleFrom(
      foregroundColor: colors.onSurface,
      disabledForegroundColor: colors.onSurfaceVariant,
      textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(fontSize: 13),
      minimumSize: const Size(44, 44),
      padding: const EdgeInsets.symmetric(horizontal: 4),
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final tight =
            bounds.maxWidth < 172 ||
            MediaQuery.textScalerOf(context).scale(13) > 16;
        final full = permission == permissionNames['full-access'];
        final label = Text(model, maxLines: 1, overflow: TextOverflow.ellipsis);
        return Row(
          children: [
            Flexible(
              flex: 3,
              child: tight
                  ? TextButton(
                      style: style,
                      onPressed: chooseModel,
                      child: label,
                    )
                  : TextButton.icon(
                      style: style,
                      onPressed: chooseModel,
                      icon: const Icon(Icons.tune_rounded, size: 16),
                      label: label,
                    ),
            ),
            if (permission.isNotEmpty)
              Flexible(
                flex: 2,
                child: Visibility.maintain(
                  visible: !restoring,
                  child: TextButton(
                    style: style,
                    onPressed: choosePermission,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            permission,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: full ? TextStyle(color: colors.error) : null,
                          ),
                        ),
                        if (!tight && choosePermission != null)
                          const Icon(Icons.expand_more, size: 15),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class ComposerStop extends StatelessWidget {
  const ComposerStop({this.onPressed, super.key});
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: '停止任务',
    child: TextButton(
      style: TextButton.styleFrom(
        minimumSize: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        foregroundColor: Theme.of(context).colorScheme.error,
      ),
      onPressed: onPressed,
      child: const Text('停止', maxLines: 1),
    ),
  );
}
