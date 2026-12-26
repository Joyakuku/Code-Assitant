import 'package:flutter/material.dart';
import 'activity_copy.dart';
import 'reading.dart';
import 'quote_reading.dart';
import 'quote_selection.dart';
import 'preferences.dart';
import 'transport.dart';

import 'activity_fragments.dart';
export 'activity_fragments.dart';

String? activityQuoteLabel(Json row, ActivityPart part, {Json? page}) {
  if (page == null
      ? row['truncated'] == true
      : page['offset'] != 0 || page['next'] != null) {
    return null;
  }
  return switch (part) {
    ActivityPart.input => row['kind'] == 'commandExecution' ? '引用命令' : '引用输入',
    ActivityPart.output => '引用输出',
    ActivityPart.body => null,
  };
}

typedef LocalActivityQuote =
    Widget Function(ActivityPart part, String text, Widget child);

class ActivitySections extends StatelessWidget {
  ActivitySections(
    Reading reading,
    this.row, {
    super.key,
    this.page,
    this.origin,
    this.reveal = false,
  }) : source = reading,
       localQuote = null,
       prefs = reading.w.preferences,
       scope = reading.snapshot.binding;
  const ActivitySections.offline(
    this.scope,
    this.prefs,
    this.row, {
    super.key,
    this.reveal = false,
    this.localQuote,
  }) : page = null,
       source = null,
       origin = null;
  final LocalActivityQuote? localQuote;
  final Reading? source;
  final ProcessStepSource? origin;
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
    Widget body(String content, [ActivityPart part = ActivityPart.body]) {
      final child = SelectableText(
        content,
        key: const PageStorageKey('activity-text'),
        contextMenuBuilder: quoteToolbar,
        style: TextStyle(height: 1.5, fontSize: prefs.fontSize.toDouble()),
      );
      if (isReasoning(row) ||
          content.isEmpty ||
          part == ActivityPart.body && row.containsKey('activityInputLength')) {
        return child;
      }
      final reading = source;
      if (reading == null) {
        return localQuote?.call(part, content, child) ?? child;
      }
      return ReadingQuote(
        reading,
        step: origin,
        part: part,
        page: page,
      ).wrap(child, content, whole: activityQuoteLabel(row, part, page: page));
    }

    if (isReasoning(row)) return body(text);
    if (pieces == null && (reveal || prefs.expandInput && prefs.expandOutput)) {
      return body(text);
    }
    final parts = pieces ?? {ActivityPart.body: text};
    if (reveal && row['kind'] == 'commandExecution') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final part in parts.entries) ...[
            if (part.key == ActivityPart.output)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  '运行结果',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
            Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(14),
              ),
              padding: const EdgeInsets.all(14),
              child: body(part.value, part.key),
            ),
          ],
        ],
      );
    }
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
            children: [body(e.value, e.key)],
          ),
      ],
    );
  }
}
