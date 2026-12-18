import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class PickerFixture extends Fixture {
  final selections = <Json>[
    {
      'id': 'GPT-5',
      'name': 'GPT-5',
      'efforts': ['low', 'medium', 'high'],
    },
    for (int i = 1; i <= 15; i++)
      {
        'id': 'atlas-$i',
        'name': 'Atlas $i',
        'efforts': ['low', 'medium'],
        'defaultEffort': 'medium',
      },
    {'id': 'sample/reader', 'name': '文档阅读', 'efforts': <String>[]},
    {
      'id': 'sample/review',
      'name': '代码审查',
      'efforts': ['low', 'high', 'xhigh'],
    },
  ];
  String chosen = 'GPT-5', effort = 'high';
  bool fail = false, wrongReply = false, stale = false;
  final catalogReads = <Uri>[];
  String stamp = '1' * 24;
  Completer<void>? barrier;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final value = await super.request(path, body);
    final uri = Uri.parse(path);
    if (body != null && wrongReply) {
      return {
        ...value,
        'version': 'a' * 24,
        'status': 'accepted',
        'model': 'other',
      };
    }
    if (body != null && uri.path.endsWith('/model-choice')) {
      chosen = str(body['model']);
      effort = str(body['effort']);
    }
    if (uri.path.endsWith('/sync') && value['meta'] is Json) {
      value['meta']['model'] = chosen;
      value['meta']['effort'] = effort;
    }
    if (body == null &&
        (uri.path.endsWith('/model-choice') ||
            uri.queryParameters['section'] == 'models')) {
      catalogReads.add(uri);
      await barrier?.future;
      if (fail) throw TimeoutException('fixture');
      return {
        ...value,
        'model': chosen,
        'effort': effort,
        'fresh': !stale,
        'catalog': stamp,
        'models': selections.map((item) => {...item}).toList(),
      };
    }
    return value;
  }
}
