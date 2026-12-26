import 'agent_notice.dart';
import 'side_chat.dart';
import 'body_reader.dart';
import 'dart:convert';
import 'transport.dart';
import 'reading.dart';
import 'workbench.dart';

bool _question(Json r) =>
    r['role'] == 'user' &&
    r['interaction'] != 'response' &&
    r['turnId'] != 'history' &&
    str(r['turnId']).isNotEmpty &&
    (r['originalQuestion'] == null || r['originalQuestion'] == true);

bool _completed(Json row) =>
    row['turnStatus'] == 'completed' &&
    row['turnCompletionKnown'] != false &&
    row['turnError'] != true &&
    str(row['turnError']).isEmpty &&
    row['role'] != 'error';

// A file summary can follow the last reply. Match the same non-prose
// records both while collecting fragments and while finding their end.
bool _annotation(Json row) =>
    row['role'] == 'event' ||
    isContextCompaction(row) ||
    pureAgentNotice(row) ||
    row['role'] == 'fileChanges' && row['kind'] == 'fileChanges';

// The original question establishes the start. Only an unbroken final prose
// suffix can own the whole-answer actions. Commentary and plans are excluded.
Map<String, Answer> collectAnswers(
  List<Json> messages, {
  bool gaps = false,
  bool newer = false,
  Set<String> breaks = const {},
  Map<String, Answer> previous = const {},
}) {
  final result = <String, Answer>{};
  if (gaps) return result;
  var turn = '';
  var valid = false;
  final parts = <Json>[];
  final seen = <String>{};
  for (final (i, row) in messages.indexed) {
    if (breaks.contains(row['key'])) {
      turn = '';
      valid = false;
      parts.clear();
    }
    final role = row['role'], kind = row['kind'];
    if (_question(row)) {
      turn = str(row['turnId']);
      valid = seen.add(turn);
      if (!valid) turn = '';
      parts.clear();
    }
    if (turn.isEmpty || row['turnId'] != turn || !_completed(row)) {
      turn = '';
      valid = false;
      parts.clear();
      continue;
    }
    if (role == 'user') {
      parts.clear();
      if (!_question(row) && row['truncated'] == true) turn = '';
      continue;
    }
    if (_annotation(row)) continue;
    if (isProcess(row) ||
        row['truncated'] != true &&
            (role == 'assistant' && kind == 'plan' ||
                role == 'activity' &&
                    kind == 'imageGeneration' &&
                    rows(row['attachments']).isNotEmpty)) {
      valid = true;
      parts.clear();
      continue;
    }
    if (role == 'assistant' &&
        row['phase'] == 'commentary' &&
        row['truncated'] != true &&
        parts.isEmpty) {
      continue;
    }
    final finalPhase =
        row['phase'] == 'final_answer' ||
        row['phase'] == null && row['forkable'] == true;
    if (role != 'assistant' ||
        isReasoning(row) ||
        !finalPhase ||
        str(row['text']).trim().isEmpty ||
        str(row['key']).isEmpty ||
        [
          'loading',
          'placeholder',
          'contextCompaction',
          'plan',
        ].contains(kind) ||
        row['truncated'] == true &&
            !RegExp(r'^[a-f0-9]{24}$').hasMatch(str(row['version']))) {
      valid = false;
      continue;
    }
    parts.add(row);
    var next = i + 1;
    while (next < messages.length &&
        !breaks.contains(messages[next]['key']) &&
        _annotation(messages[next]) &&
        messages[next]['turnId'] == turn &&
        _completed(messages[next])) {
      next++;
    }
    if (valid &&
        (next == messages.length
            ? !newer
            : !breaks.contains(messages[next]['key']) &&
                  _question(messages[next]) &&
                  messages[next]['turnId'] != turn)) {
      final held = previous[row['key']];
      result[row['key']] =
          held != null &&
              held.parts.length == parts.length &&
              parts.indexed.every(
                (pair) => identical(pair.$2, held.parts[pair.$1]),
              )
          ? held
          : Answer(List.unmodifiable(parts));
    }
  }
  return result;
}

class Answer {
  Answer(this.parts)
    : signature = jsonEncode([
        for (final r in parts)
          [r['turnId'], r['key'], r['version'], r['truncated'], r['text']],
      ]);
  final List<Json> parts;
  final String signature;
  String get key => parts.last['key'];
  bool get paged => parts.any((r) => r['truncated'] == true);
  Future<String> resolve(
    Workbench w,
    int ticket, {
    bool Function()? cancelled,
    SideReader? side,
  }) async {
    void guard() {
      if (ticket != w.generation ||
          !w.connected ||
          cancelled?.call() == true ||
          side != null &&
              (!identical(side.w, w) || !side.current || side.invalid) ||
          (side?.answers ?? w.answers)[key]?.signature != signature) {
        throw StateError('答复发生变化，请重新打开');
      }
    }

    guard();
    final reading = side == null
        ? Reading(w, parts.last)
        : Reading.side(side, parts.last);
    final s = reading.snapshot;
    if (paged || side != null) await reading.verifySource();
    guard();
    final buffer = StringBuffer();
    for (final r in parts) {
      if (buffer.isNotEmpty) buffer.write('\n\n');
      if (r['truncated'] != true) {
        buffer.write(r['text']);
        continue;
      }
      final saved = reading.bodies.lookup(s, r);
      if (saved != null && saved.complete) {
        if (buffer.length + saved.text.length > 2000000) {
          throw StateError('答复过长，请分段复制');
        }
        buffer.write(saved.text);
        continue;
      }
      int? length;
      var start = 0;
      final complete = StringBuffer();
      do {
        guard();
        final piece = await readBodyPage(w.api, s, r, start, length);
        guard();
        length = piece['bodyLength'];
        if (length! > 2000000 || buffer.length + length > 2000000) {
          throw StateError('答复过长，请分段复制');
        }
        complete.write(piece['text']);
        start = piece['next'] ?? length;
      } while (start < length);
      buffer.write(complete);
    }
    if (paged) await reading.verifySource();
    guard();
    return buffer.toString();
  }
}

Future<void> quoteText(
  Workbench w,
  int ticket,
  String text, {
  String source = '',
}) async {
  if (w.generation != ticket ||
      !w.connected ||
      w.view == null ||
      w.busy ||
      w.projectBusy ||
      w.pending.isNotEmpty ||
      text.trim().isEmpty) {
    throw StateError('请核对当前会话和发送状态');
  }
  await w.changeQuotes(w.quotes.add(text, source), ticket);
}
