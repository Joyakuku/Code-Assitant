import 'dart:convert';
import 'gateway.dart';
import 'transport.dart';
import 'workbench.dart';

part 'deep_session.dart';

enum SessionAction {
  resume('resume', '接续原会话'),
  pin('pin', '置顶'),
  rename('rename', '重命名'),
  project('organization', '移动到项目'),
  fork('message-action', '从答复新建分支'),
  archive('archive', '归档对话'),
  delete('delete', '永久删除');

  const SessionAction(this.route, this.label);
  final String route, label;

  bool allowed(Chat c) {
    final row = c.row, access = obj(row['access']);
    if (c.entry.deep) return _deepAllowed(c, this);
    if (this == resume ||
        row['readOnly'] == true ||
        row['access'] is! Json ||
        access['readOnly'] == true ||
        row['host'] != c.entry.host ||
        row['temporary'] == true ||
        row['available'] == false ||
        row['readable'] == false ||
        access['readable'] == false) {
      return false;
    }
    if (row['archived'] == true || row['archived'] == 1) {
      return this == archive && _canRestoreCodex(c);
    }
    if (this == pin) return row['bridgePinned'] is bool;
    if (this == rename) return access['canConfigure'] == true;
    if (this == project) return true;
    if (row['running'] == true ||
        [
          'active',
          'running',
          'inProgress',
          'waiting',
          'awaiting',
        ].contains(row['status'])) {
      return false;
    }
    return this != fork || access['canEditMessages'] == true;
  }
}

bool _canRestoreCodex(Chat chat) {
  final row = chat.row,
      access = obj(row['access']),
      caps = obj(row['capabilities']);
  if (!chat.entry.codex ||
      !_id.hasMatch(chat.id) ||
      row['archived'] != true ||
      access['readOnly'] != false ||
      chat.entry.wsl && !chat.entry.matchesWsl(row) ||
      row['readOnly'] != null && row['readOnly'] != false ||
      row['capabilities'] != null && row['capabilities'] is! Json ||
      caps.containsKey('unarchive') && caps['unarchive'] != true ||
      access.containsKey('canUnarchive') && access['canUnarchive'] != true ||
      row['attachedParent'] != null ||
      row['parentId'] != null ||
      row['attachedParentId'] != null ||
      [
        'sideChat',
        'orphanedSideChat',
        'running',
        'notFullyIdle',
        'awaitingResponse',
        'pending',
      ].any((key) => row[key] != null && row[key] != false) ||
      [
        'active',
        'running',
        'inProgress',
        'waiting',
        'awaiting',
      ].contains(row['status'])) {
    return false;
  }
  for (final name in ['queued', 'requests']) {
    final items = row[name];
    if (items != null && (items is! List || items.isNotEmpty)) return false;
  }
  return true;
}

final _id = RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$');
void _check(bool valid, [String message = '会话或权限已变化，请刷新后重试']) {
  if (!valid) throw StateError(message);
}

bool validTitle(String input, {bool deep = false}) =>
    (!deep ||
        (!RegExp(
              r'[\u200b\u200e\u200f\u202a-\u202e\u2060-\u2064\u2066-\u206f\ufeff]',
            ).hasMatch(input) &&
            input.trim().replaceAll(RegExp(r'\s+'), ' ') == input.trim())) &&
    input.trim().isNotEmpty &&
    input.trim().runes.length <= 120 &&
    !RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]').hasMatch(input);

String sessionLabel(SessionAction action, Chat c) =>
    action == SessionAction.pin && c.row['bridgePinned'] == true
    ? '取消置顶'
    : action == SessionAction.archive && c.row['archived'] == true
    ? '恢复对话'
    : action.label;

// Do not substitute the selected editor for the sidebar item. Pinning and
// renaming other conversations must never attach or activate their owner.
class SessionIntent {
  SessionIntent(this.w, this.chat, this.action, {this.sourceValid, this.source})
    : ticket = w.generation,
      _permit = w.writePermit,
      key = 'session-action:${jsonEncode([w.scope, chat.key])}';
  final Workbench w;
  final bool Function()? sourceValid;
  final Snapshot? source;
  final Chat chat;
  final SessionAction action;
  final int ticket;
  final Object? _permit;
  final String key;
  bool posted = false, consumed = false;
  Json? _preview;
  String _binding = '';
  List<Json> points = [];
  Json get preview => _preview ?? {};
  bool get current =>
      _permit != null &&
      _permit == w.writePermit &&
      w.entry == chat.entry &&
      w.generation == ticket &&
      sourceValid?.call() != false;
  Chat? branch;
  bool get deep => chat.entry.deep;
  String get path => chat.route(action.route);
  // A rejection can arrive after the final preflight, including on the
  // mutation itself. Withdraw only the matching reader. Do not acknowledge
  // or repeat a posted operation whose receipt has not been verified.
  Future<T> _checked<T>(Future<T> operation, {String? memberId}) async {
    try {
      return await operation;
    } on GatewayHttpFailure catch (failure) {
      if (failure.denied && current) {
        final visible = w.view;
        if (visible != null &&
            visible.chat.entry == chat.entry &&
            visible.chat.id == (memberId ?? chat.id)) {
          w.rejectHistoryRead(ticket, visible.binding, failure);
        } else {
          w.rejectUnscopedRead(ticket, failure);
        }
      }
      rethrow;
    }
  }

