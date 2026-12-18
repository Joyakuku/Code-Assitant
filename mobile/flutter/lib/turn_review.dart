import 'dart:convert';
import 'reading.dart';
import 'transport.dart';

bool _failed(Json row) =>
    row['turnError'] == true ||
    str(row['turnError']).isNotEmpty ||
    [
      'failed',
      'error',
      'errored',
      'declined',
      'interrupted',
      'cancelled',
    ].contains(row['status']);

class TurnChanges {
  TurnChanges._(this.source, this.files, this.added, this.removed, this.basis);
  final Json source;
  final List<Json> files;
  final int added, removed;
  final String basis;
  static TurnChanges? parse(Json row) {
    final summary = obj(row['fileSummary']);
    final files = rows(summary['files']);
    if (row['role'] != 'fileChanges' ||
        row['kind'] != 'fileChanges' ||
        row['turnStatus'] != 'completed' ||
        row['turnCompletionKnown'] == false ||
        _failed(row) ||
        ['', 'history'].contains(str(row['turnId'])) ||
        !RegExp(r'^[a-f0-9]{24}-[0-9]+$').hasMatch(str(row['key'])) ||
        !RegExp(r'^[a-f0-9]{24}$').hasMatch(str(row['version'])) ||
        row['detailCursor'] != null && row['detailCursor'] != row['key'] ||
        !['recorded', 'net'].contains(summary['basis']) ||
        files.isEmpty ||
        files.length > 512 ||
        (summary['files'] as List).length != files.length ||
        summary['count'] != files.length) {
      return null;
    }
    int plus = 0, minus = 0;
    for (final file in files) {
      final path = str(file['path']), a = file['added'], r = file['removed'];
      if (path.trim().isEmpty ||
          path.length > 4096 ||
          path.contains(RegExp(r'[\x00-\x1f]')) ||
          a is! int ||
          a < 0 ||
          a > 0x7fffffff ||
          r is! int ||
          r < 0 ||
          r > 0x7fffffff) {
        return null;
      }
      plus += a;
      minus += r;
    }
    if (plus != summary['added'] || minus != summary['removed']) return null;
    return TurnChanges._(
      row,
      files,
      plus,
      minus,
      summary['basis'] == 'net' ? '净变更' : '累计修改',
    );
  }
}

class TurnReview {
  TurnReview(this.reading) : signature = _signature(reading.root);
  final Reading reading;
  final String signature;
  static String _signature(Json row) => jsonEncode([
    row['key'],
    row['version'],
    row['turnId'],
    row['fileSummary'],
    row['turnStatus'],
    row['turnError'],
    row['turnCompletionKnown'],
  ]);
  bool matches(List<Json> messages) {
    final source = reading.root;
    final turn = str(source['turnId']);
    if (turn.isEmpty ||
        turn == 'history' ||
        messages.isEmpty ||
        messages.last['turnId'] != turn ||
        _failed(messages.last)) {
      return false;
    }
    final group = messages.reversed.takeWhile((r) => r['turnId'] == turn);
    final row = group.where((r) => r['key'] == source['key']).singleOrNull;
    return group.where((r) => r['role'] == 'fileChanges').length <= 1 &&
        row != null &&
        _signature(row) == signature;
  }

  bool get current => reading.current && matches(reading.messages);
  Future<void> verify() async {
    if (!current) throw StateError('回合已变化');
    final fresh = await reading.verifySource();
    if (!current ||
        fresh.wire['gaps'] == true ||
        fresh.wire['hasNewer'] == true ||
        fresh.access['readable'] == false ||
        (fresh.turn.isNotEmpty &&
            fresh.active &&
            fresh.turn != reading.root['turnId']) ||
        !matches(rows(fresh.wire['rows']))) {
      throw StateError('回合已变化');
    }
  }

  Future<void> load(TurnPatch patch) async {
    if (patch.changes.source != reading.root || patch.next == null) {
      throw StateError('变更已更新');
    }
    await verify();
    final offset = patch.next!;
    final result = await reading.patch(patch.index, offset);
    await verify();
    patch.accept(result);
  }
}

typedef PatchLine = ({String text, int? before, int? after, String kind});

