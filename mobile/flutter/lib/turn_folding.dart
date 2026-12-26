import 'package:flutter/material.dart';
import 'agent_notice.dart';
import 'answers.dart';
import 'gateway.dart';
import 'reading.dart';
import 'reading_position.dart';
import 'timeline_clock.dart';
import 'transport.dart';
import 'turn_review.dart';

typedef TurnIdentity = (String, String, String);

// The gateway tags both the question and subsequent submissions in this
// turn. Their delivery receipts are independent of outstanding approvals.
bool _submittedInput(Json row) =>
    row['role'] == 'user' &&
    row['originalQuestion'] is bool &&
    (row['interaction'] == null ||
        row['originalQuestion'] == false && row['interaction'] == 'response') &&
    (row['kind'] == 'userMessage' || row['kind'] == 'steeringUserMessage');

bool _blocks(Json row) =>
    str(row['key']).isEmpty ||
    row['turnStatus'] != 'completed' ||
    row['turnCompletionKnown'] == false ||
    row['role'] == 'error' ||
    row['turnError'] == true ||
    str(row['turnError']).isNotEmpty ||
    row['processAlert'] != null &&
        !(isProcess(row) && row['processAlert'] == 'failed') ||
    row['alert'] != null ||
    row['requestId'] != null && !_submittedInput(row) ||
    rows(row['requests']).isNotEmpty ||
    ![null, '', 'completed', 'success', 'succeeded'].contains(row['status']) &&
        !(row['status'] == 'accepted' && _submittedInput(row));

String elapsedLabel(Iterable<Json> group) {
  TurnInstant? start, end;
  Object? priorStart, priorEnd;
  for (final item in group) {
    final a = item['turnStartedAt'], b = item['turnCompletedAt'];
    if (a != null && a != priorStart) {
      final value = turnInstant(a);
      if (value == null || start != null && value != start) return '';
      start = value;
      priorStart = a;
    }
    if (b != null && b != priorEnd) {
      final value = turnInstant(b);
      if (value == null || end != null && value != end) return '';
      end = value;
      priorEnd = b;
    }
  }
  if (start == null ||
      end == null ||
      start.relative != end.relative ||
      end.millis < start.millis) {
    return '';
  }
  final seconds = (end.millis - start.millis) ~/ 1000;
  if (seconds == 0) return '用时不到 1 秒';
  return '用时 ${[if (seconds >= 3600) '${seconds ~/ 3600} 小时', if (seconds ~/ 60 % 60 > 0) '${seconds ~/ 60 % 60} 分', if (seconds % 60 > 0) '${seconds % 60} 秒'].join(' ')}';
}

class TurnHeader {
  TurnHeader(this.id, this.label, this.open, this.count);
  final TurnIdentity id;
  final String label;
  final bool open;
  final int count;
  String get summary =>
      count == 0 ? label : '思考与执行${label.isEmpty ? "" : " · $label"}';
}

// Measure before the slivers change. The first surviving row can start below
// the viewport's top if the row above it just collapsed. Keep that signed
// offset for this layout only, never in the persisted bookmark.
({int index, double offset})? visibleRow(
  GlobalKey viewport,
  Map<String, GlobalKey> keys,
  List<Json> previous, {
  List<Json>? retained,
}) {
  final box = viewport.currentContext?.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  var best = double.infinity, index = -1;
  for (final (i, row) in previous.indexed) {
    final child = keys[row['key']]?.currentContext?.findRenderObject();
    if (child is! RenderBox || !child.attached || !child.hasSize) continue;
    final y = child.localToGlobal(Offset.zero, ancestor: box).dy;
    if (!y.isFinite ||
        y >= best ||
        y >= box.size.height ||
        y + child.size.height <= 0) {
      continue;
    }
    // Warm slots can include display-only objects that cannot be serialized
    // to prove an unversioned row. Leave those to the verified bookmark.
    if (retained != null &&
        (str(row['version']).isEmpty ||
            !ReadingPosition.at(row).unique(retained))) {
      continue;
    }
    best = y;
    index = i;
  }
  return index < 0 ? null : (index: index, offset: -best);
}

