import 'dart:typed_data';
import 'file_fixture.dart';
import 'control_fixture.dart';
import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class SideFixture extends FileFixture {
  static const saved = '33333333-3333-4333-8333-333333333338',
      temporary = '44444444-4444-4444-8444-444444444448',
      created = '55555555-5555-4555-8555-555555555558';
  String childAccount = 'b' * 64,
      rootVersion = 'c' * 24,
      closeVersion = 'd' * 24,
      turn = 'side-turn',
      phase = 'thinking',
      model = 'GPT-5',
      effort = 'high';
  bool live = false,
      ask = false,
      multiple = true,
      permitted = true,
      bad = false,
      wrongHost = false,
      empty = false;
  final ledger = ControlFixture();
  bool foreignPage = false;
  String catalog = '1' * 24;
  Json otherPage = {};
  Json metaChanges = {}, rowChanges = {};
  final children = <String, bool>{saved: false, temporary: true};
  final sent = <Json>[];
  Completer<void>? barrier;
  Json row(String id, bool temp) => {
    'id': id,
    'host': wrongHost ? 'other' : 'local',
    'title': id == created
        ? '新建的侧聊'
        : temp
        ? '临时验证方案'
        : '对比两种缓存策略',
    if (temp) ...{
      'temporary': true,
      'parentId': first,
      'closeVersion': closeVersion,
    } else ...{
      'attachedParentId': first,
      'cwd': '/demo/Atlas',
    },
    ...rowChanges,
  };
  Json directory() {
    final temps = children.keys.where((id) => children[id] == true).toList();
    return {
      'parentId': first,
      'chats': [
        for (final id in temps.take(1)) row(id, true),
        for (final id in children.keys.where((k) => children[k] == false))
          row(id, false),
      ],
      if (multiple) ...{
        'multipleTemporary': true,
        'additionalTemporary': [for (final id in temps.skip(1)) row(id, true)],
      },
    };
  }

  Json sideScope(String id) => {
    'id': id,
    'host': 'local',
    'parentId': first,
    'temporary': children[id],
    'parentAccount': foreignPage ? 'other' : account,
    'version': version,
  };
  Future<Json> queue(String id, String? receipt, [Json? change]) async {
    ledger.account = children[id] == true ? 'temporary:$id' : childAccount;
    final page = await ledger.request(
      '/message-management${receipt == null ? '' : '?id=$receipt'}',
      change,
    );
    return {...sideScope(id), 'page': page};
  }

  Json fileScope(String path) {
    final q = Uri.parse(path).queryParameters;
    return {
      'version': q['version'],
      'child': foreignPage ? first : q['child'],
      'temporary': q['temporary'] == 'true',
      'host': 'local',
      'parentId': first,
    };
  }

  @override
  Future<Json> upload(String path, Uint8List data) async => {
    ...await super.upload(path, data),
    ...fileScope(path),
  };
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path),
        parts = uri.pathSegments,
        q = uri.queryParameters;
    if (path == '/api/auth') {
      // Default child scenarios exercise the polling fallback. Stream
      // fixtures opt in explicitly for the relevant child topic.
      return {
        ...await super.request(path, body),
        'updateTopics': ['list'],
      };
    }
    if (parts.length != 4 || parts[1] != 'sessions') {
      return super.request(path, body);
    }
    final id = parts[2], op = parts.last;
    if (op == 'draft-upload') {
      return {...await super.request(path, body), ...fileScope(path)};
    }
    if (id == first && op == 'delete' && body == null) {
      return super.request(path);
    }
    if (id == first && op == 'sync') {
      final wire = await super.request(path, body);
      final meta = obj(wire['meta']);
      if (meta.isNotEmpty) {
        meta['sideVersion'] = rootVersion;
        obj(meta['access'])['canUseSideChat'] = permitted;
      }
      return wire;
    }
    if (id != first && !children.containsKey(id)) {
      return super.request(path, body);
    }
    calls.add(path);
    if (body != null) {
      writes.add(path);
      bodies.add(body);
      await receipt?.future;
      if (lose) throw TimeoutException('lost');
      if (bad) return {'id': first, 'status': 'accepted'};
      if (op == 'send' && children.containsKey(id)) {
        sent.add({'role': 'user', 'key': body['id'], 'text': body['text']});
        return {
          'id': body['id'],
          'status': body['mode'] == 'queue' ? 'queued' : 'accepted',
        };
      }
      if (id != first || op != 'side-chat') throw StateError(path);
      switch (body['action']) {
        case 'queue-change':
          return queue(body['id'], null, body['change']);
        case 'create':
        case 'create-temporary':
          children[created] = body['action'] == 'create-temporary';
          return {
            'id': created,
            'parentId': first,
            'host': 'local',
            'temporary': children[created],
          };
        case 'end-temporary':
          children.remove(body['id']);
          return {
            'id': body['id'],
            'parentId': first,
            'host': 'local',
            'closed': true,
          };
        case 'model-choice':
          model = body['model'];
          effort = body['effort'];
          return {
            'id': body['id'],
            'host': 'local',
            'parentId': first,
            'version': version,
            'temporary': body['temporary'],
            'status': 'applied',
          };
        case 'interrupt-turn':
        case 'reply-request':
          if (body['action'] == 'interrupt-turn') live = false;
          ask = false;
          return {
            'id': body['id'],
            'status': live ? 'submitted' : 'requested',
            'turnId': turn,
            'version': version,
          };
      }
      throw StateError(path);
    }
    if (op == 'side-chat' && id == first) {
      if (q['view'] == 'queue') return queue(q['id']!, q['receipt']);
      if (q['view'] == 'native') return directory();
      if (q['view'] == 'models') {
        return {
          'id': q['id'],
          'host': 'local',
          'parentId': first,
          'version': version,
          'temporary': children[q['id']],
          'account': children[q['id']] == true
              ? 'temporary:${q['id']}'
              : childAccount,
          'parentAccount': account,
          'catalog': catalog,
          'model': model,
          'effort': effort,
          'fresh': true,
          'models': [
            {
              'id': 'GPT-5',
              'efforts': ['low', 'high'],
            },
          ],
        };
      }
    }
    if (op == 'sync' && children.containsKey(id)) {
      await barrier?.future;
      final temp = children[id]!;
      if (q['mode'] == 'watch') return {'version': watchVersion ?? version};
      if (q['mode'] == 'process') {
        return {
          'rows': [
            {'key': 'step', 'turnId': turn, 'text': 'flutter analyze'},
          ],
          ...otherPage,
        };
      }
      if (q['mode'] == 'older') {
        return {
          'rows': [
            {'key': 'old', 'role': 'user', 'text': '更早的问题'},
          ],
        };
      }
      return {
        'sourceVersion': version,
        'meta': {
          'id': id,
          'host': 'local',
          'cwd': '/demo/Atlas',
          'provider': 'fixture',
          'owner': 'child',
          'connected': true,
          'temporary': temp,
          'draftAccountIdentity': temp ? 'temporary:$id' : childAccount,
          'attachedParent': {'id': first, 'available': true, 'host': 'local'},
          'status': live ? 'active' : 'idle',
          'model': model,
          'effort': effort,
          'access': {
            'canSend': true,
            'canInterrupt': true,
            'canApprove': true,
            'canChangeModel': true,
            'runtime': temp ? 'temporary' : 'desktop',
          },
          'requests': [
            if (ask)
              {
                'id': 'req',
                'supported': true,
                'method': 'item/commandExecution/requestApproval',
                'params': {'command': 'flutter analyze'},
              },
          ],
          if (live) 'liveActivity': {'phase': phase, 'turnId': turn},
          'sideControl': {
            'parentId': first,
            'temporary': temp,
            'queueVersion': version,
            'uploadVersion': version,
            if (live) ...{
              'turnId': turn,
              'stopVersion': version,
              if (ask)
                'approvalVersions': [
                  {
                    'id': 'req',
                    'version': version,
                    'decisions': ['accept', 'decline'],
                  },
                ],
            } else
              'modelVersion': version,
          },
          ...metaChanges,
        },
        'before': 'earlier',
        'rows': [
          if (!empty) ...[
            {
              'role': 'user',
              'key': 'q',
              'text': '缓存放在内存还是磁盘里更合适？',
              'turnId': turn,
            },
            {
              'role': 'process',
              'key': 'process-side',
              'title': '检查了缓存实现和读写路径',
              'turnId': turn,
            },
            {
              'role': 'assistant',
              'key': 'a',
              'turnStatus': live ? 'inProgress' : 'completed',
              'text':
                  '建议把**当前对话**留在内存里，已保存的历史记录写入加密文件。\n\n这样回到聊天时可以立即显示最近的内容，也能控制内存占用。',
              'turnId': turn,
            },
            ...sent,
          ],
        ],
      };
    }
    throw StateError(path);
  }
}