class TurnPatch {
  TurnPatch(this.changes, this.index) {
    RangeError.checkValidIndex(index, changes.files);
  }
  final TurnChanges changes;
  final int index;
  final lines = <PatchLine>[];
  int? next = 0;
  String _tail = '';
  int? _old, _new;
  void accept(Json wire) {
    final offset = next, data = wire['text'], more = wire['next'];
    if (offset == null ||
        wire['key'] != changes.source['key'] ||
        wire['version'] != changes.source['version'] ||
        wire['fileIndex'] != index ||
        wire['offset'] != offset ||
        data is! String ||
        !wire.containsKey('next') ||
        wire['available'] != data.isNotEmpty ||
        (data.isEmpty && (offset > 0 || more != null)) ||
        data.runes.length > 16000 ||
        more != null && (more is! int || more != offset + data.runes.length)) {
      throw StateError('变更内容已更新');
    }
    if (offset + data.runes.length > 2000000) throw StateError('补丁超过阅读上限');
    final chunks = (_tail + data).split('\n');
    _tail = chunks.removeLast();
    next = more;
    if (next == null && _tail.isNotEmpty) chunks.add(_tail);
    for (final raw in chunks) {
      final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
      final header = RegExp(
        r'^@@ -(\d{1,9})(?:,\d+)? \+(\d{1,9})(?:,\d+)? @@',
      ).firstMatch(line);
      String kind = 'context';
      int? before, after;
      if (header != null) {
        _old = int.parse(header[1]!);
        _new = int.parse(header[2]!);
        kind = 'header';
      } else if (line.startsWith('diff --git ') || line.startsWith('@@')) {
        _old = _new = null;
        kind = 'header';
      } else if (_old == null &&
          (line.startsWith('+++ ') ||
              line.startsWith('--- ') ||
              line.startsWith('index '))) {
        kind = 'header';
      } else {
        if (line.startsWith('+')) kind = 'add';
        if (line.startsWith('-')) kind = 'remove';
        if (_old != null && (kind == 'remove' || line.startsWith(' '))) {
          before = _old;
          _old = _old! + 1;
        }
        if (_new != null && (kind == 'add' || line.startsWith(' '))) {
          after = _new;
          _new = _new! + 1;
        }
      }
      lines.add((text: line, before: before, after: after, kind: kind));
    }
  }
}

typedef PlanStep = ({String text, String status});
bool planSource(Json row) =>
    row['role'] == 'assistant' && row['kind'] == 'plan' ||
    row['role'] == 'activity' &&
        (row['kind'] == 'todo/write' ||
            ['update_plan', 'TodoWrite'].contains(row['toolName']));

List<PlanStep> planSteps(Json row, {Json? body}) {
  if (!planSource(row) ||
      _failed(row) ||
      ['', 'history'].contains(str(row['turnId'])) ||
      (body == null && row['truncated'] == true) ||
      body != null &&
          (body['key'] != row['key'] ||
              body['version'] != row['version'] ||
              body['offset'] != 0 ||
              body['next'] != null ||
              body['bodyLength'] != str(body['text']).runes.length)) {
    return [];
  }
  final result = <PlanStep>[];
  var text = str((body ?? row)['text']);
  if (text.length > 65536) return [];
  if (row['role'] == 'assistant') {
    String fence = '';
    for (final line in const LineSplitter().convert(text)) {
      final start = RegExp(r'^\s*(\x60{3,}|~{3,})').firstMatch(line)?[1];
      if (start != null) {
        if (fence.isEmpty) {
          fence = start;
        } else if (start.startsWith(fence)) {
          fence = '';
        }
        continue;
      }
      if (fence.isNotEmpty ||
          line.startsWith('    ') ||
          line.startsWith('\t')) {
        continue;
      }
      final match = RegExp(
        r'^\s*(?:[-+*]|\d+[.)])\s+\[([ xX])\]\s+(.+)$',
      ).firstMatch(line);
      if (match == null || match[2]!.trim().isEmpty) continue;
      if (result.length >= 128 || match[2]!.length > 2048) return [];
      result.add((
        text: match[2]!.trim(),
        status: match[1] == ' ' ? 'pending' : 'completed',
      ));
    }
    return result;
  }
  final length = row['activityInputLength'] ?? body?['activityInputLength'];
  final output = row['activityOutputOffset'] ?? body?['activityOutputOffset'];
  if (length != null || output != null) {
    if (length is! int ||
        length <= 0 ||
        output is! int ||
        (output != length && output != length + 2) ||
        (output == length && output != text.runes.length) ||
        (output == length + 2 &&
            String.fromCharCodes(text.runes.skip(length).take(2)) != '\n\n') ||
        output > text.runes.length ||
        body?['activityInputLength'] != null &&
            body!['activityInputLength'] != length ||
        body?['activityOutputOffset'] != null &&
            body!['activityOutputOffset'] != output) {
      return [];
    }
    text = String.fromCharCodes(text.runes.take(length));
  }
  if (text.length > 32000) return [];
  try {
    final todo = row['kind'] == 'todo/write' || row['toolName'] == 'TodoWrite';
    final items = obj(jsonDecode(text))[todo ? 'todos' : 'plan'];
    if (items is! List || items.length > 128) return [];
    for (final item in items) {
      final title = str(obj(item)[todo ? 'content' : 'step']).trim(),
          status = str(obj(item)['status']);
      if (title.isEmpty ||
          title.length > 2048 ||
          ![
            'completed',
            'in_progress',
            'inProgress',
            'pending',
          ].contains(status)) {
        return [];
      }
      result.add((
        text: title,
        status: status == 'inProgress' ? 'in_progress' : status,
      ));
    }
    return result;
  } catch (_) {
    return [];
  }
}
