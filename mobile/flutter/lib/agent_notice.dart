import 'transport.dart';

class AgentNotice {
  const AgentNotice(this.id, this.name, this.version, this.state);
  final String id, name, version, state;
  bool get failed => state == 'errored';
}

const _titles = {
  'started': '已启动子智能体',
  'interacted': '与子智能体协作',
  'completed': '子智能体已完成',
  'interrupted': '子智能体已停止',
  'errored': '子智能体执行失败',
};

String agentNoticeLabel(List<AgentNotice> events) {
  final counts = <String, int>{};
  for (final event in events) {
    counts.update(event.state, (n) => n + 1, ifAbsent: () => 1);
  }
  if (events.length == 1) return _titles[events.single.state] ?? '子智能体状态更新';
  final n = events.length;
  if (counts.length == 1) {
    return switch (counts.keys.single) {
      'started' => '已启动 $n 个子智能体',
      'interacted' => '与 $n 个子智能体协作',
      'interrupted' => '$n 个子智能体已停止',
      'completed' => '$n 个子智能体已完成',
      'errored' => '$n 个子智能体失败',
      _ => '$n 个子智能体有更新',
    };
  }
  if (counts.length == 2 &&
      counts.containsKey('completed') &&
      counts.containsKey('errored')) {
    return "${counts['completed']} 个完成，${counts['errored']} 个失败";
  }
  final failed = counts['errored'] ?? 0;
  return failed == 0 ? '$n 个子智能体有更新' : '$n 个子智能体有更新，$failed 个失败';
}

final _childId = RegExp(
  r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$',
  caseSensitive: false,
);
const _completionStatuses = [null, '', 'completed', 'success', 'succeeded'];
final _unsafeName = RegExp(r'[\x00-\x1f\x7f]');

typedef _Signal = ({String id, String name, String state});

// A collaboration call can be complete while every receiver is still running.
List<_Signal> _signals(Json row) {
  if (row['role'] != 'activity' || row['agentEvent'] is! Json) return const [];
  final event = row['agentEvent'] as Json, agents = event['agents'];
  final kind = row['kind'], action = event['event'];
  final observed = kind == 'collabAgentToolCall' && action == 'observed';
  if (agents is! List ||
      agents.isEmpty ||
      agents.length > 128 ||
      !observed &&
          (kind != 'subAgentActivity' ||
              agents.length != 1 ||
              !_titles.containsKey(action) ||
              action == 'errored')) {
    return const [];
  }
  if (!observed &&
      (!_consistent(action, row['status']) ||
          !_consistent(action, event['status']))) {
    return const [];
  }
  final result = <_Signal>[];
  final seen = <String>{};
  for (final agent in agents) {
    if (agent is! Json) return const [];
    final id = str(agent['id']), name = str(agent['name']).trim();
    if (!observed && !_consistent(action, agent['status'])) {
      return const [];
    }
    if (!_childId.hasMatch(id) ||
        !seen.add(id.toLowerCase()) ||
        name.isEmpty ||
        name.length > 512 ||
        _unsafeName.hasMatch(name)) {
      return const [];
    }
    final label = name.split('/').where((s) => s.trim().isNotEmpty).lastOrNull;
    result.add((
      id: id,
      name: label?.trim() ?? '子智能体',
      state: observed ? str(agent['status']) : str(action),
    ));
  }
  return result;
}

// The gateway assigns detailCursor == key to every non-process row,
// including the empty subAgentActivity emitted by normalize_item. A foreign
// cursor, real payload, conflicting state or alert must remain inspectable.
bool _consistent(Object? action, Object? status) =>
    _completionStatuses.contains(status) ||
    action == 'started' &&
        const [
          'running',
          'pendingInit',
          'started',
          'inProgress',
        ].contains(status) ||
    action == 'interrupted' &&
        const ['interrupted', 'shutdown', 'stopped'].contains(status);

