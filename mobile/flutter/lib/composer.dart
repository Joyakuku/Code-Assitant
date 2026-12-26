import 'dart:convert';
import 'dart:math';
import 'gateway.dart';
import 'deepseek.dart';
import 'transport.dart';

const permissionNames = {
  'ask': '按需询问',
  'auto-review': '自动审查',
  'full-access': '完全访问',
  'custom': '自定义权限',
};
const goalNames = {
  'active': '进行中',
  'paused': '已暂停',
  'blocked': '受阻',
  'usageLimited': '用量受限',
  'budgetLimited': '预算受限',
  'complete': '已完成',
};
const commandLabels = {
  'create': '创建目标',
  'edit': '编辑目标',
  'pause': '暂停目标',
  'resume': '继续目标',
  'cancel': '取消目标',
  'compact': '压缩上下文',
};

extension ComposerAccess on Snapshot {
  bool get rootWriter =>
      !deep &&
      writable &&
      meta['attachedParent'] == null &&
      meta['connecting'] != true &&
      meta['temporary'] != true;
  bool get supportsPlan => deep
      ? deepControl &&
            caps['plan'] == true &&
            ['default', 'plan'].contains(meta['collaborationMode'])
      : rootWriter && access['canUseModes'] == true && caps['plan'] != false;
  bool get supportsSkills => deep
      ? deepControl && caps['skills'] == true
      : rootWriter &&
            access['canSelectSkills'] == true &&
            caps['skills'] != false;
  bool get canPermissions => deep
      ? deepControl &&
            canSend &&
            caps['permissions'] == true &&
            str(meta['permissionMode']).isNotEmpty
      : rootWriter &&
            chat.entry.host == 'local' &&
            canSend &&
            access['canChangePermissions'] == true &&
            (meta['linuxPermissionChecks'] == true ||
                access['runtime'] == 'cli' &&
                    meta['cliPermissionChecks'] == true) &&
            ['desktop', 'cli'].contains(access['runtime']) &&
            permissionNames.containsKey(meta['permissionMode']);
  bool get canCommand =>
      rootWriter &&
      chat.entry.host == 'local' &&
      RegExp(r'^[a-f0-9]{24}$').hasMatch(str(meta['composerVersion'])) &&
      meta['requests'] is List &&
      (meta['requests'] as List).isEmpty &&
      ['idle', 'active'].contains(meta['status']);
  Json get goal => obj(meta['goal']);
  String get goalState => str(goal['status']);
  bool get canGoal => deep
      ? deepGoal
      : canCommand &&
            access['canUseGoal'] == true &&
            meta['goalRuntimeAvailable'] == true &&
            (meta['goal'] == null ||
                goalNames.containsKey(goalState) &&
                    str(goal['objective']).trim().isNotEmpty);
  List<String> get commands {
    if (deep) return deepCommands;
    final result = <String>[];
    if (canGoal) {
      if (goalState.isEmpty || goalState == 'complete') {
        if (canSend) result.add('create');
      } else {
        if ([
          'active',
          'blocked',
          'usageLimited',
          'budgetLimited',
        ].contains(goalState)) {
          result.add('pause');
        }
        if (canSend && ['paused', 'usageLimited'].contains(goalState)) {
          result.add('resume');
        }
        if (goalState == 'paused') result.add('edit');
        result.add('cancel');
      }
    }
    if (canCommand && idle && caps['compact'] == true) result.add('compact');
    return result;
  }

  ContextUsage? get contextUsage {
    final usage = obj(meta['contextUsage']);
    final used = usage['usedTokens'], limit = usage['contextWindow'];
    if (used is! int || used < 0) return null;
    return ContextUsage(
      used,
      limit is int && limit > 0 ? limit : null,
      usage['cached'] == true,
    );
  }

  String get contextSummary => contextUsage?.summary ?? '';
}

class ContextUsage {
  const ContextUsage(this.used, this.limit, this.cached);
  final int used;
  final int? limit;
  final bool cached;

  double? get fraction => limit == null ? null : used / limit!;
  String get count => limit == null ? '$used tokens' : '$used / $limit tokens';
  String get summary =>
      '${cached ? '上次记录 · ' : ''}$count${fraction == null ? '' : '（${(fraction! * 100).round()}%）'}';
}

class Skill {
  Skill(this.id, this.name, [this.description = '']) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(id) || name.trim().isEmpty) {
      throw StateError('技能标识或名称无效');
    }
  }
  factory Skill.parse(Json row) => Skill(
    str(row['id']),
    str(row['displayName']).trim().isEmpty
        ? str(row['name'])
        : str(row['displayName']),
    str(row['description']),
  );
  final String id, name, description;
}

class Composition {
  Composition({this.mode, Iterable<Skill> selected = const []})
    : skills = List.unmodifiable(selected) {
    if (![null, 'default', 'plan'].contains(mode) ||
        skills.length > 8 ||
        ids.toSet().length != skills.length) {
      throw StateError('草稿模式或技能无效');
    }
  }
  final String? mode;
  final List<Skill> skills;
  List<String> get ids => skills.map((s) => s.id).toList();
  factory Composition.restore(String? value) {
    if (value == null) return Composition();
    final data = jsonDecode(value) as Json;
    return Composition(
      mode: data['mode'],
      selected: (data['skills'] as List).map((row) => Skill.parse(row as Json)),
    );
  }
  String? get encoded => mode == null && skills.isEmpty
      ? null
      : jsonEncode({
          'mode': mode,
          'skills': [
            for (final s in skills) {'id': s.id, 'name': s.name},
          ],
        });
  bool plan(Snapshot s) =>
      (mode ?? (s.supportsPlan ? s.meta['collaborationMode'] : null)) == 'plan';
  bool available(Snapshot s) =>
      (skills.isEmpty || s.supportsSkills) && (!plan(s) || s.supportsPlan);
}

