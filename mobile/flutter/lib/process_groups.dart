import 'agent_notice.dart';
import 'dart:convert';
import 'transport.dart';

enum _Category { lookup, command, pause, separate }

_Category _category(Json row) {
  // A group must never conceal a pending action, an error, a change or an
  // attachment. Unknown action metadata cannot imply a file read.
  if (str(row['turnId']).isEmpty ||
      row['turnId'] == 'history' ||
      row['turnError'] == true ||
      str(row['turnError']).isNotEmpty ||
      row['requestId'] != null ||
      row['interaction'] != null ||
      str(row['processAlert']).isNotEmpty ||
      str(row['alert']).isNotEmpty ||
      ![
        null,
        '',
        'completed',
        'success',
        'succeeded',
      ].contains(row['status']) ||
      row['turnStatus'] != null && row['turnStatus'] != 'completed' ||
      row['turnCompletionKnown'] == false ||
      ['attachments', 'changes', 'activityFiles', 'requests'].any(
        (k) =>
            row[k] != null && (row[k] is! List || (row[k] as List).isNotEmpty),
      ) ||
      row['fileSummary'] != null) {
    return _Category.separate;
  }
  if (row['role'] == 'reasoning') return _Category.pause;
  if (row['role'] != 'activity') return _Category.separate;
  if (['reasoning', 'sleep'].contains(row['kind'])) return _Category.pause;
  if (row['kind'] == 'webSearch' ||
      ['web-read', 'web-search'].contains(row['activityType'])) {
    return _Category.lookup;
  }
  if (row['kind'] != 'commandExecution') return _Category.separate;
  final actions = row['commandActions'];
  if (actions is List &&
      actions.isNotEmpty &&
      actions.every(
        (a) =>
            a is Json &&
            ['read', 'search', 'listFiles', 'list_files'].contains(a['type']),
      )) {
    return _Category.lookup;
  }
  return _Category.command;
}

class ProcessGroup {
  ProcessGroup._(this._kind, Json row) : items = [row];
  final _Category _kind;
  final List<Json> items;
  String get identity => jsonEncode([
    items.first['turnId'],
    for (final r in items) [r['key'], r['version']],
  ]);
  String get title {
    if (_kind == _Category.command) return '${items.length} 条命令';
    if (_kind == _Category.pause) {
      final sleep = items.where((r) => r['kind'] == 'sleep').length;
      final title = sleep == 0
          ? '思考摘要'
          : sleep == items.length
          ? '等待'
          : '思考与等待';
      return '$title · ${items.length} 条';
    }
    final counts = <String, int>{};
    void add(String action) =>
        counts.update(action, (n) => n + 1, ifAbsent: () => 1);
    for (final r in items) {
      if (r['activityType'] == 'web-read') {
        add('查看网页');
      } else if (r['kind'] == 'webSearch' ||
          r['activityType'] == 'web-search') {
        add('搜索');
      } else {
        for (final action in rows(r['commandActions'])) {
          add(switch (action['type']) {
            'read' => '读取文件',
            'search' => '搜索',
            _ => '浏览目录',
          });
        }
      }
    }
    return counts.entries.map((e) => '${e.key} ${e.value} 次').join('，');
  }
}

List<ProcessGroup> groupSteps(List<Json> items) {
  final groups = <ProcessGroup>[];
  for (final row in items) {
    if (pureAgentNotice(row)) continue;
    final category = _category(row);
    final prior = groups.lastOrNull;
    if (prior != null &&
        category != _Category.separate &&
        prior._kind == category &&
        prior.items.first['turnId'] == row['turnId']) {
      prior.items.add(row);
    } else {
      groups.add(ProcessGroup._(category, row));
    }
  }
  return groups;
}
