import 'package:flutter/widgets.dart';

/// The command buffer is private to one verified PTY and never serialized.
class TerminalEditor {
  TerminalEditor(this.id, this.chatKey);
  final String chatKey;
  final String id;
  TextEditingValue value = TextEditingValue.empty;
  bool direct = false;
  double font = 13;
  void remember(TextEditingValue next) {
    // A reopened field cannot reuse a composing range owned by the old IME.
    value = next.copyWith(composing: TextRange.empty);
  }
}

/// Offset helpers use grapheme boundaries, while the gateway and Flutter
/// selection APIs use UTF-16 offsets.
TextEditingValue editTerminalDraft(TextEditingValue input, String key) {
  if (key == '清空草稿') return TextEditingValue.empty;
  final text = input.text, selection = input.selection;
  if (!selection.isValid || selection.end > text.length) return input;
  final start = selection.start, end = selection.end;
  final breaks = <int>[0];
  for (final cluster in text.characters) {
    breaks.add(breaks.last + cluster.length);
  }
  final a = breaks.indexOf(start), b = breaks.indexOf(end);
  if (a < 0 || b < 0) return input;
  TextEditingValue place(int at) => input.copyWith(
    selection: TextSelection.collapsed(offset: at),
    composing: TextRange.empty,
  );
  switch (key) {
    case '←':
      return place(start != end || a == 0 ? start : breaks[a - 1]);
    case '→':
      return place(
        start != end || b == breaks.length - 1 ? end : breaks[b + 1],
      );
    case '退格':
      if (end == 0) return input;
      final from = start == end ? breaks[a - 1] : start;
      return TextEditingValue(
        text: text.replaceRange(from, end, ''),
        selection: TextSelection.collapsed(offset: from),
      );
    case '↑':
    case '↓':
      int lineStart(int at) {
        while (at > 0 && text.codeUnitAt(breaks[at] - 1) != 10) {
          at--;
        }
        return at;
      }
      int lineEnd(int at) {
        while (at < breaks.length - 1 &&
            text.codeUnitAt(breaks[at + 1] - 1) != 10) {
          at++;
        }
        return at;
      }
      final current = lineStart(a), column = a - current;
      int next;
      if (key == '↑') {
        if (current == 0) return input;
        next = lineStart(current - 1);
      } else {
        next = lineEnd(a) + 1;
        if (next >= breaks.length) return input;
      }
      return place(breaks[(next + column).clamp(next, lineEnd(next))]);
    default:
      return input;
  }
}