class SkillPage {
  SkillPage(Json data, this.offset, List<String> ids) {
    final count = data['total'];
    if (data['kind'] != 'skills' ||
        data['limit'] != 20 ||
        data['offset'] != offset ||
        count is! int ||
        count < 0 ||
        data['skills'] is! List ||
        data['selectedSkills'] is! List ||
        (data['skills'] as List).length != min(20, max(0, count - offset)) ||
        (data['selectedSkills'] as List).length > ids.length) {
      throw StateError('技能目录不完整');
    }
    total = count;
    cached = data['cache'] != null && obj(data['cache'])['state'] != 'fresh';
    List<Skill> parse(String key) {
      final list = (data[key] as List)
          .map((r) => Skill.parse(r as Json))
          .toList();
      if (list.map((s) => s.id).toSet().length != list.length) {
        throw StateError('技能目录重复');
      }
      return list;
    }

    items = parse('skills');
    selected = parse('selectedSkills');
    if (selected.any((s) => !ids.contains(s.id))) throw StateError('技能选择已变化');
  }
  final int offset;
  late final int total;
  late final bool cached;
  late final List<Skill> items, selected;
}

Future<SkillPage> readSkills(
  Transport io,
  Snapshot s,
  List<String> ids, {
  String query = '',
  int offset = 0,
  bool refresh = false,
}) async {
  if (!s.supportsSkills ||
      query.length > 200 ||
      offset < 0 ||
      offset % 20 != 0 ||
      ids.length > 8 ||
      ids.toSet().length != ids.length ||
      ids.any((id) => !RegExp(r'^[a-f0-9]{64}$').hasMatch(id))) {
    throw StateError('技能查询无效');
  }
  if (s.deep) {
    final catalog = await io.request(
      "${s.chat.route('catalog')}&section=plugins",
    );
    return SkillPage(deepSkills(catalog, ids, query, offset), offset, ids);
  }
  final path =
      "${s.chat.route('catalog')}&kind=skills&q=${encode(query)}&offset=$offset&limit=20"
      "${ids.map((id) => '&id=$id').join()}${refresh ? '&refresh=true' : ''}";
  return SkillPage(await io.request(path), offset, ids);
}

class PermissionCatalog {
  PermissionCatalog(Snapshot s, Json wire)
    : current = str(wire[s.deep ? 'mode' : 'current']) {
    final list = rows(wire['options']);
    if (!s.canPermissions ||
        current != s.meta['permissionMode'] ||
        list.isEmpty ||
        list.length > (s.deep ? 32 : 3) ||
        list.length != (wire['options'] as List).length) {
      throw StateError('权限已变化');
    }
    for (final row in list) {
      if (s.deep) {
        final key = str(row['value']);
        if (key.isEmpty ||
            key.length > 128 ||
            options.containsKey(key) ||
            wire['modes'] is! List ||
            !(wire['modes'] as List).contains(key)) {
          throw StateError('原生权限目录已变化');
        }
        labels[key] = permissionLabel(row);
        final enabled =
            (!row.containsKey('disabled') || row['disabled'] == false) &&
            (!row.containsKey('available') || row['available'] == true);
        options[key] = enabled ? '' : '当前环境不可用';
        continue;
      }
      final key = str(row['preset']);
      if (!permissionNames.containsKey(key) ||
          key == 'custom' ||
          options.containsKey(key) ||
          row['available'] is! bool ||
          row['reason'] != null && row['reason'] is! String) {
        throw StateError('权限选项无效');
      }
      final reason = str(row['reason']);
      options[key] = reason.isNotEmpty
          ? reason
          : row['available'] == true
          ? ''
          : '当前环境不可用';
    }
  }
  final labels = <String, String>{};
  String label(String key) => labels[key] ?? permissionNames[key] ?? key;
  final String current;
  final options = <String, String>{};
  bool allows(String preset) => current != preset && options[preset] == '';
}

bool validPlanResponse(Json reply) {
  final action = reply['action'];
  if (action == 'revise') {
    final text = str(reply['text']);
    return reply.length == 2 && text.trim().isNotEmpty && text.length <= 20000;
  }
  final plan = str(reply['planContent']);
  return action == 'implement' &&
      (reply.length == 1 ||
          reply.length == 2 && plan.trim().isNotEmpty && plan.length <= 99000);
}

bool commandReceipt(Json result, String action, String id, String chat) {
  final status = switch (action) {
    'compact' => 'accepted',
    'cancel' => 'cancelled',
    'pause' || 'edit' => 'paused',
    'create' || 'resume' => 'active',
    _ => null,
  };
  return status != null &&
      result['id'] == id &&
      result['sessionId'] == chat &&
      result['status'] == status &&
      (action == 'compact' || result['confirmed'] == true);
}