bool _emptyActivity(Json row, Object? action) {
  if (row['kind'] != 'subAgentActivity' ||
      row['role'] != 'activity' ||
      row['truncated'] == true ||
      !const [null, ''].contains(row['text']) ||
      (str(row['title']).isNotEmpty && row['title'] != _titles[action]) ||
      row['hasDetail'] == true ||
      (str(row['id']).isNotEmpty && row['id'] != row['key']) ||
      !const [null, '', 'agent'].contains(row['activityType']) ||
      !_consistent(action, row['status']) ||
      !const [null, false, ''].contains(row['turnError']) ||
      str(row['key']).isEmpty ||
      str(row['version']).isEmpty ||
      row['detailCursor'] != null && row['detailCursor'] != row['key']) {
    return false;
  }
  for (final field in const [
    'error',
    'alert',
    'processAlert',
    'interaction',
    'requestId',
    'requests',
    'toolName',
    'commandActions',
    'input',
    'output',
    'textRef',
    'activityInputLength',
    'activityOutputOffset',
    'processCursor',
    'steps',
    'attachments',
    'fileSummary',
    'activityFiles',
    'changes',
  ]) {
    final value = row[field];
    if (value != null &&
        value != '' &&
        value != false &&
        !(value is List && value.isEmpty)) {
      return false;
    }
  }
  return true;
}

// Decide once on the original event, before reducing an encrypted copy.
// Do not use a display title or an incoming local marker as live evidence.
bool pureAgentNotice(Json row) {
  if (row['kind'] != 'subAgentActivity' || str(row['turnId']).isEmpty) {
    return false;
  }
  final state = _signals(row).singleOrNull?.state;
  return state != null && _emptyActivity(row, state);
}

// The original encrypted format retained only a completion flag. It cannot
// establish a different action, or grant any live behavior.
bool? savedNoticeFlag(Json row) {
  if (row['agentNotice'] is bool) return row['agentNotice'] as bool;
  if (row['completionNotice'] is bool) return row['completionNotice'] as bool;
  return null;
}

bool savedAgentNotice(Json row) {
  if (row.containsKey('agentEvent')) return pureAgentNotice(row);
  if (row['kind'] != 'subAgentActivity') return false;
  final action = _titles.keys
      .where((k) => _titles[k] == row['title'])
      .firstOrNull;
  if (action == 'errored' || !_emptyActivity(row, action)) return false;
  final flag = savedNoticeFlag(row);
  if (flag != null) return flag;
  // Older step records retained status while top-level records dropped it.
  // Keep ambiguous records visible, even if their title looks familiar.
  return action != null &&
      row['status'] == 'completed' &&
      row['text'] == '' &&
      RegExp(r'^[0-9a-f]{24}-[0-9]+$').hasMatch(str(row['key'])) &&
      RegExp(r'^[0-9a-f]{24}$').hasMatch(str(row['version']));
}

bool savedAgentRowHidden(Json row) {
  if (row['kind'] != 'processPage') return savedAgentNotice(row);
  final steps = row['steps'];
  return row['role'] == 'activity' &&
      row['truncated'] != true &&
      !row.containsKey('attachments') &&
      !row.containsKey('processAlert') &&
      !row.containsKey('error') &&
      !row.containsKey('turnError') &&
      _completionStatuses.contains(row['status']) &&
      str(row['text']).isEmpty &&
      str(row['output']).isEmpty &&
      steps is List &&
      steps.isNotEmpty &&
      steps.every((step) => step is Json && savedAgentNotice(step));
}

List<Json> visibleAgentRows(List<Json> rows, {bool saved = false}) {
  final hide = saved ? savedAgentRowHidden : pureAgentNotice;
  final at = rows.indexWhere(hide);
  if (at < 0) return rows;
  return [...rows.take(at), ...rows.skip(at + 1).where((row) => !hide(row))];
}

