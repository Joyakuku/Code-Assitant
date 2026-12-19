import 'package:flutter/material.dart';
import 'activity_copy.dart';
import 'reading.dart';
import 'preferences.dart';
import 'transport.dart';

// Preserve the original body offsets. A preview or page may end midway
// through the command, the two newlines, or the output.
Map<ActivityPart, String>? activityFragments(Json row, {Json? page}) {
  final source = ActivityText(row);
  if (!source.split || source.choices.isEmpty) return null;
  final text = str((page ?? row)['text']);
  final runes = text.runes;
  final start = page == null ? 0 : page['offset'];
  final end = source.length as int, output = source.offset as int;
  if (start is! int ||
      start < 0 ||
      page != null &&
          (page['activityInputLength'] != end ||
              page['activityOutputOffset'] != output ||
              page['key'] != row['key'] ||
              page['version'] != row['version'] ||
              page['turnId'] != null && page['turnId'] != row['turnId'] ||
              page['bodyLength'] is! int)) {
    return null;
  }
  final length = runes.length, stop = start + length;
  final total = page != null
      ? page['bodyLength'] as int
      : row['truncated'] == true
      ? null
      : length;
  if (total != null &&
      (stop > total ||
          output > total ||
          output == end && end > 0 && total != end ||
          output > end && output == total)) {
    return null;
  }
  String fragment(int a, int b) => String.fromCharCodes(
    runes
        .skip((a - start).clamp(0, length))
        .take((b.clamp(start, stop) - a.clamp(start, stop)).clamp(0, length)),
  );
  if (fragment(end, output).runes.any((r) => r != 10)) return null;
  return {
    if (start < end && length > 0) ActivityPart.input: fragment(start, end),
    if (stop > output && length > 0)
      ActivityPart.output: fragment(output, stop),
  };
}

class ActivitySections extends StatelessWidget {
  ActivitySections(Reading reading, this.row, {super.key, this.page})
    : prefs = reading.w.preferences,
      scope = reading.snapshot.binding,
      reveal = false;
  const ActivitySections.offline(
    this.scope,
    this.prefs,
    this.row, {
    super.key,
    this.reveal = false,
  }) : page = null;
  final DisplayPreferences prefs;
  final String scope;
  final bool reveal;
  final Json row;
  final Json? page;
  @override
  Widget build(BuildContext context) {
    final labels = ActivityText(row).choices;
    final pieces = activityFragments(row, page: page);
    final text = str((page ?? row)['text']);
    Widget body(String content) => SelectableText(
      content,
      key: const PageStorageKey('activity-text'),
      style: TextStyle(height: 1.5, fontSize: prefs.fontSize.toDouble()),
    );
    if (isReasoning(row)) return body(text);
    if (pieces == null && (reveal || prefs.expandInput && prefs.expandOutput)) {
      return body(text);
    }
    final parts = pieces ?? {ActivityPart.body: text};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final e in parts.entries)
          ExpansionTile(
            key: PageStorageKey((
              scope,
              reveal,
              row['turnId'],
              row['key'],
              row['version'],
              page?['offset'],
              e.key,
            )),
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: 10),
            expandedAlignment: Alignment.centerLeft,
            shape: const Border(),
            initiallyExpanded:
                reveal ||
                switch (e.key) {
                  ActivityPart.input => prefs.expandInput,
                  ActivityPart.output => prefs.expandOutput,
                  ActivityPart.body => false,
                },
            title: Text(labels[e.key] ?? '工具内容'),
            children: [body(e.value)],
          ),
      ],
    );
  }
}
