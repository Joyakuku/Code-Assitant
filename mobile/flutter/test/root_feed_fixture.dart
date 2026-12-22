import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class RootFeedFixture extends Fixture {
  List<String> topics = ['list', 'session'];
  final feeds = <StreamController<void>>[];
  final specs = <List<Json>>[];
  int reads = 0, auths = 0, directoryReads = 0, openReads = 0, maxReads = 0;
  int pendingClients = 0;
  String? rejectStep;
  int rejectStatus = 403;
  bool changed = false, disabled = false, moved = false, missing = false;
  bool temporaryFailure = false;
  Completer<void>? authGate, readGate, directoryGate;
  String text = '主会话原文';
  void signal([int count = 1]) {
    for (int i = 0; i < count; i++) {
      feeds.last.add(null);
    }
  }

  void reject(int status) => feeds.last.addError(GatewayHttpFailure(status));
  @override
  Stream<void> updates(List<Json> topics) {
    specs.add(topics);
    final feed = StreamController<void>.broadcast();
    feeds.add(feed);
    return feed.stream;
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path);
    final operation = uri.pathSegments.last;
    final history =
        operation == 'sync' && uri.queryParameters['mode'] == 'recent';
    final directory = uri.path == '/api/sessions' || operation == 'list';
    final auth = path == '/api/auth';
    final reject =
        rejectStep != null &&
        rejectStep ==
            (auth
                ? 'auth'
                : history
                ? 'recent'
                : directory
                ? 'directory'
                : uri.queryParameters['mode']);
    final data = await super.request(path, body);
    if (path == '/api/clients' && pendingClients > 0) {
      pendingClients--;
      data['pending'] = true;
    }
    if (auth) {
      auths++;
      final gate = authGate;
      authGate = null;
      await gate?.future;
      data['updateTopics'] = topics;
      if (changed) obj(data['sessionSync'])['identity'] = 'changed';
      if (disabled) data['enabledClients'] = [];
      if (temporaryFailure) throw StateError('路由已变化');
    }
    if (directory) {
      directoryReads++;
      await directoryGate?.future;
      if (moved) rows(data['sessions']).first['cwd'] = '/different';
      if (missing) data['sessions'] = [];
    }
    if (history) {
      reads++;
      openReads++;
      if (openReads > maxReads) maxReads = openReads;
      final gate = readGate;
      readGate = null;
      data['rows'] = [
        {'key': 'r', 'role': 'assistant', 'text': text},
      ];
      await gate?.future;
      openReads--;
    }
    if (reject) throw GatewayHttpFailure(rejectStatus);
    return data;
  }

  Future<void> shutdown() async {
    for (final f in feeds) {
      await f.close();
    }
    await events.close();
  }
}
