import 'package:code_assistant/transport.dart';
import 'control_fixture.dart';

class ArchiveFixture extends ControlFixture implements ArchivePort {
  final disk = <String, Json>{};
  bool failBinding = false;
  Json? older;
  bool badVersion = false;
  @override
  Future<void> save(String name, String? value) async {
    if (failBinding && name.startsWith('offline-owner:') && value != null) {
      return;
    }
    await super.save(name, value);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final q = Uri.parse(path).queryParameters;
    if (q['mode'] == 'older' && older != null) return older!;
    if (q['mode'] == 'body') {
      calls.add(path);
      final start = int.parse(q['offset']!);
      return {
        'key': q['key'],
        'version': badVersion ? 'invalid' : q['version'],
        'offset': start,
        'bodyLength': 4,
        'text': start == 0 ? '第🌙' : '二页',
        if (start == 0) 'next': 2,
      };
    }
    return super.request(path, body);
  }

  @override
  Future<Object?> archiveRequest(Json request) async {
    final base = '${request['host']}/',
        folder = '$base${request['owner']}/',
        path = '$folder${request['id']}';
    switch (request['op']) {
      case 'list':
        return [
          for (final e in disk.entries)
            if (e.key.startsWith(folder))
              {
                'id': e.value['id'],
                'bytes': e.value['body'].length,
                'header': e.value['header'],
              },
        ];
      case 'put':
        disk[path] = request;
        return true;
      case 'get':
        return disk[path];
      case 'drop':
        if (request['expectedHeader'] != null &&
            disk[path]?['header'] != request['expectedHeader']) {
          return false;
        }
        return disk.remove(path) != null;
      case 'forget':
        disk.removeWhere((k, v) => k.startsWith(base));
        return true;
      default:
        throw StateError('operation');
    }
  }
}
