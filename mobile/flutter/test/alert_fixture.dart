import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class AlertFixture extends Fixture {
  int cursor = 1, reads = 0;
  bool failClients = false;
  bool enabled = true, otherIdentity = false;
  String stream = 'a' * 32;
  Completer<void>? paused;
  final inbox = <Json>[];
  Json alert(int sequence, {String host = 'local', String thread = second}) {
    final client = host.startsWith('desktop:') ? host.substring(8) : 'codex';
    return {
      'sequence': sequence,
      'host': host,
      'provider': client.split(':').first,
      'clientId': client,
      'threadId': thread,
      'kind': 'completion',
      'unread': true,
      'title': '任务完成',
      'body': '检查离线草稿的保存时机',
    };
  }

  void addAlert() {
    inbox.add(alert(++cursor));
    events.add(null);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    if (failClients && path == '/api/clients') {
      throw TimeoutException('unavailable');
    }
    if (path.startsWith('/api/mobile/events?')) {
      calls.add(path);
      reads++;
      await paused?.future;
      final after = int.parse(Uri.parse(path).queryParameters['after']!);
      return {
        'streamId': stream,
        'cursor': cursor,
        'enabled': enabled,
        'events': [
          for (final row in inbox)
            if (row['sequence'] > after) row,
        ],
      };
    }
    final result = await super.request(path, body);
    if (path == '/api/auth' && otherIdentity) {
      result['sessionSync'] = {
        ...obj(result['sessionSync']),
        'identity': 'other',
      };
    }
    return result;
  }
}
