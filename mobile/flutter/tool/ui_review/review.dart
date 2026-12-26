// Test entry only. The app, projections and controls come from lib. Every
// request, update, draft and offline frame stays inside the fixture.
import 'dart:async';
import 'dart:convert';

import 'package:code_assistant/main.dart' show AssistantApp;
import 'package:code_assistant/offline_process.dart' show processFingerprint;
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../test/archive_fixture.dart';
import '../../test/control_fixture.dart';
import '../../test/fixture.dart';

enum ReviewMode {
  idle,
  single,
  batch,
  cycle,
  long;

  bool get dynamicTurn => this != idle && this != long;
}

const reviewTitle = '升级后的目录权限';
const question = '升级后为什么打不开数据目录？';
const firstProgress = '我会检查首次安装、升级和登录启动三个入口。';
const followup = '不要改已有权限。';
const secondProgress = '会保留已有权限，只核对 `mkdir` 的调用。';
const lastFollowup = '也看一下回归测试。';
const finalText =
    '三个入口都已核对，详见 [目录权限方案](docs/access.md)。\n\n'
    '**保留已有权限。** 新建目录归当前用户，验证步骤见 [检查记录](tests/upgrade.md#L419)。';
const nextQuestion = '请让几个助手分别核对三个入口。';
const reviewDraft = '保留这段草稿，回来继续核对启动日志。';
const _start = 1800000000000;
const _finish = _start + 1169000;
const _states = {
  'started': '已启动子智能体',
  'interacted': '与子智能体协作',
  'interrupted': '子智能体已停止',
  'completed': '子智能体已完成',
};

class ReviewFixture extends ArchiveFixture {
  ReviewFixture(this.scene, {String goal = 'active'}) {
    active = scene.dynamicTurn;
    sessionRunning = active;
    turn = 'review-next';
    taskAccess = true;
    notificationService = false;
    goalStatus = goal;
    goalText = '核对三个启动入口的目录权限，保留已有数据并补全回归测试。';
    agents
      ..clear()
      ..addAll([
        for (final (id, name) in const [
          (ControlFixture.child, '安装检查'),
          ('44444444-4444-4444-8444-444444444444', '登录启动'),
          ('66666666-6666-4666-8666-666666666666', '回归测试'),
        ])
          {
            'id': id,
            'parentId': first,
            'nickname': name,
            'title': name,
            'role': '审阅',
          },
      ]);
    _steps();
    final processKey = 'process-${'b' * 24}';
    final answer = scene == ReviewMode.long
        ? [
            for (var i = 1; i <= 64; i++)
              '第 $i 项检查\n\n核对安装、覆盖升级与登录启动时的目录所有者，确认已有数据仍然可以读取。',
            finalText,
          ].join('\n\n')
        : finalText;
    messages
      ..clear()
      ..addAll([
        _row(0, {
          'role': 'user',
          'kind': 'userMessage',
          'originalQuestion': true,
          'text': question,
        }),
        _row(1, {
          'role': 'assistant',
          'kind': 'agentMessage',
          'phase': 'commentary',
          'text': firstProgress,
        }),
        _row(2, {
          'key': processKey,
          'role': 'activity',
          'kind': 'processPage',
          'processCursor': processKey,
          'processCount': steps.length,
          'title': '执行过程',
          'processAlert': 'failed',
          'processStats': {'commands': 6, 'searches': 2, 'images': 2},
          'version': processFingerprint(steps),
        }),
        _steer(3, followup),
        _row(4, {
          'role': 'assistant',
          'kind': 'agentMessage',
          'phase': 'commentary',
          'text': secondProgress,
        }),
        _steer(5, lastFollowup),
        _row(6, {
          'role': 'assistant',
          'kind': 'agentMessage',
          'phase': 'final_answer',
          'text': answer,
        }),
        _row(7, {
          'role': 'fileChanges',
          'kind': 'fileChanges',
          'text': '',
          'fileSummary': {
            'basis': 'recorded',
            'count': 3,
            'added': 46,
            'removed': 2,
            'files': [
              {'path': 'docs/access.md', 'added': 27, 'removed': 0},
              {'path': 'tests/upgrade.md', 'added': 17, 'removed': 2},
              {'path': 'CHANGELOG.md', 'added': 2, 'removed': 0},
            ],
          },
        }),
        if (active)
          _row(8, {
            'role': 'user',
            'kind': 'userMessage',
            'originalQuestion': true,
            'text': nextQuestion,
          }, live: true),
      ]);
    content = utf8.encode(
      [
        '# 升级检查',
        for (var i = 2; i < 419; i++) '检查项 $i',
        '第 419 行，已有权限保持不变。',
      ].join('\n'),
    );
  }

