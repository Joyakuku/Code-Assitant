part of 'session_action.dart';

bool _deepId(String value, [int limit = 512]) =>
    value.trim().isNotEmpty && value.runes.length <= limit;

bool _deepAllowed(Chat chat, SessionAction action) {
  final r = chat.row, caps = obj(r['capabilities']);
  if (!_deepId(chat.id) ||
      r['backend'] != 'deepseek' ||
      r['readOnly'] == true ||
      r['available'] == false ||
      r['readable'] == false ||
      obj(r['access'])['readOnly'] == true ||
      obj(r['access'])['readable'] == false ||
      r['archived'] is! bool ||
      r['temporary'] == true ||
      r['archived'] == true && action != SessionAction.archive) {
    return false;
  }
  final idle =
      r['runtimeKnown'] == true &&
      r['status'] == 'idle' &&
      r['running'] != true &&
      r['notFullyIdle'] != true &&
      r['requests'] is List &&
      (r['requests'] as List).isEmpty &&
      (r['queued'] == null ||
          r['queued'] is List && (r['queued'] as List).isEmpty) &&
      ['ready', 'detached'].contains(r['connectionState']);
  return switch (action) {
    SessionAction.pin => r['bridgePinned'] is bool,
    SessionAction.rename => caps['rename'] == true,
    SessionAction.project =>
      caps['organization'] == true && str(r['cwd']).isNotEmpty,
    SessionAction.fork => idle && caps['fork'] == true,
    SessionAction.resume =>
      idle && caps['resume'] == true && r['connectionState'] == 'detached',
    SessionAction.archive =>
      idle && caps['archive'] == true && caps['unarchive'] == true,
    SessionAction.delete => false,
  };
}

bool _deepAnchor(Json row) {
  final seq = str(row['forkMessageId']);
  return row['role'] == 'assistant' &&
      row['phase'] == 'final_answer' &&
      row['turnStatus'] == 'completed' &&
      row['interaction'] != 'response' &&
      str(row['key']).isNotEmpty &&
      str(row['version']).isNotEmpty &&
      str(row['turnId']).isNotEmpty &&
      RegExp(r'^[0-9]{1,16}$').hasMatch(seq) &&
      int.parse(seq) <= 9007199254740991;
}

extension _DeepIntent on SessionIntent {
  bool _identity(Json data) {
    final identity = obj(data['identity']);
    return data['scope'] == 'native' &&
        data['status'] == 'confirmed' &&
        identity['id'] == chat.id &&
        identity['cwd'] == chat.row['cwd'] &&
        (action != SessionAction.rename ||
            [
              'backend',
              'host',
              'provider',
              'modelProvider',
            ].every((k) => identity[k] == chat.row[k]));
  }

  Future<Json> _inspectDeep(Chat member) async {
    if (action == SessionAction.project) {
      final result = await _checked(w.io.request(path));
      _active();
      final projects = rows(result['projects']);
      _check(
        _identity(result) &&
            result['projectScope'] == 'native' &&
            result.containsKey('projectId') &&
            (result['projectId'] == null ||
                _deepId(str(result['projectId']), 200)) &&
            result['projects'] is List &&
            projects.length == (result['projects'] as List).length &&
            projects.every(
              (p) =>
                  _deepId(str(p['id']), 200) &&
                  str(p['title']).trim().isNotEmpty,
            ) &&
            projects.map((p) => p['id']).toSet().length == projects.length,
      );
      return {
        ...result,
        'projects': [
          for (final p in projects) {'id': p['id'], 'name': p['title']},
        ],
      };
    }
    if (action == SessionAction.resume &&
        (member.row['webProfile'] == true ||
            obj(member.row['capabilities'])['optimisticLock'] == true)) {
      final current = await _checked(w.api.recent(member));
      _active();
      _check(
        current.meta['connectionState'] == 'detached' &&
            current.caps['resume'] == true &&
            current.meta['readOnly'] != true &&
            current.meta['cwd'] == member.row['cwd'] &&
            RegExp(r'^[0-9a-f]{64}$').hasMatch(current.account) &&
            RegExp(r'^[0-9a-f]{24}$').hasMatch(current.stateVersion) &&
            (_binding.isEmpty || _binding == current.binding),
      );
      _binding = current.binding;
      return {
        'webAccount': current.account,
        'webVersion': current.stateVersion,
      };
    }
    if (action != SessionAction.fork) return {};
    final s = await _checked(w.api.recent(member));
    _active();
    _check(
      s.meta['status'] == 'idle' &&
          s.meta['runtimeKnown'] == true &&
          s.caps['fork'] == true &&
          s.meta['readOnly'] != true &&
          s.meta['requests'] is List &&
          (s.meta['requests'] as List).isEmpty &&
          s.meta['cwd'] == member.row['cwd'] &&
          RegExp(r'^[0-9a-f]{64}$').hasMatch(s.account) &&
          (_binding.isEmpty || _binding == s.binding),
    );
    _binding = s.binding;
    points = rows(s.wire['rows']).reversed.where(_deepAnchor).toList();
    _check(
      points.isNotEmpty &&
          points.map((p) => p['forkMessageId']).toSet().length == points.length,
      '最近的答复中没有可确认的分支起点',
    );
    return {};
  }

  Future<Json> _sendDeep(Json body) async {
    final op = action == SessionAction.fork ? 'fork' : action.route;
    final result = await _checked(
      w.io.request(chat.entry.base(op), {'sessionId': chat.id, ...body}),
    );
    _active();
    switch (action) {
      case SessionAction.pin:
        _check(
          result['id'] == chat.id && result['bridgePinned'] == body['pinned'],
        );
      case SessionAction.rename:
        _check(_identity(result) && result['title'] == body['title']);
      case SessionAction.project:
        _check(
          _identity(result) &&
              result['projectScope'] == 'native' &&
              result.containsKey('projectId') &&
              result['projectId'] == body['targetId'],
        );
      case SessionAction.archive:
        _check(
          result['status'] == 'confirmed' &&
              result['id'] == chat.id &&
              result['archived'] == body['archived'],
        );
      case SessionAction.fork:
      case SessionAction.resume:
        final fork = action == SessionAction.fork;
        final id = fork ? str(obj(result['result'])['id']) : chat.id;
        _check(
          result['status'] == 'ready' &&
              _deepId(id) &&
              (!fork || id != chat.id),
        );
        final enabled = await w.api.authenticate();
        _active();
        _check(enabled.contains(chat.entry.id));
        final target = await _checked(
          w.api.member(chat.entry, id),
          memberId: id,
        );
        _active();
        _check(
          target != null &&
              target.row['backend'] == 'deepseek' &&
              target.row['cwd'] == chat.row['cwd'] &&
              !target.readOnly,
        );
        if (fork) {
          branch = target;
        } else {
          _check(
            target!.row['connectionState'] == 'ready' &&
                [
                  'owner',
                  'provider',
                  'modelProvider',
                  'auth',
                  'host',
                ].every((k) => target.row[k] == chat.row[k]),
          );
        }
      case SessionAction.delete:
        throw StateError('此接入不提供删除操作');
    }
    return result;
  }
}
