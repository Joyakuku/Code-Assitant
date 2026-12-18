import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class WindowFixture extends Fixture {
  final batches = <Json>[];
  Completer<void>? barrier;
  bool duplicate = false, foreign = false;
  Json metadata = {}, older = {}, directory = {};
  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    if (path == '/api/activity') {
      batches.add(body!);
      await barrier?.future;
      final items = rows(data['sessions']);
      for (final item in items) {
        if (item['id'] == first) item['status'] = 'active';
        if (item['id'] == second) item['awaitingResponse'] = true;
      }
      if (duplicate) items.add(items.first);
      if (foreign) items.first['host'] = 'other';
      data['sessions'] = items;
    }
    if (path.startsWith('/api/sessions?')) {
      for (final item in rows(data['sessions'])) {
        if (item['id'] == second) {
          directory.forEach((key, value) => item[key] = value);
        }
      }
    }
    if (path.contains(second) && path.contains('mode=process')) {
      data['rows'] = [
        {
          'key': 'step',
          'version': version,
          'role': 'activity',
          'kind': 'commandExecution',
          'title': '运行测试',
          'text': 'flutter test',
          'truncated': true,
          'activityInputLength': 12,
          'activityOutputOffset': 14,
        },
      ];
    }
    if (path.contains(second) && path.contains('mode=body')) {
      final start = int.parse(Uri.parse(path).queryParameters['offset']!);
      const firstPart = 'flutter test\n', secondPart = '\n通过 🌙';
      return {
        'key': 'step',
        'version': version,
        'offset': start,
        'bodyLength': firstPart.runes.length + secondPart.runes.length,
        'text': start == 0 ? firstPart : secondPart,
        'next': start == 0 ? firstPart.runes.length : null,
        'activityInputLength': 12,
        'activityOutputOffset': 14,
      };
    }
    if (path.contains('mode=older')) data.addAll(older);
    if (path.contains('mode=recent') && path.contains(second)) {
      metadata.forEach(
        (key, value) => obj(data['meta'] ?? data['session'])[key] = value,
      );
      data['rows'] = [
        {'key': 'a', 'role': 'user', 'text': '草稿应该什么时候保存？'},
        {'key': 'process-abc', 'role': 'process', 'title': '检查了草稿存储逻辑'},
        {
          'key': 'b',
          'role': 'assistant',
          'text':
              '建议在输入时**自动保存**，切换对话前再确认一次。\n\n每份草稿按电脑、账号和会话分别存储。重新打开对话时，先核对身份，再恢复草稿。',
        },
      ];
    }
    return data;
  }
}
