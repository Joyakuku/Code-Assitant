import 'dart:async';
import 'dart:convert';
import 'model_directory.dart';
import 'sketch_protocol.dart';
import 'history_scan.dart';
import 'package:uuid/uuid.dart';
import 'delivery.dart';
import 'transport.dart';

const uuid = Uuid();
const asyncQuestionMethod = 'bridge/requestUserInputAsync';
final _unsafeId = RegExp(r'[\x00-\x1f\x7f]');
bool validQuestions(dynamic raw) {
  final list = rows(raw);
  if (raw is! List ||
      list.isEmpty ||
      list.length > 32 ||
      raw.length != list.length ||
      list.map((q) => q['id']).toSet().length != list.length) {
    return false;
  }
  for (final q in list) {
    final id = str(q['id']);
    final options = q['options'] ?? [];
    final labels = rows(options).map((o) => str(o['label'])).toSet();
    if (id.trim().isEmpty ||
        id == '__proto__' ||
        _unsafeId.hasMatch(id) ||
        str(q['question'] ?? q['header'] ?? q['prompt']).trim().isEmpty ||
        [
          'isSecret',
          'secret',
          'canSkip',
          'readOnly',
        ].any((k) => q[k] != null && q[k] != false) ||
        [
          'allowCustom',
          'multiSelect',
          'multiple',
        ].any((k) => q[k] != null && q[k] is! bool) ||
        options is! List ||
        options.length > 100 ||
        labels.length != options.length ||
        labels.any((label) => label.trim().isEmpty || label.length > 20000) ||
        labels.isEmpty && q['allowCustom'] == false) {
      return false;
    }
  }
  return true;
}

bool multipleAnswers(Json card, Json q, bool deep) =>
    card['method'] != asyncQuestionMethod &&
    (q['multiSelect'] == true || deep && q['multiple'] == true);

List<String> decisionOptions(Json card, bool deep) {
  final allowed =
      card['decisions'] ?? obj(card['params'])['availableDecisions'];
  return [
    for (final choice in [
      'decline',
      if (!deep && card['method'] != 'item/permissions/requestApproval')
        'cancel',
      'accept',
    ])
      if (allowed == null || allowed is List && allowed.contains(choice))
        choice,
  ];
}

bool validReply(Json card, Json response, bool deep) {
  final questions = rows(card['questions']);
  if (response['action'] == 'skip') {
    return !deep &&
        response.length == 2 &&
        card['method'] == asyncQuestionMethod &&
        questions.any((q) => q['id'] == response['questionId']);
  }
  if (response.length != 1) return false;
  if (questions.isEmpty) {
    return decisionOptions(card, deep).contains(response['decision']);
  }
  final answers = obj(response['answers']);
  if (answers.length != questions.length) return false;
  for (final q in questions) {
    final entry = answers[q['id']];
    if (deep && obj(entry).length != 1) return false;
    final values = deep ? obj(entry)['answers'] : entry;
    final labels = rows(q['options']).map((o) => o['label']).toSet();
    if (values is! List ||
        values.isEmpty ||
        values.length != values.toSet().length ||
        values.length > 1 && !multipleAnswers(card, q, deep) ||
        values.any(
          (v) =>
              v is! String ||
              v.trim().isEmpty ||
              v.length > 20000 ||
              q['allowCustom'] == false && !labels.contains(v),
        )) {
      return false;
    }
  }
  return true;
}

const planMethod = 'item/plan/requestImplementation';

class Entry {
  Entry(this.id, this.name, this.create);
  final String id;
  String name;
  bool create;
  void update(Entry current) {
    if (current.id != id) throw StateError('接入已变化');
    name = current.name;
    create = current.create;
  }

  static final _wsl = RegExp(r'^wsl:[a-f0-9]{32}$');
  static final _codex = RegExp(r'^codex(?::[a-f0-9]{32})?$');
  static bool wslId(String value) => _wsl.hasMatch(value);
  bool get wsl => wslId(id);
  bool get codex => wsl || _codex.hasMatch(id);
  static bool wslChild(Json parent, Json row) =>
      parent['id'] == 'codex' &&
      row['kind'] == 'wsl-cli' &&
      (row['family'] ?? 'codex') == 'codex' &&
      (parent['family'] ?? 'codex') == 'codex' &&
      wslId(str(row['id']));
  bool matchesWsl(Json data) {
    final access = obj(data['access']);
    return wsl &&
        data['host'] == id &&
        data['endpointId'] == id &&
        access['source'] == 'cli' &&
        access['runtime'] == 'wsl';
  }