// Never synthesize rows in the source timeline. Editing, file lookup,
// search, approvals and paging all keep the original message identities.
class TurnLayout {
  final items = <Json>[];
  final headers = Map<Json, TurnHeader>.identity();
  final hiddenBy = <String, Json>{};
  final expanded = Set<Json>.identity();
  // Keep both timeline rows intact. Only the original, authorized Answer
  // can supply a toolbar. Local frames can reserve its space, never rebuild it.
  final deferred = Map<Json, String>.identity();
  final afterChanges = Map<Json, Answer>.identity();
  final reserved = Set<Json>.identity();
  static String _changeId(Json row) => "${row['key']}:${row['version']}";
  static final _savedId = RegExp(r'^[a-f0-9]{24}-[0-9]+:[a-f0-9]{24}$');
  static bool validSavedToolbar(Json row) =>
      row['role'] == 'assistant' &&
      row['actions'] == true &&
      row['answer'] == true &&
      row['partial'] != true &&
      _savedId.hasMatch(str(row['changesAfter']));

  void _placeToolbar(
    List<Json> work,
    Answer answer,
    Map<Json, Json>? predecessors,
    bool Function(Json)? verified,
  ) {
    if (work.length < 2 || work.last['role'] != 'fileChanges') return;
    final card = work.last, owner = work[work.length - 2];
    if (!identical(owner, answer.parts.last) ||
        predecessors != null && !identical(predecessors[card], owner) ||
        work.take(work.length - 1).any((row) => row['role'] == 'fileChanges') ||
        answer.parts.any(
          (row) =>
              row['turnId'] != card['turnId'] ||
              str(row['version']).isEmpty ||
              !_displayable(row, verified),
        ) ||
        card['truncated'] == true ||
        TurnChanges.parse(card) == null) {
      return;
    }
    deferred[owner] = _changeId(card);
    afterChanges[card] = answer;
  }

  bool differsFrom(List<Json> previous) {
    if (previous.length != items.length) return true;
    for (var i = 0; i < items.length; i++) {
      final old = previous[i], next = items[i];
      if (old['key'] != next['key'] ||
          old['version'] != next['version'] ||
          old['text'] != next['text'] ||
          old['truncated'] != next['truncated']) {
        return true;
      }
    }
    return false;
  }

  ReadingPosition? retainVisible(
    GlobalKey viewport,
    Map<String, GlobalKey> keys,
    List<Json> previous,
  ) {
    final point = visibleRow(viewport, keys, previous, retained: items);
    if (point != null) {
      return ReadingPosition.at(previous[point.index], point.offset);
    }
    // Nothing on screen survived. A hidden step belongs to its own
    // question, but its offset has no meaning in the shorter disclosure.
    final prior = visibleRow(viewport, keys, previous);
    final owner = prior == null ? null : hiddenBy[previous[prior.index]['key']];
    return owner == null ? null : ReadingPosition.at(owner);
  }

  TurnLayout();
  TurnLayout.local(List<Json> rows, {Set<String> gaps = const {}}) {
    items.addAll(visibleAgentRows(rows));
    for (var i = 1; i < rows.length; i++) {
      final card = rows[i], owner = rows[i - 1];
      if (card['changes'] case [int _, int _, int _, bool _, bool _]
          when card['role'] == 'fileChanges' &&
              !gaps.contains(card['key']) &&
              validSavedToolbar(owner) &&
              owner['changesAfter'] == _changeId(card)) {
        deferred[owner] = _changeId(card);
        reserved.add(card);
      }
    }
    for (final row in items) {
      final summary = str(row['summary']);
      if (summary.isEmpty) continue;
      final disclosure = summary == '思考与执行' || summary.startsWith('思考与执行 · ');
      headers[row] = TurnHeader(
        ('', '', str(row['key'])),
        disclosure
            ? summary.replaceFirst(RegExp(r'^思考与执行( · )?'), '')
            : summary,
        row['expanded'] == true,
        disclosure ? 1 : 0,
      );
    }
  }

