import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class FoldingFixture extends Fixture {
  FoldingFixture() {
    populate();
  }
  int processReads = 0;
  Json summary = {};
  bool bad = false;
  Completer<void>? processGate;
  String public = '正在核对缓存的写入顺序';
  void populate({
    bool running = false,
    bool pure = false,
    String warning = '',
    String stamp = '1',
  }) {
    active = running;
    messages.clear();
    messages.addAll([
      {
        'role': 'user',
        'originalQuestion': true,
        'key': 'question',
        'text': '检查项目切换时列表闪烁的问题。',
      },
      {
        'role': 'activity',
        'kind': 'processPage',
        'key': 'process-abc',
        'processCursor': 'process-abc',
        'processCount': pure ? 1 : 3,
        'reasoningCount': 1,
        if (warning.isNotEmpty) 'processAlert': warning,
        'title': '检查了请求顺序',
      },
      if (!running)
        {
          'role': 'assistant',
          'phase': 'final_answer',
          'key': 'final',
          'text': '已修复旧请求覆盖列表的问题，并补充了回归测试。',
        },
    ]);
    for (final r in messages) {
      r.addAll({
        'version': stamp * 24,
        'turnId': 't',
        'turnStatus': running ? 'inProgress' : 'completed',
        'turnStartedAt': 100000,
        if (!running) 'turnCompletedAt': 178000,
      });
    }
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    if (path.contains('mode=process')) {
      processReads++;
      calls.add(path);
      final result = <String, dynamic>{
        'rows': [
          {
            'role': 'activity',
            'kind': 'reasoning',
            'title': '思考摘要',
            'key': 'reason',
            'turnId': 't',
            'text': '检查请求序号是否递增',
            ...summary,
          },
          if (messages[1]['processCount'] != 1) ...[
            {
              'role': 'activity',
              'kind': 'commandExecution',
              'key': 'cmd',
              if (messages[1]['processAlert'] == 'failed') 'status': 'failed',
              'turnId': 't',
              'title': '运行测试',
              'activityInputLength': 12,
              'activityOutputOffset': 14,
              'text': 'flutter test\n\n全部通过',
            },
            {
              'role': 'assistant',
              'phase': 'commentary',
              'key': 'comment',
              'turnId': bad ? 'other' : 't',
              'text': public,
            },
          ],
        ],
      };
      final gate = processGate;
      processGate = null;
      await gate?.future;
      return result;
    }
    return super.request(path, body);
  }
}