  static String displayName(Json row) {
    for (final raw in [row['name'], row['label']]) {
      if (raw is String &&
          raw.length <= 256 &&
          raw.trim().isNotEmpty &&
          !RegExp(
            r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',
          ).hasMatch(raw)) {
        return raw.trim();
      }
    }
    final id = str(row['id']);
    return wslId(id) ? 'WSL Codex · ${id.substring(4, 12)}' : '';
  }

  bool get deep => id.startsWith('deepseek');
  String get family => deep ? 'deepseek' : 'codex';
  String get host => !deep && id.contains(':') ? id : 'local';
  String get suffix => id.contains(':') ? '?entry=${encode(id)}' : '';
  String base(String action) => '/api/desktop-sessions/deepseek/$action$suffix';
  String listing(
    int offset,
    String query,
    String member, {
    bool archived = false,
  }) => deep
      ? base('list')
      : '/api/sessions?scope=host&host=${encode(host)}&source=all&archived=$archived&order=recent&offset=$offset'
            '${query.isEmpty ? '' : '&q=${encode(query)}'}'
            '${member.isEmpty ? '' : '&member=${encode(member)}'}';
  Json get spec => {'provider': family, 'entry': id == family ? '' : id};
}

class Chat {
  Chat(this.entry, this.row);
  final Entry entry;
  final Json row;
  // A detached WSL reader can explicitly reconnect only when its nested
  // access is read-only and the whole directory is not locked. Keep both
  // wire fields intact, and apply their union to all ordinary writes.
  bool get readOnly =>
      row['readOnly'] == true || obj(row['access'])['readOnly'] == true;
  String get id => str(row['id']);
  String get title =>
      str(row['title']).trim().isEmpty ? '新对话' : str(row['title']);
  String get project {
    if (row['projectKey'] == '${entry.host}|unassigned') return '未归类';
    final name = str(row['projectName']);
    if (name.isNotEmpty) return name;
    final path = str(
      row['cwd'],
    ).split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty);
    return path.isEmpty ? '独立对话' : path.last;
  }

  String get key => jsonEncode([entry.id, entry.host, id]);
  String route(String action) => entry.deep
      ? '/api/desktop-sessions/deepseek/$action?sessionId=${encode(id)}${entry.suffix.replaceFirst('?', '&')}'
      : '/api/sessions/$id/$action?host=${encode(entry.host)}';
}

class Snapshot {
  Snapshot(this.chat, this.wire)
    : meta = {
        ...obj(wire['meta']),
        if (chat.entry.deep) ...{
          ...obj(wire['session']),
          for (final k in const [
            'draftAccountIdentity',
            'modelCatalogIdentity',
            'connected',
            'capabilities',
            'queued',
          ])
            if (wire.containsKey(k)) k: wire[k],
          if (wire['readOnly'] == true) 'readOnly': true,
          if (rows(wire['requests']).isNotEmpty) 'requests': wire['requests'],
        },
      } {
    if (wire['reset'] == true ||
        wire['pending'] == true ||
        wire['rows'] is! List ||
        chat.entry.wsl &&
            (meta['id'] != chat.id ||
                !chat.entry.matchesWsl(meta) ||
                !chat.entry.matchesWsl(chat.row)) ||
        meta['id'] != null && meta['id'] != chat.id ||
        chat.entry.deep && obj(wire['session'])['id'] != chat.id ||
        meta['host'] != null &&
            !chat.entry.deep &&
            meta['host'] != chat.entry.host) {
      throw StateError('会话已变化');
    }
  }
  final Chat chat;
  final Json meta, wire;
  bool get separateProse =>
      wire['separateProse'] is int && wire['separateProse'] == 1;
  Json get caps => obj(meta['capabilities']);
  Json get access => obj(meta['access']);
  String get account => str(meta['draftAccountIdentity']);
  String get turn {
    if (deep && active) {
      final last = rows(wire['rows']).lastOrNull;
      if (last?['turnStatus'] != 'inProgress') return '';
      return str(last?['turnId']);
    }
    return str(obj(meta['liveActivity'])['turnId']);
  }

