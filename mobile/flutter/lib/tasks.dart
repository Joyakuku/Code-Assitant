import 'gateway.dart';
import 'transport.dart';
import 'workbench.dart';

extension TaskAccess on Snapshot {
  bool get canReadTasks =>
      meta['attachedParent'] == null &&
      meta['temporary'] != true &&
      (!deep || caps['tasks'] == true);
  String get taskLabel => deep ? '后台任务' : '子智能体';
}

String _status(Object? value) =>
    const {
      'running': '运行中',
      'stopping': '正在停止',
      'completed': '已完成',
      'resultPending': '等待交付结果',
      'failed': '失败',
      'cancelled': '已取消',
      'interrupted': '已中断',
      'killed': '已停止',
      'idle': '空闲',
    }[value] ??
    '状态未知';

void _require(bool ok) {
  if (!ok) throw StateError('任务记录已变化，请返回刷新');
}

List<Json> _records(Object? raw, [int? max]) {
  _require(
    raw is List &&
        (max == null || raw.length <= max) &&
        raw.every((row) => row is Json),
  );
  return (raw as List).cast<Json>();
}

String _first(Iterable<dynamic> values) =>
    values.whereType<String>().where((s) => s.trim().isNotEmpty).firstOrNull ??
    '';

class TaskRow {
  TaskRow(this.data, this.depth, this.deep);
  final Json data;
  final int depth;
  final bool deep;
  String get id => data['id'];
  bool get stoppable =>
      deep &&
      data['cancellable'] == true &&
      data['status'] == 'running' &&
      (id.startsWith('job:') && id.length > 4 ||
          id.startsWith('child:') &&
              id.length > 6 &&
              data['kind'] == 'subagent');
  bool sameRecord(TaskRow other) =>
      deep == other.deep &&
      id == other.id &&
      depth == other.depth &&
      data['parentId'] == other.data['parentId'] &&
      data['kind'] == other.data['kind'] &&
      data['role'] == other.data['role'] &&
      data['path'] == other.data['path'] &&
      data['archived'] == other.data['archived'] &&
      title == other.title;

  bool sameTask(TaskRow other) =>
      stoppable &&
      other.stoppable &&
      id == other.id &&
      title == other.title &&
      data['kind'] == other.data['kind'] &&
      data['parentId'] == other.data['parentId'];
  bool get expandable =>
      deep ? data['expandable'] == true || data['kind'] == 'swarm' : depth < 32;
  String get title =>
      _first([if (!deep) data['nickname'], data['title'], deep ? id : '未命名任务']);
  String get subtitle => [
    if (deep) ...[
      _status(data['status']),
      str(data['subtitle']),
    ] else ...[
      if (data['title'] != title) str(data['title']),
      data['archived'] == true ? '已归档' : '已保存',
    ],
  ].where((s) => s.isNotEmpty).join(' · ');
}

class TaskList {
  TaskList(Snapshot s, Json data) {
    final deep = s.deep, root = s.chat.id;
    final records = _records(
      data[deep ? 'tasks' : 'agents'],
      deep ? 4096 : 128,
    );
    final children = <String, List<Json>>{};
    final seen = <String>{};
    for (final row in records) {
      final id = str(row['id']);
      _require(
        id.isNotEmpty &&
            id.trim() == id &&
            id.length <= 512 &&
            !RegExp(r'[\x00-\x1f\x7f]').hasMatch(id) &&
            seen.add(deep ? id : id.toLowerCase()),
      );
      if (deep) {
        items.add(TaskRow(Json.unmodifiable(row), 0, true));
      } else {
        final parent = str(row['parentId']);
        _require(
          RegExp(
                r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$',
                caseSensitive: false,
              ).hasMatch(id) &&
              root.toLowerCase() != id.toLowerCase() &&
              parent.isNotEmpty &&
              parent != id,
        );
        (children[parent] ??= []).add(row);
      }
    }
    // Consume only the subtree rooted at this conversation. Any disconnected
    // component, including a cycle, invalidates the entire directory.
    void visit(String parent, int depth) {
      for (final row in children.remove(parent) ?? const <Json>[]) {
        items.add(TaskRow(Json.unmodifiable(row), depth, false));
        visit(row['id'], depth + 1);
      }
    }

    if (!deep) visit(root, 0);
    _require(items.length == records.length);
    note = deep
        ? '上次读取的任务状态'
        : data['limited'] == true
        ? '已保存记录 · 仅显示前 128 项'
        : '已保存记录 · 非实时状态';
  }
  final items = <TaskRow>[];
  late final String note;
}

