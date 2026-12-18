import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';
import 'reply_fixture.dart';

class WindowMediaFixture extends ReplyFixture {
  Json rangeExtra = {};
  bool long = false;
  Completer<void>? watchBarrier;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final mode = Uri.parse(path).queryParameters['mode'];
    final data = await super.request(path, body);
    if (!path.contains(second)) return data;
    if (mode == 'watch') await watchBarrier?.future;

    if (mode == 'recent' || mode == 'range') {
      data['sourceVersion'] = version;
      data['rows'] = [
        if (long && mode == 'recent')
          for (var i = 0; i < 100; i++)
            {'key': 'm$i', 'role': 'user', 'text': '案例 $i'},
        for (final row in rows(data['rows']))
          {
            ...row,
            if (row['key'] == 'reply') ...{
              'text': pagedFile
                  ? '简述 🌙'
                  : '窗口专属 [参考](${ReplyFixture.path}) [跨项目](/demo/Atlas/app.dart)',
              'attachments': [
                {'type': 'image', 'name': '窗口截图.png', 'desktopId': 'd' * 64},
              ],
              if (pagedFile) 'truncated': true,
            },
          },
      ];
      data['files'] = [
        ...rows(data['files']),
        {
          'id': 'host-${'c' * 64}',
          'name': 'app.dart',
          'path': '/demo/Atlas/app.dart',
          'reference': '/demo/Atlas/app.dart',
          'scope': 'host',
          'image': false,
        },
      ];
    }
    if (mode == 'range') data.addAll(rangeExtra);
    return data;
  }
}