  bool get active => meta['status'] == 'active';
  bool get deep => chat.entry.deep;
  bool actionAllowed(String key) =>
      !meta.containsKey('actions') || obj(meta['actions'])[key] == true;
  String get stateVersion => str(obj(meta['web'])['version']);
  bool get requiresVersion =>
      deep &&
      (meta.containsKey('web') ||
          caps['optimisticLock'] == true ||
          obj(obj(wire['session'])['capabilities'])['optimisticLock'] == true ||
          chat.row['webProfile'] == true);
  bool get _deepWritable {
    final session = obj(wire['session']);
    final local = obj(session['capabilities']);
    for (final source in [caps, local]) {
      if (source.containsKey('optimisticLock') &&
          source['optimisticLock'] is! bool) {
        return false;
      }
    }
    return caps['send'] == true &&
        local['send'] != false &&
        obj(caps['sendModes'])['send'] != false &&
        meta['connected'] == true &&
        session['connected'] != false &&
        (session['draftAccountIdentity'] == null ||
            session['draftAccountIdentity'] == account) &&
        meta['runtimeKnown'] != false &&
        meta['connectionState'] == 'ready' &&
        str(meta['cwd']).isNotEmpty &&
        meta['requests'] is List &&
        (active || meta['status'] == 'idle') &&
        (!requiresVersion ||
            RegExp(r'^[0-9a-f]{24}$').hasMatch(stateVersion) &&
                obj(meta['web'])['live'] == true);
  }

  bool get writable =>
      RegExp(r'^[a-f0-9]{64}$').hasMatch(account) &&
      !chat.readOnly &&
      (!chat.entry.wsl ||
          wire['readOnly'] != true &&
              meta['cwd'] == chat.row['cwd'] &&
              str(meta['cwd']).startsWith('/') &&
              access['readOnly'] == false &&
              access['readable'] != false &&
              meta['available'] != false &&
              meta['readable'] != false) &&
      ![
        'readOnly',
        'loadingHistory',
        'activating',
        'preview',
        'archived',
        'temporary',
      ].any((k) => meta[k] == true) &&
      access['readOnly'] != true &&
      (deep
          ? _deepWritable
          : meta['connected'] == true && access['canSend'] == true);
  bool get idle =>
      writable &&
      meta['status'] == 'idle' &&
      meta['notFullyIdle'] != true &&
      !['active', 'awaiting'].contains(meta['connectionState']) &&
      rows(meta['queued']).isEmpty &&
      meta['requests'] is List &&
      rows(meta['requests']).isEmpty;
  bool get canSend =>
      actionAllowed('send') && idle && obj(caps['sendModes'])['send'] != false;
  bool get canStop =>
      actionAllowed('stop') &&
      writable &&
      active &&
      rows(meta['requests']).isEmpty &&
      (deep
          ? caps['stop'] != false
          : turn.isNotEmpty &&
                access['canInterrupt'] == true &&
                str(meta['stopVersion']).isNotEmpty);
  bool get canModel =>
      idle &&
      (deep
          ? caps['models'] == true &&
                str(meta['modelCatalogIdentity']).isNotEmpty
          : access['canChangeModel'] == true &&
                str(meta['modelVersion']).isNotEmpty);
  String get binding => jsonEncode([
    chat.key,
    account,
    meta['cwd'],
    meta['owner'],
    meta['provider'],
    meta['auth'],
    access['runtime'],
  ]);
  String get proof => jsonEncode([
    binding,
    if (meta.containsKey('actions')) meta['actions'],
    turn,
    meta['status'],
    meta['stopVersion'],
    meta['modelCatalogIdentity'],
    meta['connectionState'],
    meta['requests'],
    meta['approvalVersions'],
    meta['modelVersion'],
    meta['model'],
    meta['effort'],
    meta['permissionMode'],
    meta['collaborationMode'],
    meta['composerVersion'],
    meta['linuxPermissionChecks'],
    meta['cliPermissionChecks'],
    meta['goalRuntimeAvailable'],
    access['canUseGoal'],
    meta['archived'],
    obj(meta['goal'])['status'],
    obj(meta['goal'])['objective'],
    if (deep) ...[
      if (requiresVersion) stateVersion,
      obj(meta['goal'])['goalId'],
      obj(meta['goal'])['revision'],
      caps['attachments'],
      caps['permissions'],
      caps['goal'],
      caps['compact'],
      caps['queue'],
      caps['steer'],
      caps['goalPause'],
      caps['goalPauseStops'],
      caps['goalResume'],
      caps['goalEdit'],
    ],
    access['canUseModes'],
    access['canSelectSkills'],
    access['canChangePermissions'],
    caps['skills'],
    caps['plan'],
  ]);
  List<Json> get cards {
    if (!actionAllowed('approve') ||
        !writable ||
        (!deep && access['canApprove'] != true)) {
      return [];
    }
    return approvalCards(rows(meta['approvalVersions']));
  }

