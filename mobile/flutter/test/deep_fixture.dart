import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/attachments.dart';
import 'project_fixture.dart';
import 'reply_fixture.dart';

class DeepFixture extends ReplyFixture {
  static final imageId = 'c' * 64;
  bool attachments = true, disabled = false, changeSkill = false;
  String accessLabel = '仅供审阅';
  Json accessFlags = {};
  int goalRevision = 3;
  String jobTitle = '编译调试包';
  bool runningJob = true;
  final List<String> reads = [];
  void deepSample() {
    content = base64Decode(samplePng);
    messages.first['attachments'] = [
      {'type': 'image', 'desktopId': imageId, 'name': '界面示意图.png'},
    ];
  }

  @override
  Future<Json> upload(String path, Uint8List data) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    if (!uri.path.endsWith('/deepseek/uploads')) {
      return super.upload(path, data);
    }
    posted.add(path);
    content = Uint8List.fromList(data);
    final receipt = uploads[q['id']!] = {
      'id': q['id'],
      'size': data.length,
      'name': q['name'],
      'image': imageType(data),
    };
    if (lostUpload) throw TimeoutException('lost');
    return badReceipt ? {...receipt, 'image': null} : receipt;
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    if (!path.contains('/deepseek/')) return super.request(path, body);
    final uri = Uri.parse(path), op = uri.pathSegments.last;
    if (body == null) reads.add(path);
    if (op == 'catalog' && uri.queryParameters['section'] == 'plugins') {
      return {
        'capabilities': {'skills': true},
        'skills': [
          {
            'kind': 'skill',
            'id': 'review',
            'name': 'review',
            'description': '分析代码改动与回归风险',
            'provider': changeSkill ? 'other' : 'local',
            'selectable': !disabled,
          },
          {
            'kind': 'plugin',
            'id': 'installed:debug',
            'name': 'debug',
            'selectable': false,
          },
          {
            'kind': 'skill',
            'id': 'internal',
            'name': 'internal',
            'selectable': false,
          },
        ],
      };
    }
    if (op == 'tasks' && body == null) {
      final job = {
        'id': 'job:build',
        'title': jobTitle,
        'kind': 'background',
        'status': runningJob ? 'running' : 'killed',
        'cancellable': runningJob,
        'expandable': true,
      };
      if (uri.queryParameters['id'] == job['id']) {
        return {
          'task': job,
          'detail': {'text': 'Building Atlas…', 'truncated': true},
        };
      }
      return {
        'tasks': [
          job,
          {
            'id': 'child:test',
            'title': '核对测试结果',
            'kind': 'subagent',
            'status': 'idle',
            'cancellable': false,
          },
        ],
      };
    }
    if (op == 'access' && body == null) {
      return {
        'mode': permission,
        'modes': ['ask', 'audit'],
        'options': [
          {'value': 'ask', 'label': '每次询问'},
          {
            'value': 'audit',
            'label': {'zh-CN': accessLabel},
            ...accessFlags,
          },
        ],
      };
    }
    if (body != null &&
        ['access', 'goal', 'compact', 'send', 'stop-task'].contains(op)) {
      writes.add(path);
      bodies.add(body);
      if (lose) throw TimeoutException('lost');
      if (op == 'stop-task' && !wrong) runningJob = false;
      if (op == 'access') permission = body['mode'];
      return {
        'status': wrong
            ? 'unknown'
            : body['mode'] == 'queue'
            ? 'queued'
            : 'accepted',
        if (op == 'access') 'mode': permission,
      };
    }
    final wire = await super.request(path, body);
    if (op == 'sync' && wire['session'] != null) {
      wire['sourceVersion'] = version;
      wire['capabilities'] = {
        ...obj(wire['capabilities']),
        'attachments': attachments,
        'permissions': true,
        'tasks': true,
        'goal': true,
        'goalEdit': true,
        'goalPause': goalStatus == 'active',
        'goalPauseStops': true,
        'goalResume': goalStatus == 'paused',
        'compact': !active,
        'plan': planEnabled,
        'skills': skillsEnabled,
        'queue': true,
        'steer': !restricted,
      };
      wire['session'] = {
        ...obj(wire['session']),
        'collaborationMode': mode,
        'permissionMode': permission,
        'permissionLabel': permission == 'ask' ? '每次询问' : accessLabel,
        if (goalStatus.isNotEmpty)
          'goal': {
            'goalId': 'original',
            'revision': goalRevision,
            'status': goalStatus,
            'objective': '核对移动端布局',
          },
      };
      wire['rows'] = [
        for (final item in rows(wire['rows']))
          {
            ...item,
            'version': version,
            'turnId': turn,
            'turnStatus': active ? 'inProgress' : 'completed',
          },
      ];
    }
    return wire;
  }
}