  final ReviewMode scene;
  final steps = <Json>[];
  String _key(int i) => "${'c' * 24}-$i";
  Json _row(int i, Json fields, {bool live = false}) => {
    'key': _key(i),
    'turnId': live ? turn : 'review-first',
    'turnStartedAt': live ? _finish + 1000 : _start,
    if (!live) 'turnCompletedAt': _finish,
    'turnStatus': live ? 'inProgress' : 'completed',
    'order': i,
    'truncated': false,
    'version': (400 + i).toRadixString(16).padLeft(24, '0'),
    ...fields,
  };
  Json _steer(int i, String text) => _row(i, {
    'role': 'user',
    'kind': 'steeringUserMessage',
    'status': 'accepted',
    'originalQuestion': false,
    'text': text,
  });

  void _steps() {
    void add(Json fields) {
      final key = "${'a' * 24}-${steps.length}";
      steps.add(
        _row(100 + steps.length, {
          'role': 'activity',
          'key': key,
          'detailCursor': key,
          ...fields,
        }),
      );
    }

    const checks = [
      ('rg -n "mkdir" bridge', '找到 3 个初始化入口'),
      ('git status --short', ' M bridge/app/desktop.py'),
      ('python -m unittest test_permissions', '旧版本在升级后保留了管理员身份。'),
      ('git diff --stat', '2 files changed, 14 insertions'),
      ('python -m unittest test_permissions', '3 tests passed'),
      ('python -m unittest test_startup', '6 tests passed'),
      ('目录所有权与用户权限', '已核对文件权限说明'),
      ('登录启动的运行用户', '已核对启动身份'),
    ];
    for (final (i, (command, result)) in checks.indexed) {
      add({
        'kind': i < 6 ? 'commandExecution' : 'webSearch',
        'title': i < 6 ? '运行命令' : '网页搜索',
        'status': i == 2 ? 'failed' : 'completed',
        'activityInputLength': command.runes.length,
        'activityOutputOffset': command.runes.length + 2,
        'text': '$command\n\n$result',
      });
    }
    add({'kind': 'contextCompaction', 'text': '较早的对话已压缩，为后续消息腾出空间。'});
    for (final name in ['首次安装', '升级覆盖']) {
      add({'kind': 'imageView', 'title': '查看图像', 'text': '$name · 目录权限'});
    }
    add({
      'role': 'reasoning',
      'kind': 'reasoning',
      'text': '核对首次安装、升级和登录启动的回归覆盖。',
    });
  }