  List<Json> approvalCards(List<Json> grants) {
    final requests = rows(meta['requests']);
    final result = <Json>[];
    for (final r in requests) {
      final id = r['id']?.toString() ?? '';
      if (id.isEmpty ||
          requests.where((v) => v['id'].toString() == id).length != 1) {
        continue;
      }
      final versions = grants.where((p) => p['id'] == id);
      if (!deep &&
          (r['supported'] != true ||
              versions.length != 1 ||
              !RegExp(
                r'^[a-f0-9]{24}$',
              ).hasMatch(str(versions.first['version'])))) {
        continue;
      }
      final p = deep ? <String, dynamic>{} : versions.first;
      final params = {
        ...obj(r['params'] ?? r['input']),
        if (deep && r['tool'] != null) 'tool': r['tool'],
      };
      final questions = rows(params['questions']);
      if (id.trim().isEmpty ||
          id.length > 512 ||
          _unsafeId.hasMatch(id) ||
          jsonEncode(params).length > 100000) {
        continue;
      }
      if (r['method'] == asyncQuestionMethod &&
          (deep ||
              access['runtime'] != 'desktop' ||
              meta['attachedParent'] != null ||
              !RegExp(r'^[a-f0-9]{24}$').hasMatch(str(p['scope'])))) {
        continue;
      }
      if (params.containsKey('questions') &&
          (!validQuestions(params['questions']) ||
              !deep &&
                  ![
                    'item/tool/requestUserInput',
                    'tool/requestUserInput',
                    asyncQuestionMethod,
                  ].contains(r['method']))) {
        continue;
      }
      if (r['method'] == planMethod) {
        if (!deep &&
            access['canUseModes'] == true &&
            caps['plan'] != false &&
            meta['status'] == 'idle' &&
            access['runtime'] == 'desktop' &&
            meta['attachedParent'] == null &&
            str(params['planContent']).trim().isNotEmpty &&
            str(params['planContent']).length <= 99000) {
          result.add(
            {...r, ...p, 'id': id, 'params': params}..remove('sketchProof'),
          );
        }
        continue;
      }
      final supported = [
        'item/commandExecution/requestApproval',
        'item/fileChange/requestApproval',
        'item/permissions/requestApproval',
      ];
      if (questions.isEmpty &&
          !supported.contains(r['method']) &&
          !(deep && r['needsInput'] == false && str(r['tool']).isNotEmpty)) {
        continue;
      }
      if (questions.isEmpty && params.isEmpty && str(r['text']).isEmpty) {
        continue;
      }
      final card = <String, dynamic>{
        ...r,
        ...p,
        'id': id,
        'params': params,
        'questions': questions,
      }..remove('sketchProof');
      if (questions.length == 1 && versions.length == 1) {
        final sketch = projectSketch(
          r,
          versions.single,
          questions,
          web: deep,
          eligible:
              meta['attachedParent'] == null &&
              meta['temporary'] != true &&
              (deep
                  ? chat.entry.id == 'deepseek' &&
                        requiresVersion &&
                        obj(meta['web'])['live'] == true &&
                        obj(meta['web'])['sketchV1'] == true
                  : chat.entry.codex &&
                        !chat.entry.wsl &&
                        access['runtime'] == 'desktop'),
        );
        if (sketch != null) card['sketchProof'] = sketch;
      }
      result.add(card);
    }
    return result;
  }
}

typedef GatewayAuthScope = ({
  String? entry,
  Object? owner,
  void Function(AuthFailure?) reject,
});

class Gateway {
  Gateway(this.io, {this.authScope});
  final Transport io;
  // Capture the owner at dispatch. Even a definitive denial from a previous
  // request cannot withdraw a replacement session on the same gateway.
  final GatewayAuthScope Function()? authScope;
  String identity = '', gatewayId = '';
  // The gateway binds its one-use resume windows to the authenticated
  // session. A stable computer identity alone cannot resume that session.
  String? resumeLogin;
  List<Entry> entries = [];
  bool supportsQuota = false,
      supportsWallet = false,
      supportsKeyQuota = false,
      supportsReleases = false,
      supportsResume = false,
      supportsResumeScan = false,
      supportsContinuity = false,
      _separateProse = false,
      supportsBackground = false;
  Set<String> discoveredTopics = const {};
  ({Object key, Future<Json> proof})? _readingAuth;

