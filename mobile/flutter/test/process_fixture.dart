import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/offline_process.dart';
import 'transfer_fixture.dart';

class ProcessFixture extends TransferFixture {
  ProcessFixture() {
    messages.first.remove('attachments');
    messages[1] = {
      'key': 'process-abc',
      'kind': 'processPage',
      'role': 'activity',
      'turnId': 't1',
      'processCursor': 'process-abc',
      'processCount': 2,
      'title': '复查构建与截图',
      'version': processFingerprint([command, photo]),
    };
  }
  bool atTail = false, revealInBody = false, split = true, onlyPicture = false;
  int reads = 0;
  String? originalDigest;
  List<Json>? baseline;
  Json secondPage = {},
      extra = {},
      imageExtra = {},
      stepExtra = {},
      bodyExtra = {};
  Completer<void>? gate;
  Json get image => {
    'type': 'toolImage',
    'desktopId': digest,
    'name': '验收结果.png',
    'mime': 'image/png',
    ...imageExtra,
  };
  Json get command => {
    'key': 'cmd',
    'detailCursor': 'cmd',
    'turnId': 't1',
    'role': 'activity',
    'kind': 'commandExecution',
    'title': '运行测试',
    'version': version,
    'text': 'flutter test',
    'truncated': true,
  };
  Json get photo => {
    'key': 'pic',
    'detailCursor': 'pic',
    'role': 'activity',
    'kind': 'step',
    'title': '检查截图',
    'version': version,
    'turnId': 't1',
    'text': '',
    'truncated': true,
    if (!revealInBody) 'attachments': [image],
    ...stepExtra,
  };
  @override
  Json get item => {
    ...super.item,
    'key': 'pic',
    'recordKey': 'pic',
    'name': '验收结果.png',
    'desktopId': digest,
    'attachmentKey': digest,
    if (originalDigest != null) 'version': originalDigest,
  }..remove('uploadId');
  @override
  Future<Json> request(String path, [Json? body]) async {
    final q = Uri.parse(path).queryParameters;
    if (q['mode'] == 'process') {
      calls.add(path);
      reads++;
      if (baseline != null) return baseline![q.containsKey('after') ? 2 : 1];
      await gate?.future;
      final tail = q['after'] != null || atTail && q['before'] == null;
      return {
        'rows': split ? [if (tail) photo else command] : [command, photo],
        if (split && tail) ...{'hasEarlier': true, 'previous': 'pic'},
        if (split && !tail) ...{'hasMore': true, 'next': 'cmd'},
        if (q['after'] != null || q['before'] != null) ...secondPage,
        ...extra,
      };
    }
    if (q['mode'] == 'body') {
      calls.add(path);
      final isImage = q['key'] == 'pic', start = int.parse(q['offset']!);
      final text = isImage
          ? (onlyPicture ? '' : '已对照截图')
          : 'flutter test\n\n全部通过 🌙';
      final end = !isImage && start == 0 ? 13 : text.runes.length;
      return {
        'key': q['key'],
        'version': version,
        'bodyLength': text.runes.length,
        'offset': start,
        'text': String.fromCharCodes(text.runes.skip(start).take(end - start)),
        'next': end < text.runes.length ? end : null,
        if (isImage)
          'attachments': [image]
        else ...{
          'activityInputLength': 12,
          'activityOutputOffset': 14,
        },
        ...bodyExtra,
      };
    }
    return super.request(path, body);
  }
}
