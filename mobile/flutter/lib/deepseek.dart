import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'gateway.dart';
import 'transport.dart';

extension DeepControls on Snapshot {
  bool get deepControl =>
      deep &&
      writable &&
      meta['connectionState'] == 'ready' &&
      meta['requests'] is List &&
      (meta['requests'] as List).isEmpty &&
      meta['attachedParent'] == null &&
      (active || idle);

  bool get deepGoal => deepControl && caps['goal'] == true;
  List<String> get deepCommands {
    final current = obj(meta['goal']);
    final state = current['status'];
    final revision = current['revision'];
    final identified =
        str(current['goalId']).isNotEmpty &&
        (revision is int && revision >= 0 || str(revision).isNotEmpty) &&
        str(current['objective']).trim().isNotEmpty;
    final start = canSend && meta['collaborationMode'] == 'default';
    return [
      if (deepControl && idle && caps['compact'] == true) 'compact',
      if (deepGoal && start && (meta['goal'] == null || state == 'complete'))
        'create',
      if (deepGoal &&
          identified &&
          ['active', 'paused', 'blocked'].contains(state)) ...[
        if (state == 'active' && caps['goalPause'] == true) 'pause',
        if (state != 'active' && caps['goalEdit'] == true && idle) 'edit',
        if (state != 'active' && caps['goalResume'] == true && start) 'resume',
        'cancel',
      ],
    ];
  }

  ({String path, Json body}) deepCommand(
    String op,
    String objective,
    String id,
  ) {
    if (!deepCommands.contains(op)) throw StateError('目标已变化');
    final target = obj(meta['goal']);
    final operation = op == 'cancel' ? 'clear' : op;
    final endpoint = switch (op) {
      'compact' => 'compact',
      'create' => 'send',
      _ => 'goal',
    };
    return (
      path: chat.entry.base(endpoint),
      body: {
        'id': id,
        'sessionId': chat.id,
        if (op == 'create') ...{
          'mode': 'send',
          'workMode': 'goal',
          'text': objective,
        } else if (op != 'compact') ...{
          'operation': operation,
          if (op == 'edit') 'objective': objective,
          'expected': {
            'goalId': target['goalId'],
            'revision': target['revision'],
          },
        },
      },
    );
  }
}

// The shared picker keeps opaque IDs in drafts. Native names are sent only
// after the current session catalog proves the same name is still invocable.
Json deepSkills(Json data, List<String> selected, String query, int offset) {
  final list = rows(data['skills']);
  if (obj(data['capabilities'])['skills'] != true ||
      data['skills'] is! List ||
      list.length != (data['skills'] as List).length) {
    throw StateError('技能目录不可用');
  }
  final all = <Json>[], seen = <String>{};
  for (final item in list) {
    if (item['kind'] != 'skill') continue;
    final name = str(item['name']);
    if (name != item['id'] ||
        name.trim().isEmpty ||
        name.length > 512 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(name) ||
        !seen.add(name)) {
      throw StateError('技能名称或来源不明确');
    }
    if (item['selectable'] != true) continue;
    all.add({
      'id': sha256
          .convert(utf8.encode(jsonEncode([name, item['provider']])))
          .toString(),
      'name': name,
      'description': str(item['description']),
    });
  }
  final matches = all
      .where(
        (e) => '${e['name']} ${e['description']}'.toLowerCase().contains(
          query.toLowerCase(),
        ),
      )
      .toList();
  return {
    'kind': 'skills',
    'offset': offset,
    'limit': 20,
    'total': matches.length,
    'skills': matches.skip(offset).take(20).toList(),
    'selectedSkills': all.where((e) => selected.contains(e['id'])).toList(),
  };
}

String permissionLabel(Json option) {
  for (final field in ['label', 'name']) {
    final value = option[field];
    for (final text in [
      value,
      obj(value)['zh-CN'],
      obj(value)['zh'],
      obj(value)['en'],
    ]) {
      if (str(text).trim().isNotEmpty) return str(text);
    }
  }
  return str(option['value']);
}