  AuthFailure? _invalidProof(Json a, GatewayAuthScope? scope) {
    final sync = obj(a['sessionSync']);
    final enabled = a['enabledClients'];
    final next = jsonEncode([sync['gatewayId'], sync['identity']]);
    if (invalidAuthentication(a) case final reason?) return reason;
    if (enabled is! List ||
        enabled.any((id) => id is! String || id.isEmpty) ||
        enabled.toSet().length != enabled.length ||
        sync['version'] != 1 ||
        a.containsKey('sessionResume') &&
            (a['sessionResume'] is! int ||
                !const [0, 1].contains(a['sessionResume']))) {
      return AuthFailure.protocol;
    }
    if (str(sync['gatewayId']).isEmpty || str(sync['identity']).isEmpty) {
      return AuthFailure.incomplete;
    }
    if (identity.isNotEmpty && identity != next) return AuthFailure.changed;
    if (scope?.entry != null && !enabled.contains(scope?.entry)) {
      return AuthFailure.entry;
    }
    return null;
  }

  Future<Json> _issueProof(GatewayAuthScope? scope) {
    final transport = io;
    if (transport is! PrivateTransport) return io.request('/api/auth');
    return transport.scopedAuthentication(
      (data) =>
          (scope?.owner == null || scope?.owner == authScope?.call().owner) &&
          (data == null || _invalidProof(data, scope) == null),
    );
  }

  // Only simultaneous passive readers may join. An auth response can issue
  // credentials, so never cache it, retry it here or share a write preflight.
  Future<Json> _proof(Object owner, GatewayAuthScope? scope) async {
    if (identity.isEmpty) return _issueProof(scope);
    final transport = io;
    final epoch = transport is PrivateTransport
        ? transport.authenticationEpoch
        : null;
    final key = (owner, identity, epoch);
    final active = _readingAuth;
    if (active != null && active.key == key) {
      final data = await active.proof;
      if (transport is PrivateTransport &&
          transport.authenticationEpoch != epoch) {
        throw StateError('设备身份已变化');
      }
      return data;
    }
    final pending = _issueProof(scope);
    _readingAuth = (key: key, proof: pending);
    try {
      return await pending;
    } finally {
      if (identical(_readingAuth?.proof, pending)) _readingAuth = null;
    }
  }

  Future<List> authenticate({
    void Function(Set<String>)? updateSupport,
    bool passive = false,
  }) async =>
      (await _authenticated(
            updateSupport: updateSupport,
            passive: passive,
          ))['enabledClients']
          as List;

  Future<Json> _authenticated({
    void Function(Set<String>)? updateSupport,
    bool passive = false,
  }) async {
    final scope = authScope?.call();
    final owner = passive ? scope?.owner : null;
    void checkOwner() {
      if (scope?.owner != null && scope?.owner != authScope?.call().owner) {
        throw StateError('读取已取消');
      }
    }

    final Json a;
    try {
      a = owner == null ? await _issueProof(scope) : await _proof(owner, scope);
    } on GatewayHttpFailure catch (error) {
      if (scope?.owner != null && scope?.owner != authScope?.call().owner) {
        rethrow;
      }
      if (!error.denied && (error.status == 404 || error.status == 426)) {
        scope?.reject(AuthFailure.version);
        throw GatewayIdentityRejected(AuthFailure.version);
      }
      if (error.denied) scope?.reject(null);
      rethrow;
    } on GatewayIdentityRejected catch (error) {
      checkOwner();
      scope?.reject(error.reason);
      rethrow;
    }
    checkOwner();
    final sync = obj(a['sessionSync']);
    final next = jsonEncode([sync['gatewayId'], sync['identity']]);
    final failure = _invalidProof(a, scope);
    if (failure != null) {
      scope?.reject(failure);
      throw GatewayIdentityRejected(failure);
    }
    supportsQuota = a['online'] != false && a['accountQuota'] == 1;
    supportsWallet = supportsQuota && a['walletQuota'] == 1;
    supportsKeyQuota = supportsWallet && a['keyQuota'] == 1;
    supportsReleases =
        a['online'] != false && a['releases'] is int && a['releases'] == 1;
    supportsResume = a['sessionResume'] == 1;
    supportsResumeScan =
        supportsResume &&
        a['sessionResumeScan'] is int &&
        a['sessionResumeScan'] == 1;
    final login = str(a['listCacheIdentity']);
    resumeLogin =
        supportsResumeScan &&
            login.length == 64 &&
            RegExp(r'^[a-f0-9]{64}$').hasMatch(login)
        ? login
        : null;
    supportsContinuity = a['sessionContinuity'] == 1;
    _separateProse = a['sessionProse'] is int && a['sessionProse'] == 1;
    identity = next;
    gatewayId = sync['gatewayId'];
    final topics = a['updateTopics'];
    supportsBackground =
        a['backgroundTasks'] is int &&
        a['backgroundTasks'] == 1 &&
        a['online'] != false &&
        topics is List &&
        topics.contains('tasks');
    updateSupport?.call(
      a['online'] != false && topics is List
          ? topics.whereType<String>().toSet()
          : const <String>{},
    );
    return a;
  }

