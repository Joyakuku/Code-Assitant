import 'dart:async';
import 'package:code_assistant/offline_process.dart';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class FlowFixture extends Fixture {
  static const comments = [
    '我先检查会话切换时的请求顺序，再看列表是在哪里更新的。',
    '找到了原因。上一个项目的请求返回得更晚，覆盖了当前列表。',
    '已加上会话校验。现在模拟两次请求逆序返回，检查修复效果。',
  ];
  String phase = 'thinking';
  List<Json> steps = [];
  int pages = 0;
  bool corrupt = false;
  bool withholdApproval = false;
  Completer<void>? processGate;
  void stage({
    int count = 28,
    bool done = false,
    bool failure = false,
    String? ending,
  }) {
    active = !done && ending == null;
    final status = ending ?? (done ? 'completed' : 'inProgress');
    final base = <String, dynamic>{
      'turnId': 't',
      'turnStatus': status,
      'turnStartedAt': 100000,
      if (done) 'turnCompletedAt': 183000,
    };
    steps = [];
    void add(Json r) {
      final i = steps.length;
      final key = '${'a' * 24}-$i';
      steps.add({
        ...base,
        'order': i,
        'key': key,
        'detailCursor': key,
        'version': i.toRadixString(16).padLeft(24, '0'),
        ...r,
      });
    }

    void comment(int index) => add({
      'role': 'assistant',
      'phase': 'commentary',
      'text': comments[index],
    });
    comment(0);
    for (int i = 0; i < count; i++) {
      if (i == 9) comment(1);
      final command = i < 6
          ? 'cat lib/session_$i.dart'
          : i < 9
          ? 'rg refresh lib'
          : 'flutter test test/session_$i.dart';
      add({
        'role': 'activity',
        'kind': 'commandExecution',
        'title': i < 6
            ? '查看会话代码'
            : i < 9
            ? '查找刷新入口'
            : '运行回归测试',
        'status': failure && i == 11 ? 'failed' : 'completed',
        if (i < 9)
          'commandActions': [
            {'type': i < 6 ? 'read' : 'search'},
          ],
        'activityInputLength': command.length,
        'activityOutputOffset': command.length + 2,
        'text': '$command\n\n${i == 11 && failure ? "旧请求覆盖了当前列表" : "检查完成"}',
      });
    }
    if (count >= 25) comment(2);
    final key = 'process-${'c' * 24}';
    messages
      ..clear()
      ..addAll([
        {
          ...base,
          'key': 'question',
          'role': 'user',
          'originalQuestion': true,
          'version': version,
          'text': '帮我修复切换项目后列表闪烁的问题。',
        },
        if (count > 0)
          {
            ...base,
            'key': key,
            'kind': 'processPage',
            'role': 'activity',
            'processCount': steps.length,
            'title': '执行过程',
            'processCursor': key,
            'version': processFingerprint(steps),
            if (failure) 'processAlert': 'failed',
          },
        if (done) ...[
          {
            ...base,
            'key': 'answer1',
            'version': version,
            'role': 'assistant',
            'phase': 'final_answer',
            'text': '已修复切换项目时的列表闪烁。现在只接受当前会话的响应，上一条请求即使晚到，也不会覆盖新列表。',
          },
          {
            ...base,
            'key': 'answer2',
            'version': version,
            'role': 'assistant',
            'phase': 'final_answer',
            'text': '新增了逆序返回和快速切换两项回归测试，均已通过。',
          },
        ],
      ]);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final q = Uri.parse(path).queryParameters;
    if (q['mode'] == 'process') {
      pages++;
      calls.add(path);
      final before = q['before'], after = q['after'];
      int locate(String key) => steps.indexWhere((e) => e['key'] == key);
      final backwards = before != null || after == null && active;
      int start = after == null ? 0 : locate(after) + 1,
          end = before == null ? steps.length : locate(before);
      if (backwards) {
        start = (end - 20).clamp(0, end);
      } else {
        end = (start + 20).clamp(start, end);
      }
      final page = steps.sublist(start, end);
      if (corrupt) page[0] = {...page[0], 'version': '9' * 24};
      final gate = processGate;
      processGate = null;
      await gate?.future;
      return {
        'rows': page,
        if (start > 0) ...{'previous': page.first['key'], 'hasEarlier': true},
        if (end < steps.length) ...{'next': page.last['key'], 'hasMore': true},
      };
    }
    final wire = await super.request(path, body);
    if (q['mode'] == 'recent' && active && wire['meta'] != null) {
      if (withholdApproval) obj(wire['meta'])['approvalVersions'] = [];
      obj(wire['meta'])['liveActivity'] = {'turnId': 't', 'phase': phase};
    }
    return wire;
  }
}
