import 'dart:convert';
import 'package:code_assistant/transport.dart';
import 'preview_fixture.dart';
import 'project_fixture.dart';

class ThumbnailFixture extends PreviewFixture {
  static const path = '/demo/Atlas/atlas.png';
  static const image = '![分支切换前后]($path)';
  static const title = '切换分支以后，列表会保留原来的阅读位置。';
  bool duplicate = false, revoked = false, expired = false, paged = false;
  int? advertised;
  String get detail => '$title\n\n$image\n\n点按图片可以查看原图。';
  ThumbnailFixture() {
    sample();
    descriptor.addAll({
      'reference': path,
      'references': <String>[],
      'image': true,
      'name': 'atlas.png',
      'projectPath': 'atlas.png',
    });
    content = base64Decode(samplePng);
    messages.first['text'] = '能给我看看切换分支后的效果吗？';
    messages.last['text'] = detail;
  }

  void paginate() {
    paged = true;
    final key = '${'c' * 24}-2';
    messages.last.addAll({
      'text': title,
      'truncated': true,
      'key': key,
      'detailCursor': key,
    });
  }

  @override
  Future<Json> request(String url, [Json? body]) async {
    final uri = Uri.parse(url), q = uri.queryParameters;
    if (uri.path.contains('/files/') && q['info'] == '1') {
      calls.add(url);
      return {
        'name': wrongInfo ? 'changed.png' : 'atlas.png',
        'kind': 'file',
        'locatable': true,
        'path': path,
        'absolutePath': path,
        'projectPath': 'atlas.png',
        'clickDownloadMiB': policy,
        'size': advertised ?? content.length,
      };
    }
    if (paged && q['mode'] == 'body') {
      calls.add(url);
      final start = int.parse(q['offset']!), length = title.runes.length;
      return {
        'key': q['key'],
        'version': version,
        'offset': start,
        'bodyLength': detail.runes.length,
        'text': start == 0 ? title : detail.substring(title.length),
        'next': start == 0 ? length : null,
        'files': [
          if (start > 0 && !revoked)
            {...descriptor, if (changed) 'id': 'f' * 64},
        ],
      };
    }
    final result = await super.request(url, body);
    if (uri.path.endsWith('/sync') && result['meta'] != null) {
      if (paged) {
        result['bodyWindow'] = 65536;
        result['files'] = [];
      } else if (duplicate) {
        result['files'] = [
          descriptor,
          {...descriptor, 'id': 'a' * 64},
        ];
      }
      if (q['mode'] == 'range') {
        if (revoked) obj(obj(result['meta'])['access'])['readable'] = false;
        if (expired) result['sourceVersion'] = 'b' * 24;
      }
    }
    return result;
  }
}
