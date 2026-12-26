import 'package:flutter/material.dart';

/// One selection, shared by message management and the side-chat directory.
class InputChoices<T> extends StatelessWidget {
  const InputChoices(this.choices, this.selected, this.select, {super.key});
  final Map<T, String> choices;
  final T selected;
  final ValueChanged<T>? select;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(28),
        child: Row(
          children: [
            for (final entry in choices.entries)
              Expanded(
                child: Semantics(
                  selected: entry.key == selected,
                  button: true,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(28),
                    onTap: select == null ? null : () => select!(entry.key),
                    child: AnimatedContainer(
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 150),
                      margin: const EdgeInsets.all(4),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      alignment: Alignment.center,
                      constraints: const BoxConstraints(minHeight: 38),
                      decoration: BoxDecoration(
                        color: entry.key == selected
                            ? colors.surface
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Text(
                        entry.value,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: entry.key == selected
                              ? colors.primary
                              : colors.onSurface,
                          fontWeight: entry.key == selected
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class ActionSheet extends StatelessWidget {
  const ActionSheet(this.title, this.items, {this.note, super.key});
  final String title;
  final String? note;
  final List<Widget> items;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .8,
      ),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  icon: const Icon(Icons.close_rounded, size: 20),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(note!),
            ),
          ...items,
        ],
      ),
    ),
  );
}

Widget sheetChoice(
  BuildContext context,
  String value,
  IconData icon,
  String name, {
  String? detail,
  bool enabled = true,
}) => ListTile(
  enabled: enabled,
  minTileHeight: 50,
  leading: Icon(icon, size: 20),
  minLeadingWidth: 20,
  horizontalTitleGap: 12,
  title: Text(name),
  subtitle: detail == null
      ? null
      : Text(detail, maxLines: 2, overflow: TextOverflow.ellipsis),
  trailing: const Icon(Icons.chevron_right_rounded, size: 20),
  onTap: enabled ? () => Navigator.pop(context, value) : null,
);