  void _active() => _check(
    current &&
        (chat.row['archived'] != true || w.recovery.compose) &&
        action.allowed(chat) &&
        (deep ? _deepId(chat.id) : _id.hasMatch(chat.id)),
  );

  Future<Chat> _verify() async {
    _active();
    final enabled = await w.api.authenticate();
    _active();
    _check(enabled.contains(chat.entry.id));
    final member = await _checked(
      w.api.member(
        chat.entry,
        chat.id,
        offset: deep ? 0 : w.directoryOffset,
        archived: chat.row['archived'] == true,
      ),
    );
    _active();
    _check(member != null && member.key == chat.key && action.allowed(member));
    for (final field in [
      'cwd',
      'origin',
      if (deep || chat.row['archived'] == true) ...[
        'backend',
        'host',
        'archived',
        'mode',
        'connectionState',
      ],
      if (chat.row['archived'] == true) ...[
        'draftAccountIdentity',
        'projectId',
        'projectKey',
        'webProfile',
        'account',
      ],
      'owner',
      'provider',
      'auth',
      'modelProvider',
      'title',
    ]) {
      _check(member!.row[field] == chat.row[field]);
    }
    if (action == SessionAction.pin) {
      _check(member!.row['bridgePinned'] == chat.row['bridgePinned']);
    }
    // Only a command issued from the active editor has a snapshot to match.
    // Sidebar actions may refer to another conversation entirely.
    if (source != null) {
      final recent = await _checked(w.api.recent(member!));
      _active();
      _check(
        recent.proof == source!.proof &&
            recent.chat.key == source!.chat.key &&
            recent.meta['readOnly'] != true &&
            recent.access['readOnly'] != true &&
            (action == SessionAction.rename || recent.idle),
      );
    }
    return member!;
  }

  Future<Json> _inspect(Chat member) async {
    _active();
    if (deep) return _inspectDeep(member);
    if (action == SessionAction.fork) {
      final s = await _checked(w.api.recent(member));
      _active();
      _check(
        !s.active &&
            s.meta['status'] == 'idle' &&
            s.access['canEditMessages'] == true &&
            s.meta['cwd'] == member.row['cwd'] &&
            (_binding.isEmpty || _binding == s.binding),
      );
      _binding = s.binding;
      final turns = <String>{};
      points = [
        for (final r in rows(s.wire['rows']).reversed)
          if (r['role'] == 'assistant' &&
              r['forkable'] == true &&
              r['interaction'] != 'response' &&
              r['phase'] != 'commentary' &&
              r['turnStatus'] != 'inProgress' &&
              RegExp(r'^[a-f0-9]{24}-[0-9]+$').hasMatch(str(r['key'])) &&
              RegExp(r'^[a-f0-9]{24}$').hasMatch(str(r['version'])) &&
              str(r['turnId']).isNotEmpty &&
              turns.add(r['turnId']))
            r,
      ];
      _check(points.isNotEmpty, '最近的答复中没有可用的分支起点');
      return {};
    }
    if (action != SessionAction.delete && action != SessionAction.project) {
      return {};
    }
    final data = await _checked(w.io.request(path));
    _active();
    _check(data['id'] == member.id);
    if (action == SessionAction.project) {
      final identity = obj(data['identity']), projects = rows(data['projects']);
      _check(
        data['host'] == member.entry.host &&
            data['status'] == 'confirmed' &&
            identity['id'] == chat.id &&
            identity['cwd'] == chat.row['cwd'] &&
            data['projects'] is List &&
            projects.length == (data['projects'] as List).length &&
            projects.every(
              (p) => str(p['id']).isNotEmpty && str(p['name']).isNotEmpty,
            ) &&
            projects.map((p) => p['id']).toSet().length == projects.length,
      );
    } else {
      final scope = data['scope'],
          listed = rows(data['sessions']).map((r) => str(r['id'])).toList();
      _check(
        scope is List &&
            scope.contains(chat.id) &&
            scope.toSet().length == scope.length &&
            scope.every((id) => _id.hasMatch(str(id))) &&
            listed.contains(chat.id) &&
            listed.length == (data['sessions'] as List).length &&
            listed.toSet().length == listed.length &&
            listed.every(scope.contains) &&
            data['subagentCount'] == scope.length - listed.length &&
            (!data.containsKey('retry') ||
                data['retry'] is List && (data['retry'] as List).isEmpty),
        '删除范围或先前记录无法确认，请在电脑端核对',
      );
    }
    return data;
  }

