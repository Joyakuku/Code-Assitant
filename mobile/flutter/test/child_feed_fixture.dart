import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'side_fixture.dart';

class ChildFeedFixture extends SideFixture {
  final feeds = <StreamController<void>>[];
  final watchSpecs = <Json>[];
  bool supported = true;
  int reads = 0;
  int? denial;
  String reply = '侧聊首次读取';
  Completer<void>? delay;
  @override
  Stream<void> updates(List<Json> specs) {
    if (specs.length != 1 ||
        specs.single['kind'] != 'session' ||
        !children.containsKey(specs.single['id'])) {
      return super.updates(specs);
    }
    watchSpecs.add(specs.single);
    final controller = StreamController<void>.broadcast();
    feeds.add(controller);
    return controller.stream;
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    if (path == '/api/auth') {
      data['updateTopics'] = ['list', if (supported) 'session'];
    }
    final uri = Uri.parse(path);
    if (body == null &&
        uri.path.endsWith('/sync') &&
        children.containsKey(uri.pathSegments[2]) &&
        data.containsKey('meta')) {
      reads++;
      if (denial != null) throw GatewayHttpFailure(denial!);
      data['rows'] = [
        {
          'key': 'notice',
          'role': 'assistant',
          'text': reply,
          'version': 'v$reads',
        },
      ];
      final gate = delay;
      delay = null;
      await gate?.future;
    }
    return data;
  }

  Future<void> shutdown() async {
    for (final feed in feeds) {
      await feed.close();
    }
    await events.close();
  }
}