  Future<DeliverySettings> deliverySettings({
    DeliverySettings? previous,
    String? id,
    bool? enabled,
    bool Function()? current,
  }) async {
    final expectedIdentity = identity, expectedGateway = gatewayId;
    bool active() =>
        (current?.call() ?? true) &&
        identity == expectedIdentity &&
        gatewayId == expectedGateway &&
        expectedIdentity.isNotEmpty &&
        expectedGateway.isNotEmpty;
    void guard() {
      if (!active()) throw StateError('连接或通知账号已变化');
    }

    Future<void> authenticateNotifications() async {
      guard();
      final auth = await _authenticated();
      guard();
      if (auth['notifications'] != true || auth['online'] == false) {
        throw StateError('当前网关未启用通知服务');
      }
    }

    final path = '/api/notifications/channels/overview';
    Json? body;
    if (previous == null) {
      if (id != null || enabled != null) {
        throw ArgumentError('通知设置变更参数无效');
      }
    } else {
      if (id == null || enabled == null || previous.state(id) != !enabled) {
        throw StateError('通知设置已变化，请刷新后再选择');
      }
      body = {'id': id, 'enabled': enabled, 'revision': previous.revision};
    }

    await authenticateNotifications();
    final raw = await io.request(path, body);
    guard();
    await authenticateNotifications();
    guard();
    final next = DeliverySettings(raw);
    if (previous != null &&
        (next.state(id!) != enabled || next.revision == previous.revision)) {
      throw StateError('保存结果待核对，请刷新后确认');
    }
    return next;
  }

  Future<List> identify() => authenticate(
    updateSupport: (topics) => discoveredTopics = Set.unmodifiable(topics),
  );

  Future<void> discover() async {
    entries = await clients(await identify());
  }

  Future<List<Entry>> clients(List enabled, {bool Function()? current}) async {
    var data = await io.request('/api/clients');
    // Each v2 read already waits up to 800ms for the shared refresh.
    for (final delay in const [100, 250, 450]) {
      if (data['pending'] != true) break;
      if (current?.call() == false) throw StateError('连接已取消');
      await Future<void>.delayed(Duration(milliseconds: delay));
      if (current?.call() == false) throw StateError('连接已取消');
      data = await io.request('/api/clients');
    }
    if (data['pending'] == true ||
        data['refreshError'] != null &&
            data['refreshError'] != '' &&
            data['refreshError'] != false) {
      throw StateError('接入列表尚未就绪');
    }
    final found = <String, Entry>{};
    final seen = <String>{};
    for (final parent in rows(data['clients'])) {
      final children = rows(parent['entries']);
      final nested = parent['id'] == 'codex' && children.isNotEmpty;
      for (final r in nested ? children : [parent]) {
        final id = nested && r['id'] == 'desktop' ? 'codex' : str(r['id']);
        if (Entry.wslId(id)) {
          if (!nested || !Entry.wslChild(parent, r)) continue;
        } else if (!RegExp(
              r'^(codex|deepseek)(:[a-f0-9]{32})?$',
            ).hasMatch(id) ||
            nested && r['id'] != 'desktop' && !id.startsWith('codex:')) {
          continue;
        }
        if (!seen.add(id)) {
          throw StateError('接入实例重复，请刷新');
        }
        if (!enabled.contains(id) ||
            (nested ? r['enabled'] : (r['nativeEnabled'] ?? r['enabled'])) !=
                true) {
          continue;
        }
        final name = Entry.displayName(r);
        found[id] = Entry(
          id,
          name.isEmpty
              ? (id == 'codex'
                    ? 'Codex'
                    : id.startsWith('codex:')
                    ? 'Codex CLI'
                    : 'DeepSeek')
              : name,
          obj(r['capabilities'])['create'] != false,
        );
      }
    }
    return found.values.toList();
  }

