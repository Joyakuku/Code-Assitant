import 'dart:convert';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/gateway.dart';
import 'fixture.dart';
import 'side_fixture.dart';

Json conditional(
  Json data,
  String path, {
  bool changed = false,
  bool done = false,
}) {
  final list = <Json>[
    for (final (i, m) in rows(data['rows']).indexed)
      {
        ...m,
        'turnId': m['turnId'] ?? 'turn',
        'order': i,
        'turnStatus': done ? 'completed' : 'inProgress',
        'key': m['role'] == 'process'
            ? 'process-${'b' * 24}'
            : '${'a' * 24}-$i',
        'version': changed && i == 2 ? 'f' * 24 : 'c' * 24,
        if (changed && i == 2) 'text': '流式内容更新',
      },
  ];
  final known = Uri.parse(path).queryParametersAll['known'] ?? [];
  final unchanged = [
    for (final m in list)
      if (known.contains("${m['key']}:${m['version']}")) m['key'],
  ];
  return {
    ...data,
    'index': [
      for (final m in list)
        {...m}
          ..remove('text')
          ..remove('title'),
    ],
    'unchanged': unchanged,
    'rows': [
      for (final m in list)
        if (!unchanged.contains(m['key'])) m,
    ],
  };
}

class DeltaFixture extends Fixture {
  bool changed = false,
      done = false,
      asyncQuestions = false,
      skipped = false,
      failForget = false;
  String scope = 'e' * 24;
  int resets = 0;
  Json? overrideReceipt;
  void Function(Json)? alter;
  @override
  Future<void> forget(String host) async {
    resets++;
    if (failForget) throw StateError('failed');
    await save('cookie:$host', null);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    if (body != null && path.contains('reply-request')) {
      if (body['response']['action'] == 'skip') {
        skipped = true;
        version = '2' * 24;
      }
      return overrideReceipt ?? data;
    }
    if (!path.contains('mode=recent')) return data;
    final Json page = jsonDecode(
      jsonEncode(conditional(data, path, changed: changed, done: done)),
    );
    if (page['meta'] != null) page['meta']['access']['runtime'] = 'desktop';
    if (asyncQuestions) {
      final meta = obj(page['meta']);

      meta['requests'].add({
        'id': 'async',
        'method': asyncQuestionMethod,
        'supported': true,
        'params': {
          'questions': <Json>[
            {'id': 'a', 'question': '优先验证哪个模块？'},
            if (!skipped) {'id': 'b', 'question': '还需要补充什么？'},
          ],
        },
      });
      meta['approvalVersions'].add({
        'id': 'async',
        'version': version,
        'scope': scope,
      });
    }
    alter?.call(page);
    return page;
  }
}

class SideDeltaFixture extends SideFixture {
  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    return path.contains('mode=recent') && path.contains(SideFixture.saved)
        ? conditional(data, path)
        : data;
  }
}
