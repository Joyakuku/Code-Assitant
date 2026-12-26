import 'package:flutter/material.dart';

/// Equal segments for short choices. Move whole labels to separate rows when
/// the available width or system text scale makes a single row unreadable.
class ChoiceStrip<T extends Object> extends StatelessWidget {
  const ChoiceStrip({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });
  final Map<T, String> options;
  final T value;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final font = theme.textTheme.labelLarge!;
    final em = MediaQuery.textScalerOf(context).scale(font.fontSize ?? 14);
    final radius = BorderRadius.circular(22);
    return LayoutBuilder(
      builder: (context, constraints) {
        final longest = options.values.fold<int>(
          0,
          (n, name) => n > name.length ? n : name.length,
        );
        final stacked =
            constraints.maxWidth < (longest * em + 10) * options.length + 8;
        Widget choice(MapEntry<T, String> entry) {
          final selected = value == entry.key;
          final tap = onChanged;
          return Semantics(
            selected: selected,
            button: true,
            enabled: tap != null,
            child: Material(
              color: selected ? colors.surface : Colors.transparent,
              borderRadius: radius,
              child: InkWell(
                borderRadius: radius,
                onTap: tap == null ? null : () => tap(entry.key),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 40),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 5,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    entry.value,
                    textAlign: TextAlign.center,
                    style: font.copyWith(
                      color: tap == null
                          ? theme.disabledColor
                          : selected
                          ? colors.primary
                          : colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        return DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surfaceContainerHigh,
            borderRadius: radius,
          ),
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: stacked
                ? Column(
                    children: [
                      for (final item in options.entries) choice(item),
                    ],
                  )
                : Row(
                    children: [
                      for (final item in options.entries)
                        Expanded(child: choice(item)),
                    ],
                  ),
          ),
        );
      },
    );
  }
}