  Widget decorate(
    Json row,
    Widget child,
    ValueChanged<TurnHeader>? toggle, {
    Key? key,
  }) {
    final header = headers[row];
    if (header == null) return KeyedSubtree(key: key, child: child);
    return Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [child, TurnDisclosure(header, toggle)],
    );
  }
}

class TurnDisclosure extends StatelessWidget {
  const TurnDisclosure(this.header, this.toggle, {super.key});
  final TurnHeader header;
  final ValueChanged<TurnHeader>? toggle;
  @override
  Widget build(BuildContext context) => header.count == 0
      ? Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(header.label, style: const TextStyle(fontSize: 13)),
        )
      : Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 8, right: 8),
            child: Semantics(
              label: header.open ? '收起思考与执行' : '展开思考与执行',
              expanded: header.open,
              child: TextButton.icon(
                key: ValueKey(header.open ? '收起思考与执行' : '展开思考与执行'),
                iconAlignment: IconAlignment.end,
                onPressed: toggle == null ? null : () => toggle!(header),
                style: TextButton.styleFrom(
                  minimumSize: const Size.square(48),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  foregroundColor: Theme.of(
                    context,
                  ).colorScheme.onSurfaceVariant,
                  disabledForegroundColor: Theme.of(
                    context,
                  ).colorScheme.onSurfaceVariant,
                ),
                icon: Icon(
                  header.open ? Icons.expand_more : Icons.chevron_right,
                  size: 19,
                ),
                label: Text(
                  header.label.isEmpty ? '思考与执行' : header.label,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.normal,
                  ),
                ),
              ),
            ),
          ),
        );
}

// A detail cursor proves ownership, not completeness. A previously checked
// full display may keep a disclosure while grants are being refreshed.
bool _displayable(Json row, bool Function(Json)? complete) =>
    row['truncated'] != true || complete?.call(row) == true;

// Rows are immutable once committed. Reuse only the static structure of a
// verified completed turn. User choices and current grants are never cached.
class _TurnStructure {
  _TurnStructure(this.members, this.answer, this.time, this.foldable);
  final List<Json> members;
  final Answer answer;
  final String time;
  final Set<Json> foldable;
  bool matches(List<Json> rows, Answer next) {
    if (answer != next || members.length != rows.length) return false;
    for (int i = 0; i < members.length; i++) {
      if (!identical(members[i], rows[i])) return false;
    }
    return true;
  }
}

class TurnChoices {
  Expando<_TurnStructure> _structures = Expando<_TurnStructure>();
  final _open = <TurnIdentity>{};
  ReadingPosition? reveal;
  void restore(String binding, List<(String, String)> saved) {
    for (final t in saved) {
      _remember((binding, t.$1, t.$2));
    }
  }

  void toggle(TurnHeader h) {
    if (h.open) {
      _open.remove(h.id);
    } else {
      _remember(h.id);
    }
  }

  void _remember(TurnIdentity id) {
    _open.remove(id);
    _open.add(id);
    if (_open.length > 128) _open.remove(_open.first);
  }

  void reset() {
    _open.clear();
    _structures = Expando<_TurnStructure>();
    reveal = null;
  }