typedef TaskBlock = ({String label, String body, bool output});

class TaskDetail {
  final blocks = <TaskBlock>[];
  late final String note;
  void add(String label, String body, {bool output = false}) {
    for (int i = 0; i < body.length;) {
      var end = (i + 8192).clamp(0, body.length);
      if (end < body.length && (body.codeUnitAt(end - 1) & 0xfc00) == 0xd800) {
        end--;
      }
      blocks.add((
        label: i == 0 ? label : '$label · 续',
        body: body.substring(i, end),
        output: output,
      ));
      i = end;
    }
  }

  TaskDetail(TaskRow row, Json data) {
    if (row.deep) {
      final task = obj(data['task']), detail = obj(data['detail']);
      _require(
        task['id'] == row.id &&
            data['detail'] is Json &&
            (row.data['kind'] == null || row.data['kind'] == task['kind']) &&
            (!task.containsKey('title') || row.title == task['title']),
      );
      note =
          '读取时 · ${_status(task['status'])}${detail['truncated'] == true ? ' · 仅最新部分' : ''}';
      add('任务详情', str(detail['text']), output: task['kind'] == 'background');
      for (final entry in _records(detail['entries'] ?? const [])) {
        add(
          _first([entry['agent'], entry['sender'], entry['role'], '任务记录']),
          _first([entry['text'], entry['message'], entry['content']]),
        );
      }
      if (blocks.isEmpty) note += ' · 暂无详情';
      return;
    }
    _require(data['saved'] == true && data['id'] == row.id);
    final turns = _records(data['turns']);
    final status = turns.lastOrNull?['status'];
    note =
        '最近记录 · ${status == 'inProgress' ? '当时正在运行，未实时确认' : _status(status)}${data['historyComplete'] == true ? '' : ' · 仅最近 10 轮'}';
    for (final turn in turns) {
      for (final m in _records(turn['messages'])) {
        final role = m['role'];
        add(
          switch (role) {
            'user' => '任务输入',
            'assistant' => '回复',
            _ => _first([m['name'], m['kind'], '工具记录']),
          },
          _first([
            if (role != 'user' && role != 'assistant') m['output'],
            m['text'],
          ]),
          output: role != 'user' && role != 'assistant',
        );
      }
    }
    if (blocks.isEmpty) note += ' · 尚无正文';
    add(
      '任务信息',
      [
        str(row.data['role']),
        str(row.data['path']),
        row.id,
      ].where((s) => s.isNotEmpty).join(' · '),
    );
  }
}

class TaskReader {
  TaskReader(this.w) : snapshot = w.view!, ticket = w.generation;
  final Workbench w;
  final Snapshot snapshot;
  final int ticket;
  bool get current =>
      w.connected &&
      !w.suspended &&
      !w.pickerPaused &&
      w.generation == ticket &&
      w.view?.binding == snapshot.binding &&
      w.view?.canReadTasks == true;
  String get path => snapshot.chat.route(snapshot.deep ? 'tasks' : 'subagents');
  Future<TaskList> list() async {
    _require(current && snapshot.canReadTasks);
    final fresh = await w.verifyTarget(snapshot, ticket, writable: false);
    _require(current && fresh.canReadTasks);
    final result = await w.io.request(path);
    _require(current);
    return TaskList(snapshot, result);
  }

  Future<TaskDetail> detail(TaskRow row) async {
    final directory = await list();
    final member = directory.items
        .where((e) => e.expandable && e.sameRecord(row))
        .firstOrNull;
    if (member == null || !current) throw StateError('此任务已不在原会话中');
    final data = await w.io.request('$path&id=${encode(member.id)}');
    _require(current);
    return TaskDetail(member, data);
  }
}
