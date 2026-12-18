import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class TurnFixture extends Fixture {
  TurnFixture() {
    messages.clear();
    messages.addAll([
      {
        'role': 'user',
        'originalQuestion': true,
        'key': 'user',
        'text': '修复切换项目后旧请求覆盖列表的问题，并加上回归测试。',
      },
      {
        'role': 'assistant',
        'key': 'plan',
        'kind': 'plan',
        'text': '- [x] 核对刷新顺序\n- [x] 过滤过期响应\n- [x] 增加回归测试',
      },
      event,
      {
        'role': 'assistant',
        'key': 'answer',
        'phase': 'final_answer',
        'text': '已为每次刷新分配序号。较晚返回的旧请求会被忽略，测试覆盖了两次请求先后顺序相反的情况。',
      },
    ]);
    for (final row in messages) {
      row.addAll({
        'turnId': 't',
        'turnStatus': 'completed',
        'version': version,
      });
    }
  }
  final event = <String, dynamic>{
    'key': '${'e' * 24}-0',
    'kind': 'fileChanges',
    'role': 'fileChanges',
    'text': '',
    'fileSummary': {
      'basis': 'recorded',
      'count': 2,
      'added': 5,
      'removed': 1,
      'files': [
        {'path': 'lib/projects.dart', 'added': 3, 'removed': 1},
        {'path': 'test/projects_test.dart', 'added': 2, 'removed': 0},
      ],
    },
  };
  final patches = [
    [
      '@@ -15,3 +15,5 @@\n Future<void> refresh() async {\n-  projects = await load();\n+  final id = ++revision;\n+  final next = await lo',
      'ad();\n+  if (id == revision) projects = next;\n }\n',
    ],
    [
      "@@ -8,0 +9,2 @@\n+  await completeOlderRequest();\n+  expect(projects, latest);\n",
    ],
  ];
  void Function()? afterRead;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final q = Uri.parse(path).queryParameters;
    if (q['fileIndex'] == null) return super.request(path, body);
    calls.add(path);
    final index = int.parse(q['fileIndex']!), offset = int.parse(q['offset']!);
    final parts = patches[index];
    final text = offset == 0 ? parts.first : parts.last;
    afterRead?.call();
    return {
      'key': event['key'],
      'version': version,
      'offset': offset,
      'fileIndex': index,
      'available': true,
      'text': text,
      'next': offset == 0 && parts.length > 1 ? text.runes.length : null,
    };
  }
}