  TurnLayout project(
    Snapshot source,
    List<Json> original,
    Map<String, Answer> answers, {
    bool Function(Json)? complete,
    bool Function(Json)? verified,
  }) {
    final messages = visibleAgentRows(original);
    final layout = TurnLayout();
    final selected = reveal;
    reveal = null;
    if (answers.isEmpty || source.wire['gaps'] == true) {
      layout.items.addAll(messages);
      return layout;
    }
    final last = messages.lastOrNull?['turnId'];
    final requests = source.meta['requests'];
    final passiveIdle =
        requests == null &&
        source.wire['readOnly'] == true &&
        source.wire['noPendingRequests'] == true &&
        source.wire['pendingFinal'] != true &&
        str(source.wire['sourceVersion']).isNotEmpty &&
        source.meta['status'] == 'idle' &&
        source.meta['connected'] == true;
    final pending =
        (requests is List ? requests.isNotEmpty : !passiveIdle) ||
        source.meta['connectionState'] == 'awaiting' ||
        source.active;
    final binding = source.binding;
    // A filtered event must not make non-neighbouring messages look adjacent.
    final predecessors = identical(messages, original)
        ? null
        : (Map<Json, Json>.identity()..addEntries([
            for (var i = 1; i < original.length; i++)
              if (original[i]['role'] == 'fileChanges')
                MapEntry(original[i], original[i - 1]),
          ]));
    final turns = <String, int>{};
    String? prior;
    for (final row in messages) {
      final turn = str(row['turnId']);
      if (prior != turn) turns[turn] = (turns[turn] ?? 0) + 1;
      prior = turn;
    }
    for (var i = 0; i < messages.length;) {
      final question = messages[i++], turn = str(question['turnId']);
      layout.items.add(question);
      if (question['role'] != 'user' ||
          question['originalQuestion'] != true ||
          !_displayable(question, complete) ||
          question['interaction'] == 'response' ||
          turn.isEmpty ||
          turn == 'history' ||
          turns[turn] != 1 ||
          _blocks(question) ||
          (pending && last == turn)) {
        continue;
      }
      final start = i;
      while (i < messages.length && messages[i]['turnId'] == turn) {
        i++;
      }
      final work = messages.sublist(start, i);
      final answer = work
          .map((r) => answers[str(r['key'])])
          .whereType<Answer>()
          .singleOrNull;
      if (answer == null ||
          answer.paged && answer.parts.any((r) => !_displayable(r, complete)) ||
          work.any((r) => _blocks(r) || r['originalQuestion'] == true)) {
        layout.items.addAll(work);
        continue;
      }
      if (source.meta['loadingHistory'] != true &&
          source.meta['connected'] != false &&
          source.access['readable'] != false &&
          source.wire['readable'] != false &&
          source.wire['pendingFinal'] != true &&
          source.wire['hasNewer'] != true) {
        layout._placeToolbar(work, answer, predecessors, verified);
      }
      final first = work.indexOf(answer.parts.first);
      final id = (binding, turn, str(question['key']));
      final cached = _structures[question];
      final reusable = cached != null && cached.matches(work, answer);
      final time = reusable ? cached.time : elapsedLabel([question, ...work]);
      if (first == 0 && time.isNotEmpty) {
        layout.headers[question] = TurnHeader(id, time, false, 0);
      }
      if (first <= 0) {
        layout.items.addAll(work);
        continue;
      }
      final foldable = reusable
          ? cached.foldable
          : work
                .take(first)
                .where(
                  (r) =>
                      (isProcess(r) ||
                          isContextCompaction(r) ||
                          r['kind'] == 'plan' ||
                          r['role'] == 'user' &&
                              r['interaction'] == 'response') &&
                      r['role'] != 'fileChanges' &&
                      r['fileSummary'] == null &&
                      rows(r['attachments']).isEmpty &&
                      rows(r['changes']).isEmpty,
                )
                .toSet();
      if (!reusable) {
        _structures[question] = _TurnStructure(work, answer, time, foldable);
      }
      if (foldable.isEmpty) {
        if (time.isNotEmpty) {
          layout.headers[question] = TurnHeader(id, time, false, 0);
        }
        layout.items.addAll(work);
        continue;
      }
      if (selected != null && foldable.any(selected.matches)) _remember(id);
      final open = _open.contains(id);
      layout.headers[question] = TurnHeader(id, time, open, foldable.length);
      if (open) layout.expanded.addAll(foldable);
      for (final row in work) {
        if (!open && foldable.contains(row)) {
          layout.hiddenBy[str(row['key'])] = question;
        } else {
          layout.items.add(row);
        }
      }
    }
    return layout;
  }
}
