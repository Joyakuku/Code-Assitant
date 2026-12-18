import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class CreationFixture extends Fixture {
  String identity = 'i';
  bool deny = false,
      failRead = false,
      failSave = false,
      denyTrust = false,
      nativeReply = false;
  int projectReads = 0;
  Completer<void>? pauseProjects;
  Json? reply;
  final projects = <Json>[
    {
      'key': 'proj-a',
      'host': 'local',
      'name': 'Atlas',
      'cwd': '/work/Atlas',
      'type': 'desktop',
    },
    {
      'key': 'proj-b',
      'host': 'local',
      'name': 'Atlas',
      'cwd': '/docs/Atlas',
      'type': 'desktop',
    },
    {'key': 'bad', 'host': 'local', 'name': 'Hidden', 'disabled': true},
    {
      'key': 'proj-c',
      'host': 'local',
      'name': 'Compass',
      'cwd': '/work/Compass',
    },
  ];
  String get marker => vault.keys.singleWhere((k) => k.startsWith('creation:'));
  final orders = <String>[];
  @override
  Future<void> save(String key, String? value) async {
    if (key.startsWith('creation:')) {
      orders.add(value == null ? 'clear' : 'reserve');
      if (failSave) throw StateError('write failed');
    }
    return super.save(key, value);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path);
    if (path == '/api/auth') {
      final data = await super.request(path, body);
      data['sessionSync'] = {...obj(data['sessionSync']), 'identity': identity};
      if (deny) data['enabledClients'] = [];
      return data;
    }
    if (uri.path.endsWith('/projects')) {
      projectReads++;
      if (failRead) throw TimeoutException('synthetic');
      await pauseProjects?.future;
      return {
        'projects': projects.map((p) => {...p}).toList(),
      };
    }
    if (path == '/api/projects/trust') {
      expectTrust = body;
      return {'required': denyTrust};
    }
    if (body != null &&
        (uri.path == '/api/sessions' || uri.path.endsWith('/create'))) {
      orders.add('post');
      final r = await super.request(path, body);
      return reply ??
          (nativeReply
              ? {
                  'status': 'ready',
                  'result': {'id': 'session-${body['id']}'},
                }
              : r);
    }
    return super.request(path, body);
  }

  Json? expectTrust;
}
