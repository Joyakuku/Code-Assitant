import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'side_fixture.dart';

class SideResumeFixture extends SideFixture {
  final streams = <StreamController<void>>[];
  final specs = <Json>[];
  bool advertised = true, interrupted = false;
  int reads = 0, older = 0, extra = 0;
  Completer<void>? slow;
  String title = '核对列表刷新';
  String rowVersion = 'initial';
  List<Json> page(int first, int last) => [
    for (var i = first; i < last; i++)
      {
        'role': 'user',
        'key': 'line-$i',
        'version': rowVersion,
        'text': '第 $i 条 · 检查会话恢复和阅读位置',
      },
  ];
  @override
  Stream<void> updates(List<Json> topics) {
    if (topics.length != 1 || topics.single['kind'] != 'side-directory') {
      return super.updates(topics);
    }
    specs.add(topics.single);
    final feed = StreamController<void>.broadcast();
    streams.add(feed);
    return feed.stream;
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    final result = await super.request(path, body);
    if (body != null) return result;
    if (path == '/api/auth') {
      result['updateTopics'] = [
        'list',
        'session',
        if (advertised) 'side-directory',
      ];
    }
    if (uri.path.endsWith('/side-chat') && q['view'] == 'native') {
      reads++;
      if (interrupted) throw TimeoutException('test');
      for (final row in rows(result['chats'])) {
        if (row['id'] == SideFixture.saved) row['title'] = title;
      }
      final wait = slow;
      slow = null;
      await wait?.future;
    }
    if (uri.path.endsWith('/sync') &&
        children.containsKey(uri.pathSegments[2])) {
      if (q['mode'] == 'older') {
        older++;
        final cursor = int.parse(q['before']!.split('-').last);
        final start = (cursor - 25).clamp(0, cursor);
        return {
          'rows': page(start, cursor),
          'before': start == 0 ? '' : 'line-$start',
        };
      }
      if (result.containsKey('meta')) {
        result['rows'] = page(100, 140 + extra);
        result['before'] = 'line-100';
      }
    }
    return result;
  }

  Future<void> shutdown() async {
    for (final feed in streams) {
      await feed.close();
    }
    await events.close();
  }
}
