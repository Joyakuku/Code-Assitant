import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/transport.dart';

const first = '11111111-1111-4111-8111-111111111111';
const second = '22222222-2222-4222-8222-222222222222';
const machine = 'https://studio.demo.ts.net';
final cli = 'codex:${'b' * 32}';

Future<ProcessResult> gatewayProjection(List<String> arguments) => Process.run(
  Platform.isWindows ? 'python' : 'python3',
  ['-X', 'utf8', ...arguments],
  workingDirectory: '../..',
  stdoutEncoding: utf8,
  stderrEncoding: utf8,
);

class Fixture implements Transport {
  final vault = <String, String>{};
  final calls = <String>[], writes = <String>[];
  final events = StreamController<void>.broadcast();
  String account = 'a' * 64, version = '1' * 24;
  bool sessionRunning = false,
      sessionPinned = false,
      scopeChanged = false,
      retryDelete = false;
  String? customTitle, projectId;
  String projectProvider = 'test';
  bool lose = false, active = false, approval = false;
  Completer<void>? hold, receipt;
  bool offline = false, readOnly = false, question = false;
  final bodies = <Json>[];
  int subscriptions = 0;
  String notificationRevision = 'a' * 64;
  bool notificationConflict = false, loseAfterNotificationWrite = false;
  final notificationFlags = <String, bool>{
    'requests': true,
    'completion': true,
    'thirdPartyEnabled': false,
    'securityEnabled': true,
    'addressEnabled': true,
    'includeTitle': true,
    'includeAnswer': false,
  };
  final notificationChannels = <Json>[
    {'id': 'bark', 'configured': false, 'enabled': false},
    {'id': 'ntfy', 'configured': true, 'enabled': true},
    {'id': 'pushplus', 'configured': true, 'enabled': false},
    {
      'id': 'webhook:legacy',
      'name': '默认 Webhook',
      'configured': true,
      'enabled': false,
    },
  ];
  bool notificationService = true;
  final messages = <Json>[
    {'key': 'user', 'role': 'user', 'text': '项目列表在切换分支后偶尔会闪一下，能帮我找出原因吗？'},
    {'key': 'process-abc', 'role': 'process', 'title': '检查了 3 个文件 · 运行了 2 条命令'},
    {
      'key': 'reply',
      'role': 'assistant',
      'text':
          '问题出在 **异步请求的返回顺序**。切换分支后，旧请求可能更晚完成，覆盖当前列表。\n\n给每次刷新分配一个序号，只有最新请求可以更新界面。\n\n```dart\nfinal ticket = ++revision;\nfinal rows = await load(branch);\nif (ticket != revision) return;\nstate = rows;\n```\n\n我补了一条乱序返回的回归测试，切换分支时会保留当前的滚动位置。',
    },
  ];
  @override
  Future<void> connect(String host, void Function(String) report) async {
    report('正在核验电脑');
  }

  @override
  Future<void> close() async {}
  @override
  Future<void> forget(String host) async {}
  @override
  Future<String?> read(String name) async => vault[name];
  @override
  Future<void> save(String name, String? value) async {
    if (value == null) {
      vault.remove(name);
    } else {
      vault[name] = value;
    }
  }

  @override
  Future<bool> replaceDraft(
    Map<String, String?> expected,
    Map<String, String?> changes,
  ) async {
    if (expected.entries.any((e) => vault[e.key] != e.value)) return false;
    for (final entry in changes.entries) {
      if (entry.value == null) {
        vault.remove(entry.key);
      } else {
        vault[entry.key] = entry.value!;
      }
    }
    return true;
  }