// A foreground-only, bounded cursor over verified recent pages. Never feed
// merged history, UI rebuilds, persisted previews or system alert cursors here.
class AgentNoticeTracker {
  String _owner = '', _tail = '';
  Map<String, int> _previous = {};
  final _seen = <(String, String)>{};
  final _interactions = <(String, String, String)>{};
  // An open generation points at its start row. An empty value is terminal.
  final _tasks = <String, String>{};
  bool baseline = true;
  void reset() {
    _owner = _tail = '';
    _previous.clear();
    _seen.clear();
    _interactions.clear();
    _tasks.clear();
    baseline = true;
  }

  List<AgentNotice> accept(
    String owner,
    String root,
    List<Json> rows, {
    bool silent = false,
  }) {
    if (owner.isEmpty || root.isEmpty || rows.isEmpty || rows.length > 256) {
      reset();
      return const [];
    }
    final positions = <String, int>{};
    var ordered = true, prior = -1;
    for (final (i, row) in rows.indexed) {
      final key = str(row['key']);
      if (key.isEmpty || positions.containsKey(key)) {
        reset();
        return const [];
      }
      positions[key] = i;
      final index = _previous[key];
      if (index != null) {
        if (index <= prior) ordered = false;
        prior = index;
      }
    }
    final boundary = positions[_tail] ?? -1;
    if (_owner != owner || boundary < 0 || !ordered) reset();
    baseline = silent || _owner.isEmpty;
    final notices = <AgentNotice>[];
    final sent = <(String, String)>{};
    for (final (i, row) in rows.indexed) {
      if (row['agentEvent'] == null) continue;
      final key = str(row['key']), version = str(row['version']);
      if (version.isEmpty ||
          str(row['turnId']).isEmpty ||
          row['turnId'] == 'history' ||
          !_seen.add((key, version))) {
        continue;
      }
      if (_seen.length > 512) _seen.remove(_seen.first);
      final updated = _previous.containsKey(key);
      // A carried prefix or newly loaded older record cannot begin a run.
      if (_owner.isNotEmpty && i <= boundary && !updated) continue;
      for (final signal in _signals(row)) {
        final id = signal.id.toLowerCase();
        if (id == root.toLowerCase()) continue;
        final state = signal.state, start = _tasks[id];
        if (start != null && (positions[start] ?? -1) > i) continue;
        // A tool can observe a running receiver repeatedly. Only a dedicated
        // start or an explicit spawn establishes an announcement.
        String? announce;
        // Existing gateways can group the explicit collaboration marker
        // inside process pages. The successful send itself is also evidence,
        // but a wait or an outer tool status alone is never enough.
        final sentInput =
            state == 'running' &&
            row['kind'] == 'collabAgentToolCall' &&
            const ['sendInput', 'send_input'].contains(row['toolName']) &&
            const [
              'completed',
              'success',
              'succeeded',
            ].contains(row['status']) &&
            const [null, false, ''].contains(row['turnError']) &&
            row['turnStatus'] != 'failed' &&
            start != '';
        if (sentInput || state == 'interacted') {
          final turn = str(row['turnId']);
          if (_interactions.add((turn, key, id)) && sent.add((turn, id))) {
            announce = 'interacted';
          }
          if (_interactions.length > 512) {
            _interactions.remove(_interactions.first);
          }
        } else if (state == 'started' ||
            state == 'running' ||
            state == 'pendingInit') {
          if (updated && start != null) continue;
          final spawn =
              state == 'started' ||
              const ['spawnAgent', 'spawn_agent'].contains(row['toolName']);
          if (spawn && (start == null || start.isEmpty)) announce = 'started';
          if (start == null || start.isEmpty || spawn) _tasks[id] = key;
        } else if (const [
          'completed',
          'errored',
          'interrupted',
          'shutdown',
        ].contains(state)) {
          if (start != '') {
            announce = state == 'shutdown' ? 'interrupted' : state;
          }
          _tasks[id] = '';
        }
        if (announce != null && !baseline) {
          notices.add(AgentNotice(id, signal.name, '$key:$version', announce));
        }
        if (_tasks.length > 512) _tasks.remove(_tasks.keys.first);
      }
    }
    _owner = owner;
    _tail = positions.keys.last;
    _previous = positions;
    return notices;
  }
}
