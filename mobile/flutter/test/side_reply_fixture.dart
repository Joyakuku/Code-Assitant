import 'dart:convert';
import 'package:code_assistant/transport.dart';
import 'side_fixture.dart';

class SideReplyFixture extends SideFixture {
  static const path = '/demo/Atlas/cache.md';
  final descriptor = <String, dynamic>{
    'id': 'e' * 64,
    'name': 'cache.md',
    'image': false,
    'reference': path,
    'projectPath': 'cache.md',
  };
  String firstPart = '建议把**当前对话**留在内存里，已保存的历史记录写入加密文件。🌙\n\n';
  String lastPart = '这样回到聊天时可以立即显示最近的内容，也能控制内存占用。详见[缓存策略]($path)。';
  bool paged = false,
      denied = false,
      substitute = false,
      changedPiece = false,
      omitLink = false;
  Json rangeChanges = {};
  SideReplyFixture() {
    content = utf8.encode(
      '# 缓存策略\n\n## 存储位置\n\n- 当前对话保留在内存中\n- 归档记录加密后保存\n\n[验证示例](lib/main.dart#L2)',
    );
  }
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path),
        q = uri.queryParameters,
        parts = uri.pathSegments;
    if (parts.length == 5 &&
        children.containsKey(parts[2]) &&
        parts[3] == 'files') {
      calls.add(path);
      if (denied || parts[4] != descriptor['id'] || q['info'] != '1') {
        throw StateError('unavailable');
      }
      return {
        'path': SideReplyFixture.path,
        'absolutePath': SideReplyFixture.path,
        'name': 'cache.md',
        'kind': 'file',
        'projectPath': 'cache.md',
        'locatable': true,
        'size': content.length,
        'clickDownloadMiB': policy,
      };
    }
    final wire = await super.request(path, body);
    if (parts.length != 4 ||
        !children.containsKey(parts[2]) ||
        parts.last != 'sync' ||
        wire['meta'] == null) {
      return wire;
    }
    final mode = q['mode'];
    final list = rows(wire['rows'])
        .map(
          (m) => <String, dynamic>{
            ...m,
            'version': version,
            'turnStatus': live ? 'inProgress' : 'completed',
          },
        )
        .toList();
    if (list.length < 3) return wire;
    list.first['originalQuestion'] = true;
    list[2].addAll({
      'phase': 'final_answer',
      'text': paged ? firstPart : firstPart + lastPart,
      if (paged) 'truncated': true,
    });
    final file = {
      ...descriptor,
      if (substitute && (mode == 'range' || mode == 'body')) 'id': 'f' * 64,
    };
    if (mode == 'body') {
      final offset = int.parse(q['offset']!), initial = firstPart.runes.length;
      return {
        'key': q['key'],
        'version': version,
        'offset': offset,
        'bodyLength': initial + lastPart.runes.length,
        'text': offset == 0
            ? firstPart
            : changedPiece
            ? 'X${lastPart.substring(1)}'
            : lastPart,
        'next': offset == 0 ? initial : null,
        'files': [if (offset > 0 && !omitLink) file],
      };
    }
    return {
      ...wire,
      'rows': mode == 'range'
          ? list.where((m) => m['key'] == q['start']).toList()
          : list,
      'files': [if (!paged && !omitLink) file],
      if (mode == 'range') ...{
        'range': {'start': q['start'], 'end': q['end'], 'complete': true},
        'meta': {...obj(wire['meta']), ...rangeChanges},
      },
    };
  }
}
