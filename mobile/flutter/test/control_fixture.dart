import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'file_fixture.dart';
import 'fixture.dart';

class ControlFixture extends FileFixture {
  static const child = '33333333-3333-4333-8333-333333333333';
  final agents = <Json>[
    {
      'id': child,
      'parentId': first,
      'nickname': '审查助手',
      'title': '排查分支切换时的竞态',
      'role': '审阅',
    },
    {
      'id': '44444444-4444-4444-8444-444444444444',
      'parentId': child,
      'title': '核对列表刷新顺序',
    },
    {
      'id': '55555555-5555-4555-8555-555555555555',
      'parentId': first,
      'title': '检查回归测试覆盖范围',
      'archived': true,
    },
  ];
  bool taskAccess = false;
  bool linuxChecks = true, cliChecks = false;
  String toolOutput = 'lib/projects.dart · refreshList()';
  Completer<void>? taskBarrier;
  bool cached = false,
      denied = false,
      wrong = false,
      skillsEnabled = true,
      stale = false,
      planEnabled = true;
  String mode = 'default',
      permission = 'ask',
      runtime = 'desktop',
      commandVersion = '2' * 24;
  String proposal = '', goalStatus = '', goalText = '';
  Completer<void>? catalogBarrier;
  String turn = 't', phase = 'tool', receiptStatus = 'notFound';
  bool wrongAccount = false, staleTurn = false, restricted = false;
  int sequence = 1;
  final queued = <Json>[], unknown = <Json>[], desktop = <Json>[];
  void populate() {
    for (final (i, text) in ['先补一条乱序返回的回归测试', '再检查浅色和深色主题', '核对构建日志'].indexed) {
      (i == 2 ? unknown : queued).add({
        'text': text,
        'id': '10000000-0000-4000-8000-00000000000$i',
        'status': i == 2 ? 'unknown' : 'queued',
        'attachments': <String>[],
      });
    }
    desktop.add({
      'text': '整理发布说明',
      'id': 'native',
      'attachments': ['说明.md'],
    });
  }

