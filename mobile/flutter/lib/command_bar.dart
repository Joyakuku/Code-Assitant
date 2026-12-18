import 'package:flutter/material.dart';
import 'slash_input.dart';

class CommandBar extends StatelessWidget {
  const CommandBar(this.input, this.enabled, this.choose, {super.key});
  final SlashInput input;
  final Iterable<String> enabled;
  final ValueChanged<String>? choose;
  @override
  Widget build(BuildContext context) {
    final options = input.matches(enabled).toList();
    final problem = input.command.isEmpty
        ? null
        : input.error(input.command, enabled);
    if (problem != null) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Semantics(
          liveRegion: true,
          child: Text(
            problem,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      );
    }
    if (options.isEmpty) return const SizedBox.shrink();
    return SingleChildScrollView(
      key: ValueKey(input.query),
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final key in options)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ActionChip(
                label: Text('/$key · ${slashLabels[key]}'),
                onPressed: choose == null ? null : () => choose!(key),
              ),
            ),
        ],
      ),
    );
  }
}
