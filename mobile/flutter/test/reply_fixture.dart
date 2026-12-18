import 'dart:convert';
import 'package:code_assistant/transport.dart';
import 'archive_fixture.dart';

class ReplyFixture extends ArchiveFixture {
  static final fileId = 'd' * 64;
  static const path = '/demo/Atlas/notes.md';
  final descriptor = <String, dynamic>{
    'id': fileId,
    'name': 'notes.md',
    'image': false,
    'reference': path,
    'references': [path],
    'projectPath': 'notes.md',
  };
  bool changed = false,
      wrongInfo = false,
      wrongAccountOnRange = false,
      missing = false;
  int rangesRead = 0;
  bool useReply = false, pagedFile = false;
  void sample() {
    useReply = true;
    for (final (i, row) in messages.indexed) {
      row.addAll({
        'turnId': 'demo',
        'turnStatus': 'completed',
        'version': version,
        'order': i,
      });
    }
    messages.first['originalQuestion'] = true;
    messages.last.addAll({
      'phase': 'final_answer',
      'text':
          '问题出在 **异步请求的返回顺序**。切换分支后，旧请求可能更晚完成，覆盖当前列表。\n\n我补了一条乱序返回的回归测试。详见[修复记录]($path)。',
    });
    content = utf8.encode(
      '# 修复记录\n\n每次刷新分配一个序号，只有最后一次请求可以更新列表。\n\n## 验证步骤\n\n1. 在两个分支间快速切换。\n2. 让旧请求晚于新请求完成。\n3. 确认当前列表和滚动位置保持不变。\n\n[查看源文件](lib/main.dart#L2)',
    );
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    if (uri.path.contains('/files/') && q['info'] == '1') {
      calls.add(path);
      return {
        'name': wrongInfo ? 'unsafe' : 'notes.md',
        'kind': 'file',
        'path': ReplyFixture.path,
        'absolutePath': ReplyFixture.path,
        'projectPath': 'notes.md',
        'locatable': true,
        'size': content.length,
        'clickDownloadMiB': policy,
      };
    }
    if (pagedFile && q['mode'] == 'body') {
      final offset = int.parse(q['offset']!);
      const head = '简述 🌙\n\n', tail = '[记录](${ReplyFixture.path})';
      return {
        'key': q['key'],
        'version': version,
        'offset': offset,
        'bodyLength': head.runes.length + tail.runes.length,
        'text': offset == 0 ? head : tail,
        if (offset == 0) 'next': head.runes.length,
        'files': [
          if (offset != 0) {...descriptor, if (changed) 'id': 'e' * 64},
        ],
      };
    }
    final wire = await super.request(path, body);
    if (useReply && uri.path.endsWith('/sync') && wire['meta'] != null) {
      wire['files'] = [
        {...descriptor},
      ];
      if (q['mode'] == 'range') {
        rangesRead++;
        final key = q['start'];
        wire['range'] = {'start': key, 'end': q['end'], 'complete': !missing};
        wire['rows'] = messages.where((row) => row['key'] == key).toList();
        if (changed) {
          wire['files'] = [
            {...descriptor, 'id': 'e' * 64},
          ];
        }
        if (wrongAccountOnRange) {
          wire['meta']['draftAccountIdentity'] = 'x' * 64;
        }
      }
    }
    return wire;
  }
}
