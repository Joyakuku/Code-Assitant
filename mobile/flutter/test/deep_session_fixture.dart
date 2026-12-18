import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'deep_fixture.dart';
import 'fixture.dart';

class DeepSessionFixture extends DeepFixture {
  static const other = 'session-测试 +&/?#', branch = 'session-branch';
  bool detached = false,
      archived = false,
      forked = false,
      invalidBranch = false,
      native = true;
  String anchor = '42', destination = '安卓开发', backend = 'deepseek';
  String entry = 'deepseek';
  Json capabilities = {
    'fork': true,
    'rename': true,
    'archive': true,
    'unarchive': true,
    'organization': true,
  };
  Json overrides = {};
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path), op = uri.pathSegments.last;
    if (path == '/api/auth' || path == '/api/clients') {
      final data = await super.request(path, body);
      if (entry != 'deepseek') {
        if (op == 'auth') (data['enabledClients'] as List).add(entry);
        if (op == 'clients') {
          data['clients'] = [
            {'id': entry, 'enabled': true},
          ];
        }
      }
      return data;
    }
    if (!path.contains('/deepseek/')) return super.request(path, body);
    final sid = body?['sessionId'] ?? uri.queryParameters['sessionId'];
    if (op == 'list') {
      reads.add(path);
      return {
        'connected': true,
        'readOnly': readOnly,
        'sessions': [
          for (final id in [first, other, if (forked) branch])
            {
              'id': id,
              'title': id == first
                  ? '修复分支切换时的闪烁'
                  : id == branch
                  ? '新的分支'
                  : customTitle ?? '检查离线草稿的保存时机',
              'cwd': id == branch && invalidBranch ? '/elsewhere' : cwd,
              'backend': backend,
              'mode': 'desktop',
              'runtimeKnown': true,
              'status': active ? 'active' : 'idle',
              'connectionState': detached && id == other ? 'detached' : 'ready',
              'capabilities': {
                ...capabilities,
                'resume': detached && id == other,
              },
              'requests': [
                if (approval) {'id': 'approval'},
              ],
              'archived': id == other && archived,
              'bridgePinned': id == other && sessionPinned,
              'projectId': id == other ? projectId : null,
              if (id == other && projectId != null) 'projectName': destination,
              if (id == other) ...overrides,
            },
        ],
      };
    }
    if (op == 'sync') {
      final data = await super.request(path, body);
      data['capabilities'] = {...obj(data['capabilities']), ...capabilities};
      data['rows'] = [
        for (final row in rows(data['rows']))
          {
            ...row,
            if (row['role'] == 'assistant') ...{
              'phase': 'final_answer',
              'forkMessageId': anchor,
              'forkable': false,
            },
          },
      ];
      if (detached && sid == other) {
        obj(data['session'])['connectionState'] = 'detached';
      }
      return data;
    }
    if (![
      'pin',
      'rename',
      'organization',
      'archive',
      'fork',
      'resume',
    ].contains(op)) {
      return super.request(path, body);
    }
    final identity = {'id': sid, 'cwd': cwd};
    Json project() => {
      'scope': native ? 'native' : 'bridge',
      'projectScope': native ? 'native' : 'bridge',
      'status': 'confirmed',
      'identity': identity,
      'projectId': projectId,
      'projects': [
        {'id': 'p', 'title': destination},
      ],
    };
    if (body == null && op == 'organization') {
      reads.add(path);
      return project();
    }
    if (body == null ||
        uri.queryParameters.containsKey('sessionId') ||
        sid != other) {
      throw StateError('错误的写入目标');
    }
    writes.add(path);
    bodies.add(body);
    await receipt?.future;
    if (lose) throw TimeoutException('lost');
    if (wrong) {
      return {
        'status': 'confirmed',
        'id': 'different',
        'identity': {'id': sid, 'cwd': '/wrong'},
        'title': body['title'],
        'scope': 'native',
      };
    }
    switch (op) {
      case 'pin':
        sessionPinned = body['pinned'];
        return {'id': sid, 'bridgePinned': sessionPinned};
      case 'rename':
        customTitle = body['title'];
        return {
          'identity': {...identity, 'backend': backend},
          'status': 'confirmed',
          'scope': 'native',
          'title': customTitle,
        };
      case 'organization':
        projectId = body['targetId'];
        return project();
      case 'archive':
        archived = body['archived'];
        return {'id': sid, 'status': 'confirmed', 'archived': archived};
      case 'fork':
        forked = true;
        return {
          'status': 'ready',
          'result': {'id': branch},
        };
      case 'resume':
        detached = false;
        return {'status': 'ready'};
      default:
        throw StateError('未知请求');
    }
  }
}