  Future<({List<Chat> chats, bool more})> directory(
    Entry entry, {
    int offset = 0,
    String query = '',
    String member = '',
    bool archived = false,
  }) async {
    if (offset < 0 ||
        offset > 9900 ||
        offset % 100 != 0 ||
        query.length > 200 ||
        entry.deep && offset != 0) {
      throw ArgumentError('目录范围无效');
    }
    final data = await io.request(
      entry.listing(offset, query, member, archived: archived),
    );
    return decodeDirectory(
      entry,
      data,
      offset: offset,
      member: member,
      archived: archived,
    );
  }

  ({List<Chat> chats, bool more}) decodeDirectory(
    Entry entry,
    Json data, {
    int offset = 0,
    String member = '',
    bool archived = false,
  }) {
    if (data['pending'] == true ||
        data['complete'] == false ||
        data['connected'] == false && data['readOnly'] != true ||
        (data['unavailableHosts'] as List?)?.isNotEmpty == true) {
      throw TimeoutException('会话列表暂不可用');
    }
    if (data['sessions'] is! List || !entry.deep && data['complete'] != true) {
      throw StateError('会话列表格式无效');
    }
    final sessions = rows(data['sessions']);
    if (entry.wsl && sessions.any((row) => !entry.matchesWsl(row))) {
      throw StateError('WSL 会话来源不匹配');
    }
    if (sessions.map((row) => row['id']).toSet().length != sessions.length) {
      throw StateError('会话标识重复');
    }
    final limit = entry.deep ? sessions.length : offset + 100;
    // The host-scoped Codex directory projects SQLite's 0/1 integer.
    // DSH has a boolean wire contract and must never inherit that coercion.
    bool scope(Json r) {
      final flag = r['archived'];
      if (archived) {
        return (flag == true || entry.codex && flag is int && flag == 1) &&
            (entry.deep
                ? r['host'] == null || r['host'] == 'local'
                : r['host'] == entry.host);
      }
      return flag == null ||
          flag == false ||
          entry.codex && flag is int && flag == 0;
    }

    final chats = [
      for (final r in sessions.take(limit))
        if (str(r['id']).isNotEmpty &&
            (member.isEmpty || r['id'] == member) &&
            scope(r) &&
            r['temporary'] != true &&
            r['sideChat'] != true &&
            r['attachedParent'] == null &&
            r['parentId'] == null &&
            r['attachedParentId'] == null &&
            r['orphanedSideChat'] != true &&
            obj(r['access'])['readable'] != false &&
            r['available'] != false &&
            r['readable'] != false &&
            (entry.deep ||
                RegExp(r'^[a-f0-9-]{36}$').hasMatch(str(r['id'])) &&
                    (r['host'] ?? entry.host) == entry.host))
          Chat(entry, {
            ...r,
            if (archived) 'archived': true,
            if (data['readOnly'] == true) 'readOnly': true,
          }),
    ];
    return (chats: chats, more: sessions.length > limit && offset < 9900);
  }

  // The host filters member *after* applying its cumulative list window.
  Future<Chat?> member(
    Entry entry,
    String id, {
    int offset = 0,
    bool archived = false,
  }) async {
    if (!entry.deep &&
        !RegExp(
          r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$',
        ).hasMatch(id)) {
      return null;
    }
    final result = await directory(
      entry,
      member: id,
      offset: offset,
      archived: archived,
    );
    if (result.chats.isEmpty && !entry.deep && offset < 9900) {
      return (await directory(
        entry,
        member: id,
        archived: archived,
        offset: 9900,
      )).chats.singleOrNull;
    }
    return result.chats.singleOrNull;
  }

  // A prose cursor and a mixed process cursor refer to different indexes.
  // Negotiate only on the authenticated local Codex reader. Body reads,
  // watches, background routes, receipts and writes keep their own contracts.
  bool separateProse(Chat chat) =>
      _separateProse && chat.entry.id == 'codex' && chat.entry.host == 'local';

