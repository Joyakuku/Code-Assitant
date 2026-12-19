import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/offline_process.dart';
import 'side_fixture.dart';
import 'archive_fixture.dart';

class ArchivedSideResumeFixture extends SideResumeFixture
    implements ArchivePort {
  final archive = ArchiveFixture();
  Completer<void>? ownerCheck;
  @override
  Future<String?> read(String name) async {
    if (name.startsWith('offline-owner:')) await ownerCheck?.future;
    return super.read(name);
  }

  @override
  Future<Object?> archiveRequest(Json request) =>
      archive.archiveRequest(request);
}

class SideResumeFixture extends SideFixture {
  final streams = <StreamController<void>>[];
  final specs = <Json>[];
  bool advertised = true, interrupted = false;
  int reads = 0, older = 0, extra = 0;
  Completer<void>? slow, authGate;
  int? authStatus;
  bool missingIdentity = false;
  bool mixed = false;
  Completer<void>? processWait, bodyWait;
  int processes = 0, bodiesRead = 0;
  static const progress = '进度正文开头，已经补齐的长进度说明。';
  final processKey = 'process-${'e' * 24}';
  List<Json> get steps => [
    {
      'role': 'activity',
      'kind': 'commandExecution',
      'text': 'PRIVATE_COMMAND',
      'key': 'command',
      'order': 0,
      'version': version,
      'turnId': turn,
    },
    {
      'role': 'assistant',
      'kind': 'agentMessage',
      'phase': 'commentary',
      'text': '进度正文开头',
      'truncated': true,
      'key': 'progress',
      'order': 1,
      'version': version,
      'turnId': turn,
    },
  ];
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
      if (authStatus case final status?) {
        await authGate?.future;
        throw GatewayHttpFailure(status);
      }
      if (missingIdentity) result.remove('sessionSync');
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
      if (mixed && q['mode'] == 'process') {
        processes++;
        await processWait?.future;
        return {'rows': steps};
      }
      if (mixed && q['mode'] == 'body') {
        bodiesRead++;
        await bodyWait?.future;
        return {
          'key': 'progress',
          'version': version,
          'offset': 0,
          'bodyLength': progress.runes.length,
          'text': progress,
        };
      }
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
        result['rows'] = [
          ...page(100, 140 + extra),
          if (mixed)
            {
              'key': processKey,
              'role': 'activity',
              'kind': 'processPage',
              'processCursor': processKey,
              'turnId': turn,
              'turnStatus': 'inProgress',
              'processCount': steps.length,
              'version': processFingerprint(steps),
            },
        ];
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