  @override
  Stream<void> updates(List<Json> specs) {
    subscriptions++;
    return events.stream;
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    calls.add(path);
    if (offline) throw TimeoutException('offline');
    final uri = Uri.parse(path), q = uri.queryParameters;
    final id = q['sessionId'] ?? (path.contains(second) ? second : first);
    final deep = path.contains('deepseek');
    final operation = uri.pathSegments.last;
    final target = {'host': q['host'] ?? 'local', 'id': id};
    if (body == null && operation == 'delete') {
      return {
        'id': id,
        'scope': [id, if (scopeChanged) '44444444-4444-4444-8444-444444444444'],
        'sessions': [
          {'id': id, 'title': '测试对话', 'archived': false},
        ],
        'subagentCount': scopeChanged ? 1 : 0,
        if (retryDelete) 'retry': ['pending'],
      };
    }
    if (body == null && operation == 'organization') {
      return {
        ...target,
        'status': 'confirmed',
        'identity': {
          'id': id,
          'cwd': '/demo/Atlas',
          'modelProvider': projectProvider,
        },
        'projectId': projectId,
        'projects': [
          {'id': 'p', 'name': '项目 Alpha'},
        ],
      };
    }
    if (path == '/api/activity') {
      return {
        'sessions': [
          for (final group in obj(body?['hosts']).entries)
            for (final id in group.value as List)
              {
                'host': group.key,
                'id': id,
                'connected': true,
                'status': sessionRunning ? 'active' : 'idle',
              },
        ],
      };
    }
    if (body != null) {
      writes.add(path);
      bodies.add(body);
      if (receipt != null) await receipt!.future;
      final notificationPath =
          uri.path == '/api/notifications/channels/overview';
      if (lose && !(notificationPath && loseAfterNotificationWrite)) {
        throw TimeoutException('lost');
      }
      if (notificationPath) {
        if (!notificationService) {
          throw const HttpException('网关请求失败 (404)');
        }
        if (notificationConflict) {
          notificationRevision = 'b' * 64;
          throw const HttpException('网关请求失败 (409)');
        }
        if (body['revision'] != notificationRevision ||
            body['id'] is! String ||
            body['enabled'] is! bool) {
          throw const HttpException('网关请求失败 (409)');
        }
        final key = body['id'] as String;
        if (notificationFlags.containsKey(key)) {
          notificationFlags[key] = body['enabled'] as bool;
        } else {
          final index = notificationChannels.indexWhere(
            (row) => row['id'] == key,
          );
          if (index < 0 || notificationChannels[index]['configured'] != true) {
            throw const HttpException('网关请求失败 (400)');
          }
          notificationChannels[index] = {
            ...notificationChannels[index],
            'enabled': body['enabled'],
          };
        }
        notificationRevision =
            String.fromCharCode(
              notificationRevision.codeUnitAt(0) == 102
                  ? 97
                  : notificationRevision.codeUnitAt(0) + 1,
            ) *
            64;
        if (lose && loseAfterNotificationWrite) {
          throw TimeoutException('lost after applying notification change');
        }
        return _notificationData();
      }
      if (operation == 'pin') {
        sessionPinned = body['pinned'];
        return {...target, 'bridgePinned': sessionPinned};
      }
      if (operation == 'rename') {
        customTitle = body['title'];
        return {...target, 'title': customTitle};
      }
      if (operation == 'archive') {
        return {...target, 'status': 'confirmed', 'archived': true};
      }
      if (operation == 'organization') {
        return {
          ...target,
          'status': 'confirmed',
          'projectId': body['targetId'],
        };
      }
      if (operation == 'delete') {
        return {...target, 'status': 'confirmed', 'scope': body['scope']};
      }
      if (operation == 'message-action') {
        return {
          'host': target['host'],
          'id': id == first ? second : first,
          'action': 'fork',
          'status': 'created',
          'source': {'id': id, 'turnId': 'turn'},
        };
      }
      if (path.contains('delivery')) {
        messages.add({'key': body['id'], 'role': 'user', 'text': body['text']});
        return {'id': body['id'], 'status': 'accepted'};
      }
      if (path.contains('interrupt-turn')) {
        return {'turnId': 't', 'status': 'requested'};
      }
      if (path.contains('reply-request')) {
        return {'status': 'submitted', 'version': version};
      }
      if (deep && operation == 'settings') {
        return {
          'status': 'accepted',
          'model': body['model'],
          'effort': body['effort'],
        };
      }
      if (path.contains('model-choice')) {
        return {'status': 'applied', 'version': version};
      }
      if (uri.path == '/api/sessions') return {'id': second, 'host': 'local'};
      return {
        'status': 'accepted',
        'result': {'id': second},
      };
    }
    if (path == '/api/auth') {
      return {
        'authenticated': true,
        'online': true,
        'updateTopics': ['list', 'session'],
        'notifications': notificationService,
        'sessionSync': {'version': 1, 'gatewayId': 'g', 'identity': 'i'},
        'enabledClients': ['codex', cli, 'deepseek'],
      };
    }
    if (uri.path == '/api/notifications/channels/overview') {
      if (!notificationService) {
        throw const HttpException('网关请求失败 (404)');
      }
      return _notificationData();
    }
    if (path == '/api/clients') {
      return {
        'clients': [
          {
            'id': 'codex',
            'entries': [
              {
                'id': 'desktop',
                'name': 'Codex',
                'enabled': true,
                'connected': true,
              },
              {
                'id': cli,
                'name': 'Codex CLI',
                'enabled': true,
                'connectionState': 'connecting',
              },
            ],
          },
          {
            'id': 'deepseek',
            'name': 'DeepSeek',
            'enabled': true,
            'setupStatus': 'history-only',
          },
        ],
      };
    }
    if (uri.path == '/api/sessions' || uri.path.endsWith('/list')) {
      return {
        'complete': true,
        'readOnly': readOnly,
        'sessions': [
          for (final sid in [first, second])
            {
              'id': sid,
              'title': sid == first
                  ? '修复分支切换时的闪烁'
                  : customTitle ?? '检查离线草稿的保存时机',
              'cwd': '/demo/Atlas',
              'host': q['host'] ?? 'local',
              'bridgePinned': sid == second && sessionPinned,
              'running': sessionRunning,
              'access': {'canConfigure': true, 'canEditMessages': true},
            },
          {
            'id': '33333333-3333-4333-8333-333333333333',
            'title': '整理接口文档',
            'cwd': '/demo/Compass',
          },
        ],
      };
    }
    if (path.contains('projects')) return {'projects': []};
    if (path.contains('delivery')) {
      return {
        'deliveryVersion': 1,
        'status': 'notFound',
        'ready': true,
        'account': account,
      };
    }
    if (path.contains('model-choice') || path.contains('catalog')) {
      return {
        if (deep) 'cache': {'identity': 'catalog-identity'},
        'fresh': true,
        'catalog': version,
        'model': deep ? 'DeepSeek' : 'GPT-5',
        'effort': 'high',
        'account': account,
        'version': version,
        'models': [
          {
            'id': deep ? 'deepseek/model' : 'GPT-5',
            'efforts': ['low', 'high'],
          },
        ],
      };
    }
    if (path.contains('/sync')) {
      final barrier = hold;
      hold = null;
      if (barrier != null) await barrier.future;
      if (q['mode'] == 'older') {
        return {
          'rows': [
            {'key': 'older', 'role': 'user', 'text': '较早的消息'},
          ],
        };
      }
      if (q['mode'] == 'process') {
        return {
          'rows': [
            {'key': 'step', 'kind': '命令', 'text': 'flutter test'},
          ],
        };
      }
      return {
        if (deep) ...{
          'connected': true,
          'modelCatalogIdentity': 'catalog-identity',
          'draftAccountIdentity': account,
          'capabilities': {'send': true, 'models': true},
          'session': {
            'id': id,
            'cwd': '/demo/Atlas',
            'runtimeKnown': true,
            'connectionState': 'ready',
            'status': active ? 'active' : 'idle',
            'model': 'DeepSeek',
            'effort': 'high',
            'requests': [
              if (question)
                {
                  'id': 'question',
                  'needsInput': true,
                  'input': {
                    'questions': [
                      {
                        'id': 'q1',
                        'question': '使用哪种模式？',
                        'options': [
                          {'label': '默认'},
                        ],
                      },
                    ],
                  },
                },
              if (approval)
                {
                  'id': 'req',
                  'needsInput': false,
                  'tool': 'shell',
                  'input': {'reason': 'test'},
                },
            ],
          },
        } else
          'meta': {
            'id': id,
            'cwd': '/demo/Atlas',
            'draftAccountIdentity': account,
            'connected': true,
            'model': deep ? 'DeepSeek' : 'GPT-5',
            'effort': 'high',
            'modelVersion': version,
            'requests': [
              if (approval)
                {
                  'id': 'req',
                  'supported': true,
                  'method': 'item/commandExecution/requestApproval',
                  'params': {'command': 'flutter test'},
                },
            ],
            'approvalVersions': [
              if (approval) {'id': 'req', 'version': version},
            ],
            'status': active ? 'active' : 'idle',
            'stopVersion': version,
            'liveActivity': {'turnId': 't'},
            'access': {
              'canSend': true,
              'canEditMessages': true,
              'canInterrupt': true,
              'canApprove': true,
              'canChangeModel': true,
            },
            'capabilities': {'send': true, 'models': true, 'stop': true},
          },
        'rows': List<Json>.of(messages),
        'before': 'older-key',
      };
    }
    throw StateError(path);
  }

  Json _notificationData() => {
    'revision': notificationRevision,
    'flags': Map<String, bool>.of(notificationFlags),
    'channels': [
      for (final row in notificationChannels) Map<String, dynamic>.of(row),
    ],
  };
}