  Future<Json> page(
    Chat chat,
    String query, {
    bool Function()? current,
    bool? prose,
  }) async {
    final mode = query.split('&').first;
    final projected =
        !query.contains('background=') &&
        !query.contains('deliveryId=') &&
        const [
          'mode=recent',
          'mode=older',
          'mode=range',
          'mode=process',
        ].contains(mode);
    final separate = projected && separateProse(chat);
    // Every cursor belongs to the projection which produced it. A capability
    // change calls for a new recent page, never an old cursor on a new index.
    if (projected && prose != null && prose != separate) {
      throw StateError('正文与执行记录的分页格式已变化');
    }
    final path = '${chat.route('sync')}&$query${separate ? '&prose=1' : ''}';
    if (!chat.entry.deep) {
      final data = await io.request(path);
      if (projected &&
          data['pending'] != true &&
          data['reset'] != true &&
          (separateProse(chat) != separate ||
              (separate
                  ? data['separateProse'] is! int || data['separateProse'] != 1
                  : data['separateProse'] != null))) {
        throw StateError('正文与执行记录的分页格式已变化');
      }
      return data;
    }
    final owner = authScope?.call().owner;
    final originalIdentity = identity;
    bool active() =>
        (current?.call() ?? true) &&
        identity == originalIdentity &&
        (owner == null || owner == authScope?.call().owner);
    return HistoryScan().read(
      (token) => io.request(token == null ? path : '$path&scan=$token'),
      current: active,
    );
  }

  Future<Snapshot> recent(Chat c, {bool Function()? current}) async =>
      Snapshot(c, await page(c, 'mode=recent&limit=50', current: current));
  Future<List<Json>> projects(Entry e) async {
    final data = await io.request(
      e.deep ? e.base('projects') : '/api/projects${e.suffix}',
    );
    final raw = data['projects'];
    if (raw is! List ||
        raw.length > 2000 ||
        data['pending'] == true ||
        data['complete'] == false ||
        data['readOnly'] == true) {
      throw StateError('项目列表不可用');
    }
    final independent = '${e.host}|independent';
    final seen = <String>{if (!e.deep) independent};
    final duplicates = <String>{};
    final result = <Json>[];
    for (final p in rows(raw)) {
      final key = str(p['key']);
      if (key.trim().isEmpty ||
          _unsafeId.hasMatch(key) ||
          e.wsl &&
              (!key.startsWith('${e.host}|') ||
                  !str(p['cwd']).startsWith('/') ||
                  p['environment'] != null &&
                      p['environment'] != 'cli|${e.host}') ||
          !e.deep && p['host'] != e.host) {
        continue;
      }
      if (!seen.add(key)) {
        duplicates.add(key);
        continue;
      }
      if (p['trusted'] == false ||
          p['disabled'] == true ||
          str(p['name']).trim().isEmpty ||
          !e.deep &&
              (p['type'] ?? 'desktop') !=
                  (e.id == 'codex' ? 'desktop' : 'cli')) {
        continue;
      }
      result.add(p);
    }
    return [
      if (!e.deep) {'key': independent, 'name': '独立对话'},
      for (final p in result)
        if (!duplicates.contains(p['key'])) p,
    ];
  }

  Future<ModelDirectory> modelDirectory(
    Snapshot s, {
    bool refresh = false,
  }) async => ModelDirectory(
    await models(s, refresh: refresh),
    deep: s.deep,
    model: str(s.meta['model']),
    effort: str(s.meta['effort']),
  );
  Future<Json> models(Snapshot s, {bool refresh = false}) async {
    if (!s.canModel) throw StateError('无法选择模型');
    final path = s.deep
        ? "${s.chat.route('catalog')}&section=models"
        : "${s.chat.route('model-choice')}&version=${s.meta['modelVersion']}";
    var result = await io.request(refresh ? '$path&refresh=true' : path);
    if (s.deep &&
        (obj(result['cache'])['identity'] != s.meta['modelCatalogIdentity'] ||
            obj(result['capabilities'])['models'] == false)) {
      throw StateError('模型接入已变化');
    }
    if (!s.deep && !refresh && result['fresh'] != true) {
      result = await io.request('$path&refresh=true');
    }
    if (!s.deep &&
        (result['fresh'] != true ||
            result['account'] != s.account ||
            result['version'] != s.meta['modelVersion'])) {
      throw StateError('模型目录已变化');
    }
    return result;
  }
}