  @override
  Future<void> connect(String host, void Function(String) report) async {
    if (host != machine && host != Uri.parse(machine).host) {
      throw StateError('只能访问验收样例');
    }
    await super.connect(host, report);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    if (uri.hasAuthority || uri.hasScheme || !path.startsWith('/api/')) {
      throw StateError('只允许内存样例请求');
    }
    final sync = uri.path.endsWith('/sync');
    if (sync && q['mode'] == 'process') {
      calls.add(path);
      if (q['key'] != messages[2]['key'] ||
          q['prose'] != '1' ||
          q['before'] != null ||
          q['after'] != null) {
        throw StateError('样例步骤或分页游标已变化');
      }
      return {'separateProse': 1, 'rows': steps};
    }
    final data = await super.request(path, body);
    if (path == '/api/auth') data['sessionProse'] = 1;
    if (uri.path.endsWith('/workspace/preview') &&
        q['path'] == 'tests/upgrade.md') {
      data['text'] = utf8.decode(content);
    }
    for (final chat in rows(data['sessions'])) {
      if (chat['id'] == first) {
        chat['title'] = reviewTitle;
        chat['projectName'] = 'Code-Assitant';
      }
    }
    if (sync && q['prose'] == '1') data['separateProse'] = 1;
    if (sync && data['meta'] != null) {
      obj(data['meta']).addAll({
        'model': 'GPT-5.4',
        'effort': 'high',
        'permissionMode': permission,
      });
      // ControlFixture annotates the last row when active. Here the second
      // original question already establishes that separate in-progress turn.
      data['rows'] = List<Json>.of(messages);
      data['before'] = '';
      data['hasMore'] = false;
      if (q['mode'] == 'range') {
        final key = q['start'];
        if (key != q['end']) throw StateError('只支持单条样例消息核对');
        final match = messages.where((item) => item['key'] == key).toList();
        data['rows'] = match;
        data['range'] = {
          'start': key,
          'end': key,
          'complete': match.length == 1,
        };
      }
      // One verified project link and one plain path exercise both choices.
      // The grant only exists on the original answer in this synthetic chat.
      if (obj(data['meta'])['id'] == first &&
          rows(data['rows']).any((row) => row['key'] == _key(6))) {
        data['files'] = [
          {
            'id': 'host-${'d' * 64}',
            'name': 'upgrade.md',
            'reference': 'tests/upgrade.md#L419',
            'scope': 'host',
            'image': false,
            'path': '$cwd/tests/upgrade.md',
          },
        ];
      }
    }
    return data;
  }

  Future<void> publish(Workbench work, String state, List<int> members) async {
    if (!scene.dynamicTurn ||
        !work.connected ||
        work.suspended ||
        work.selected?.id != first ||
        work.entry?.codex != true ||
        !active) {
      return;
    }
    for (final index in members) {
      final agent = agents[index], i = messages.length;
      messages.add(
        _row(i, {
          'id': _key(i),
          'detailCursor': _key(i),
          'role': 'activity',
          'kind': 'subAgentActivity',
          'activityType': 'agent',
          'title': _states[state]!,
          'text': '',
          'agentEvent': {
            'event': state,
            'agents': [
              {'id': agent['id'], 'name': agent['nickname']},
            ],
          },
        }, live: true),
      );
    }
    // Go through the real history tracker and dock rather than injecting a chip.
    await work.refresh(directory: false);
  }
}

class ReviewSession {
  ReviewSession(this.fixture)
    : store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(fixture)],
      );
  final ReviewFixture fixture;
  final ProviderContainer store;
  final _timers = <Timer>[];
  Workbench get work => store.read(workbenchProvider);

  Future<void> start() async {
    await work.connect(machine);
    if (fixture.scene == ReviewMode.long) await work.edit(reviewDraft);
  }

  Widget app() =>
      UncontrolledProviderScope(container: store, child: const AssistantApp());

  void schedule() {
    if (_timers.isNotEmpty) return;
    final ticket = work.generation;
    void after(int second, String event, List<int> ids) {
      _timers.add(
        Timer(Duration(seconds: second), () {
          if (ticket == work.generation) {
            unawaited(fixture.publish(work, event, ids));
          }
        }),
      );
    }

    switch (fixture.scene) {
      case ReviewMode.single:
        after(2, 'completed', [0]);
      case ReviewMode.batch:
        after(2, 'completed', [1, 2]);
      case ReviewMode.cycle:
        after(3, 'started', [0]);
        after(7, 'interacted', [0]);
        after(11, 'interrupted', [0]);
        after(15, 'started', [1, 2]);
        after(19, 'completed', [1, 2]);
      case ReviewMode.long:
      case ReviewMode.idle:
        break;
    }
  }

  Future<void> close() async {
    for (final timer in _timers) {
      timer.cancel();
    }
    store.dispose();
    await fixture.events.close();
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const scene = String.fromEnvironment('UI_REVIEW', defaultValue: 'idle');
  const goal = String.fromEnvironment('UI_REVIEW_GOAL', defaultValue: 'active');
  final session = ReviewSession(
    ReviewFixture(ReviewMode.values.byName(scene), goal: goal),
  );
  await session.start();
  runApp(session.app());
  WidgetsBinding.instance.addPostFrameCallback((_) => session.schedule());
}