  Future<String?> pending() async {
    _active();
    final marker = await w.io.read(key);
    _active();
    return marker;
  }

  Future<void> acknowledge(String marker) => w.projectMutation(() async {
    await _verify();
    _check(await pending() == marker);
    await w.io.save(key, null);
  });

  Future<void> prepare() async {
    _check(!consumed && _preview == null && await pending() == null);
    _preview = await _inspect(await _verify());
  }

  Future<Json> execute({String input = '', Json? point}) async {
    _check(_preview != null && !consumed);
    consumed = true;
    return w.projectMutation(() async {
      _check(await pending() == null);
      final originalPoints = points;
      final fresh = await _inspect(await _verify());
      _active();
      final id = uuid.v4();
      final Json body;
      switch (action) {
        case SessionAction.resume:
          if (deep) _check(jsonEncode(preview) == jsonEncode(fresh));
          body = {'id': id, if (deep) ...fresh};
        case SessionAction.pin:
          body = {'pinned': chat.row['bridgePinned'] != true};
        case SessionAction.rename:
          _check(validTitle(input, deep: deep), '请填写 1 至 120 个字符的对话标题');
          body = {if (deep) 'id': id, 'title': input.trim()};
        case SessionAction.archive:
          body = {'id': id, 'archived': chat.row['archived'] != true};
        case SessionAction.delete:
          _check(jsonEncode(preview) == jsonEncode(fresh), '删除范围发生变化，请重新核对');
          body = {'id': id, 'scope': fresh['scope'], 'confirmed': true};
        case SessionAction.project:
          _check(
            (input.isEmpty ? null : input) != preview['projectId'] &&
                fresh['projectId'] == preview['projectId'] &&
                jsonEncode(fresh['identity']) ==
                    jsonEncode(preview['identity']) &&
                (input.isEmpty ||
                    rows(fresh['projects']).any(
                      (p) =>
                          p['id'] == input &&
                          rows(preview['projects']).any(
                            (r) => r['id'] == input && p['name'] == r['name'],
                          ),
                    )),
          );
          body = {
            'id': id,
            'kind': 'project',
            'targetId': input.isEmpty ? null : input,
            'expectedId': preview['projectId'],
          };
        case SessionAction.fork:
          _check(
            point != null &&
                originalPoints.any((r) => jsonEncode(r) == jsonEncode(point)) &&
                points.any(
                  (r) =>
                      r['key'] == point['key'] &&
                      r['version'] == point['version'] &&
                      r['turnId'] == point['turnId'] &&
                      (!deep || r['forkMessageId'] == point['forkMessageId']),
                ),
          );
          body = deep
              ? {'id': id, 'messageId': point!['forkMessageId']}
              : {
                  'id': id,
                  'action': 'fork',
                  'key': 'sync.${point!['key']}',
                  'version': point['version'],
                  'text': null,
                };
      }
      final marker = jsonEncode({
        'id': id,
        'action': sessionLabel(action, chat),
      });
      await w.io.save(key, marker);
      if (!current || !w.projectWriteCurrent) {
        if (await w.io.read(key) == marker) await w.io.save(key, null);
        throw StateError('会话已切换');
      }
      posted = true;
      if (deep) {
        final result = await _sendDeep(body);
        _active();
        await w.io.save(key, null);
        return result;
      }
      final result = await _checked(w.io.request(path, body));
      _active();
      _check(result['host'] == chat.entry.host);
      if (action == SessionAction.fork) {
        final source = obj(result['source']);
        _check(
          result['status'] == 'created' &&
              result['action'] == 'fork' &&
              source['id'] == chat.id &&
              source['turnId'] == point!['turnId'] &&
              result['id'] != chat.id &&
              _id.hasMatch(str(result['id'])),
        );
      } else {
        _check(result['id'] == chat.id);
        _check(switch (action) {
          SessionAction.pin => result['bridgePinned'] == body['pinned'],
          SessionAction.rename => result['title'] == body['title'],
          SessionAction.archive =>
            result['status'] == 'confirmed' &&
                result['archived'] == body['archived'],
          SessionAction.project =>
            result['status'] == 'confirmed' &&
                result.containsKey('projectId') &&
                result['projectId'] == body['targetId'],
          SessionAction.delete =>
            result['status'] == 'confirmed' &&
                jsonEncode(result['scope']) == jsonEncode(body['scope']),
          _ => false,
        });
      }
      await w.io.save(key, null);
      return result;
    });
  }
}
