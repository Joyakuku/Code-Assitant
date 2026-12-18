import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class RailFixture extends Fixture {
  final streams = <StreamController<void>>[];
  final specs = <List<Json>>[];
  final batches = <List<String>>[];
  Completer<void>? gate;
  bool supported = true, drop = false, fail = false;
  int? status;
  int? noSupportAfter;
  String? awaiting;
  int concurrent = 0, maximum = 0, auth = 0;
  @override
  Stream<void> updates(List<Json> topics) {
    if (topics.first['kind'] != 'activity') return super.updates(topics);
    specs.add(topics);
    final stream = StreamController<void>.broadcast();
    streams.add(stream);
    return stream.stream;
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final value = await super.request(path, body);
    if (path == '/api/auth') {
      auth++;
      if (supported && auth <= (noSupportAfter ?? auth)) {
        value['updateTopics'] = ['list', 'session', 'activity'];
      }
    }
    if (path != '/api/activity') return value;
    batches.add(List<String>.from(obj(body!['hosts']).values.single));
    concurrent++;
    if (concurrent > maximum) maximum = concurrent;
    try {
      final held = gate;
      gate = null;
      await held?.future;
      if (status != null) throw GatewayHttpFailure(status!);
      if (fail) throw TimeoutException('simulated');
      final items = rows(value['sessions']);
      for (final item in items) {
        if (item['id'] == awaiting) item['awaitingResponse'] = true;
      }
      if (drop) items.removeWhere((r) => r['id'] == first);
      value['sessions'] = items;
      return value;
    } finally {
      concurrent--;
    }
  }

  Future<void> shutdown() async {
    for (final stream in streams) {
      await stream.close();
    }
    await events.close();
  }
}