  final catalog = <Json>[
    for (int i = 0; i < 23; i++)
      {
        'id': i.toRadixString(16).padLeft(64, '0'),
        'name': i == 0
            ? '代码审查'
            : i == 1
            ? '测试用例'
            : '项目技能 $i',
        'description': i == 0
            ? '核对代码改动与回归风险'
            : i == 1
            ? '根据功能变更补充自动化验证'
            : '当前项目可用的技能',
      },
  ];
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path),
        op = uri.pathSegments.last,
        q = uri.queryParameters;
    if (path == '/api/session-transfers/summary' && body == null) {
      calls.add(path);
      return {
        'sessionCount': 3,
        'totalBytes': 32768,
        'totalReusedBytes': 16384,
      };
    }
    if (op == 'subagents' && body == null) {
      calls.add(path);
      if (q['id'] == null) return {'agents': agents};
      await taskBarrier?.future;
      return {
        'id': wrong ? 'wrong' : q['id'],
        'saved': true,
        'historyComplete': true,
        'turns': [
          {
            'status': 'completed',
            'messages': [
              {'role': 'user', 'text': '检查切换分支时的请求顺序，给出最小改动建议。'},
              {'role': 'tool', 'name': '搜索项目', 'output': toolOutput},
              {
                'role': 'assistant',
                'text': '旧请求比新请求晚返回时，列表会被覆盖。建议在更新界面前核对请求序号。',
              },
            ],
          },
        ],
      };
    }
    if (op == 'tasks' && body == null) {
      calls.add(path);
      return {
        'tasks': [
          {
            'id': 'job:1&branch=2',
            'title': '编译调试包',
            'kind': 'background',
            'status': 'running',
          },
          {
            'id': 'child:a',
            'title': '检查项目',
            'kind': 'subagent',
            'status': 'idle',
          },
        ],
      };
    }
    if (op == 'send' && body != null) {
      writes.add(path);
      bodies.add(body);
      final queue = body['mode'] == 'queue';
      if (queue) {
        queued.add({
          'id': body['id'],
          'text': body['text'],
          'status': 'queued',
          'attachments': <String>[],
        });
        sequence++;
      }
      if (lose) throw TimeoutException('lost');
      return {'id': body['id'], 'status': queue ? 'queued' : 'accepted'};
    }
    if (op == 'message-management') {
      calls.add(path);
      if (body != null) {
        writes.add(path);
        bodies.add(body);
        final id = body['id'];
        switch (body['action']) {
          case 'reorder':
            final order = body['ids'] as List<String>;
            queued.sort(
              (a, b) =>
                  order.indexOf(a['id']).compareTo(order.indexOf(b['id'])),
            );
          case 'edit':
            final entry = queued.firstWhere((e) => e['id'] == id);
            entry['text'] = body['text'];
            entry['editId'] = body['editId'];
          case 'withdraw':
            queued.removeWhere((e) => e['id'] == id);
          case 'ignore':
            unknown.removeWhere((e) => e['id'] == id);
        }
        sequence++;
        if (lose) throw TimeoutException('lost');
      }
      return {
        'version': sequence.toRadixString(16).padLeft(64, '0'),
        'draftAccountIdentity': wrongAccount ? 'x' : account,
        'capabilities': {
          'edit': !restricted,
          'reorder': !restricted,
          'withdraw': !restricted,
        },
        'queue': queued,
        'unknown': unknown,
        'nativeQueue': desktop,
        'receipts': [
          if (q['id'] != null)
            {'id': wrong ? 'other' : q['id'], 'status': receiptStatus},
        ],
      };
    }
    if (op == 'catalog' && q['kind'] == 'skills') {
      calls.add(path);
      await catalogBarrier?.future;
      final ids = uri.queryParametersAll['id'] ?? [];
      final offset = int.parse(q['offset']!);
      final page = catalog
          .where((e) => e['name'].contains(q['q'] ?? ''))
          .toList();
      return {
        'kind': 'skills',
        'limit': 20,
        'offset': offset,
        'total': page.length,
        'cache': {'state': cached ? 'stale' : 'fresh'},
        'skills': page.skip(offset).take(20).toList(),
        'selectedSkills': stale
            ? []
            : catalog.where((v) => ids.contains(v['id'])).toList(),
      };
    }
    if (op == 'permissions' && body == null) {
      calls.add(path);
      return {
        'current': permission,
        'options': [
          {'preset': 'ask', 'available': true},
          {
            'preset': 'auto-review',
            'available': true,
            if (denied) 'reason': '当前策略禁止',
          },
          {'preset': 'full-access', 'available': true},
        ],
      };
    }
    if (body != null && ['permissions', 'composer-action'].contains(op)) {
      writes.add(path);
      bodies.add(body);
      if (lose) throw TimeoutException('lost');
      if (op == 'permissions') {
        permission = body['preset'];
        return {
          'applied': true,
          'confirmed': !wrong,
          'permissionMode': permission,
        };
      }
      final action = body['action'];
      final status = switch (action) {
        'compact' => 'accepted',
        'cancel' => 'cancelled',
        'pause' || 'edit' => 'paused',
        _ => 'active',
      };
      if (action != 'compact') {
        goalStatus = action == 'cancel' ? '' : status;
        if (['create', 'edit'].contains(action)) goalText = body['objective'];
      }
      return {
        'status': status,
        'confirmed': true,
        'id': wrong ? 'other' : body['id'],
        'sessionId': uri.pathSegments[2],
      };
    }
    final data = await super.request(path, body);
    if (op == 'sync' && data['session'] != null && taskAccess) {
      data['capabilities'] = {...obj(data['capabilities']), 'tasks': true};
    }
    if (op == 'delivery' && body == null) data['status'] = receiptStatus;
    if (op == 'sync' && data['meta'] != null) {
      final meta = <String, dynamic>{...obj(data['meta'])};
      data['meta'] = meta;
      meta['access'] = <String, dynamic>{
        ...obj(meta['access']),
        'canUseModes': planEnabled,
        'canSelectSkills': skillsEnabled,
        'canUseGoal': true,
        'canChangePermissions': true,
        'runtime': runtime,
      };
      obj(
        meta['capabilities'],
      ).addAll(<String, bool>{'plan': true, 'skills': true, 'compact': true});
      meta.addAll({
        'collaborationMode': mode,
        if (linuxChecks) 'linuxPermissionChecks': true,
        if (cliChecks) 'cliPermissionChecks': true,
        'permissionMode': permission,
        'composerVersion': commandVersion,
        'goalRuntimeAvailable': true,
        'contextUsage': {'usedTokens': 16000, 'contextWindow': 128000},
        if (goalStatus.isNotEmpty)
          'goal': {'status': goalStatus, 'objective': goalText},
      });
      if (active) {
        meta['liveActivity'] = {'turnId': turn, 'phase': phase};
        final entries = rows(data['rows']);
        entries.last = {
          ...entries.last,
          'turnId': staleTurn ? 'stale' : turn,
          'turnStatus': 'inProgress',
        };
        data['rows'] = entries;
      }
      if (proposal.isNotEmpty) {
        meta['requests'] = [
          {
            'id': 'plan:$version',
            'method': 'item/plan/requestImplementation',
            'supported': true,
            'params': {'turnId': 'turn-1', 'planContent': proposal},
          },
        ];
        meta['approvalVersions'] = [
          {'id': 'plan:$version', 'version': version},
        ];
      }
    }
    return data;
  }
}
