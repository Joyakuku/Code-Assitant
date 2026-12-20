import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';
import 'side_reply_fixture.dart';

class BodyFixture extends Fixture {
  String source = 'a' * 24;
  String? messageKey;
  String get key => messageKey ?? '${'c' * 24}-1';
  String preview = '第一段 🌙';
  List<String> chunks = ['第一段 🌙 和 é。', '\n\n第二段说明。', '\n\n已完整收到最后一段。'];
  String get full => chunks.join();
  int failures = 0, failedIndex = 1;
  Object failure = TimeoutException('synthetic timeout');
  Completer<void>? gate;
  int gateAt = 0;
  int recent = 0;
  final offsets = <int>[];
  void Function(Json, int)? alterPiece;
  void Function(Json)? alterRecent, alterRange;
  Json get answer => {
    'role': 'assistant',
    'turnId': 't',
    'turnStatus': 'completed',
    'kind': 'agentMessage',
    'key': key,
    'version': version,
    'detailCursor': key,
    'phase': 'final_answer',
    'text': preview,
    'truncated': true,
    'order': 1,
  };
  Json get questionRow => {
    'role': 'user',
    'key': '${'c' * 24}-0',
    'version': version,
    'turnId': 't',
    'turnStatus': 'completed',
    'originalQuestion': true,
    'order': 0,
    'text': '长回复丢了一段，怎么接着读？',
  };
  @override
  Future<Json> request(String path, [Json? body]) async {
    final q = Uri.parse(path).queryParameters;
    if (q['mode'] == 'body') {
      calls.add(path);
      final start = int.parse(q['offset']!);
      offsets.add(start);
      if (q['wide'] != '1' || q['key'] != key || q['version'] != version) {
        throw StateError('bad route');
      }
      int index = 0, at = 0;
      while (at < start) {
        at += chunks[index++].runes.length;
      }
      if (at != start) throw StateError('bad unicode offset');
      if (index == gateAt) await gate?.future;
      if (index == failedIndex && failures > 0) {
        failures--;
        throw failure;
      }
      final data = <String, dynamic>{
        'key': key,
        'version': version,
        'text': chunks[index],
        'offset': start,
        'next': index + 1 == chunks.length
            ? null
            : at + chunks[index].runes.length,
        'bodyLength': full.runes.length,
      };
      alterPiece?.call(data, index);
      return data;
    }
    final data = await super.request(path, body);
    if (q['mode'] == 'range' && path.contains(first) && alterRange != null) {
      if (q['start'] != key || q['end'] != key || q['limit'] != '1') {
        throw StateError('unexpected range');
      }
      data.addAll({
        'bodyWindow': 65536,
        'sourceVersion': source,
        'rows': [answer],
        'range': <String, dynamic>{'start': key, 'end': key, 'complete': true},
      });
      alterRange!(data);
    }
    if (q['mode'] == 'recent' && path.contains(first)) {
      recent++;
      data.addAll({
        'bodyWindow': 65536,
        'sourceVersion': source,
        'rows': [questionRow, answer],
      });
      alterRecent?.call(data);
    }
    return data;
  }
}

class SideBodyFixture extends SideReplyFixture {
  SideBodyFixture() {
    paged = true;
  }
  final offsets = <int>[];
  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    final uri = Uri.parse(path), q = uri.queryParameters;
    if (uri.pathSegments.length == 4 &&
        children.containsKey(uri.pathSegments[2])) {
      if (q['mode'] == 'recent') {
        data['bodyWindow'] = 65536;
        final key = '${'d' * 24}-2';
        rows(data['rows']).last.addAll({'key': key, 'detailCursor': key});
      }
      if (q['mode'] == 'body') offsets.add(int.parse(q['offset']!));
    }
    return data;
  }
}
