import 'passive_scope.dart';
import 'offline.dart';
import 'reply_files.dart';
import 'side_chat.dart';
import 'gateway.dart';
import 'transport.dart';
import 'workbench.dart';

bool isContextCompaction(Json row) =>
    row['role'] == 'activity' && row['kind'] == 'contextCompaction';

bool isReasoning(Json row) =>
    row['role'] == 'reasoning' || row['kind'] == 'reasoning';

// Legacy unphased replies have no turn metadata. Never apply the fallback
// to a process, plan, interaction or incomplete preview.
bool legacyReply(Json row) =>
    row['role'] == 'assistant' &&
    row['turnStatus'] == null &&
    row['phase'] == null &&
    row['interaction'] == null &&
    [null, '', 'agentMessage'].contains(row['kind']) &&
    !isProcess(row) &&
    row['truncated'] != true &&
    str(row['text']).isNotEmpty;

bool isProcess(Json row) =>
    row['role'] == 'process' ||
    row['kind'] == 'processPage' ||
    str(row['key']).startsWith('process-');

// A detail route is tied to both the selected conversation and its source
// row. Even a refresh within the same conversation may replace a version.
class Reading {
  Reading(this.w, this.root)
    : ticket = w.generation,
      snapshot = w.view!,
      auxiliary = null,
      side = null;
  Reading.side(SideReader reader, this.root)
    : w = reader.w,
      ticket = reader.w.generation,
      snapshot = reader.view!.snapshot,
      auxiliary = null,
      side = reader;
  Reading.window(WindowReader reader, this.root)
    : w = reader.w,
      ticket = reader.ticket,
      snapshot = reader.snapshot!,
      auxiliary = reader,
      side = null;
  final WindowReader? auxiliary;
  List<Json> get messages =>
      auxiliary?.messages ?? side?.messages ?? w.messages;
  Snapshot? get liveSnapshot => auxiliary != null
      ? auxiliary!.snapshot
      : side != null
      ? side!.view?.snapshot
      : w.view;
  ReplyFiles get replyFiles =>
      auxiliary?.replyFiles ?? side?.replyFiles ?? w.replyFiles;
  bool get mainChat => auxiliary == null && side == null;
  final SideReader? side;
  final Workbench w;
  final int ticket;
  final Snapshot snapshot;
  final Json root;
  bool get current =>
      w.connected &&
      !w.suspended &&
      !w.pickerPaused &&
      ticket == w.generation &&
      (auxiliary != null
          ? auxiliary!.current && auxiliary!.snapshot == snapshot
          : side == null
          ? snapshot.binding == w.view?.binding
          : side!.current &&
                !side!.invalid &&
                side!.view?.snapshot.binding == snapshot.binding) &&
      messages.any(
        (r) => r['key'] == root['key'] && r['version'] == root['version'],
      );

  bool get reusablePreview =>
      w.io is PreviewTransport &&
      !snapshot.deep &&
      side?.thread.temporary != true &&
      snapshot.meta['temporary'] != true &&
      RegExp(r'^[a-f0-9]{64}$').hasMatch(snapshot.account);

  PreviewStore? get previewStore =>
      mainChat &&
          reusablePreview &&
          w.previewStore?.binding == snapshot.binding &&
          snapshot.meta['attachedParent'] == null &&
          snapshot.meta['preview'] != true &&
          snapshot.wire['temporary'] != true &&
          snapshot.wire['attachedParent'] == null
      ? w.previewStore
      : null;

  Object get previewScope => (
    ticket,
    w.scope,
    w.view?.binding,
    snapshot.binding,
    side != null
        ? 'side'
        : auxiliary != null
        ? 'window'
        : 'main',
    snapshot.wire['sourceVersion'],
  );

  Future<Snapshot> verifyBinding() async {
    if (!current) throw StateError('会话已切换');
    final fresh = auxiliary != null
        ? await auxiliary!.verify(snapshot.chat)
        : side == null
        ? await w.verifyTarget(snapshot, ticket, writable: false)
        : await side!.verifyReading();
    if (!current ||
        fresh.binding != snapshot.binding ||
        fresh.meta['readable'] == false ||
        fresh.wire['readable'] == false) {
      throw StateError('答复来源已变化，请刷新后重试');
    }
    return fresh;
  }

  Future<Snapshot> verifySource() async {
    final fresh = await verifyBinding();
    if (fresh.wire['sourceVersion'] != snapshot.wire['sourceVersion']) {
      throw StateError('答复来源已变化，请刷新后重试');
    }
    return fresh;
  }

  Future<void> _verify() async {
    if (side != null || auxiliary != null) {
      await verifySource();
      if (!current) throw StateError('对话已变化');
    }
  }

  Future<Json> _read(String query) async {
    if (!current) throw StateError('会话已切换');
    await _verify();
    final data = await _readPage(w.api, snapshot, query);
    if (!current) throw StateError('会话已切换');
    return data;
  }

  Future<Json> body(Json row, int offset, int? length) async {
    if (!current) throw StateError('会话已切换');
    await _verify();
    final data = await readBodyPage(
      w.api,
      snapshot,
      row,
      offset,
      length,
      allowImageOnly: isProcess(root),
    );
    if (!current) throw StateError('会话已切换');
    return data;
  }

  Future<Json> patch(int index, int offset) async {
    final key = str(root['key']), version = str(root['version']);
    if (index < 0 ||
        offset < 0 ||
        offset > 999999999 ||
        root['role'] != 'fileChanges' ||
        !RegExp(r'^[a-f0-9]{24}-[0-9]+$').hasMatch(key) ||
        !RegExp(r'^[a-f0-9]{24}$').hasMatch(version)) {
      throw StateError('无效变更位置');
    }
    return _read(
      'mode=body&key=$key&version=$version&offset=$offset&fileIndex=$index',
    );
  }

  Future<Json> process({String previous = '', String next = ''}) async {
    if (!current) throw StateError('会话已切换');
    await _verify();
    final data = await readProcessPage(
      w.api,
      snapshot,
      root,
      previous: previous,
      next: next,
    );
    if (!current) throw StateError('会话已切换');
    return data;
  }
}

Future<Json> readProcessPage(
  Gateway api,
  Snapshot snapshot,
  Json root, {
  String previous = '',
  String next = '',
}) async {
  final key = str(root['key']);
  if (!isProcess(root) ||
      previous.isNotEmpty && next.isNotEmpty ||
      root['processCursor'] != null && root['processCursor'] != key) {
    throw StateError('无效的过程位置');
  }
  final data = await _readPage(
    api,
    snapshot,
    'mode=process&key=${encode(key)}&limit=20'
    '${previous.isEmpty ? '' : '&before=${encode(previous)}'}'
    '${next.isEmpty ? '' : '&after=${encode(next)}'}',
  );
  final items = rows(data['rows']);
  final keys = items.map((r) => str(r['key'])).toSet();
  final before = str(data['previous']), after = str(data['next']);
  if (data['gaps'] == true ||
      data['rows'] is! List ||
      items.length != (data['rows'] as List).length ||
      data['previous'] != null && data['previous'] is! String ||
      data['next'] != null && data['next'] is! String ||
      items.isEmpty ||
      items.length > 20 ||
      keys.contains('') ||
      keys.contains(previous) ||
      keys.contains(next) ||
      keys.length != items.length ||
      items.any(isProcess) ||
      items.any(
        (r) => root['turnId'] != null && r['turnId'] != root['turnId'],
      ) ||
      (before.isNotEmpty != (data['hasEarlier'] == true)) ||
      (after.isNotEmpty != (data['hasMore'] == true)) ||
      before.isNotEmpty && before != items.first['key'] ||
      after.isNotEmpty && after != items.last['key']) {
    throw StateError('过程分页已变化');
  }
  return data;
}

Future<Json> _readPage(Gateway api, Snapshot snapshot, String query) async {
  final data = await api.page(
    snapshot.chat,
    query,
    prose: snapshot.separateProse,
  );
  final meta = obj(data['session'] ?? data['meta']);
  final account = data['draftAccountIdentity'] ?? meta['draftAccountIdentity'];
  if (data['sourceVersion'] != null &&
          snapshot.wire['sourceVersion'] != null &&
          data['sourceVersion'] != snapshot.wire['sourceVersion'] ||
      snapshot.meta['attachedParent'] == null && !safeDetail(snapshot, data) ||
      data['reset'] == true ||
      data['pending'] == true ||
      data['readable'] == false ||
      data['loadingHistory'] == true ||
      snapshot.meta['attachedParent'] == null &&
          (data['temporary'] == true || data['attachedParent'] != null) ||
      snapshot.meta['attachedParent'] != null &&
          (data['attachedParent'] != null &&
                  obj(data['attachedParent'])['id'] !=
                      obj(snapshot.meta['attachedParent'])['id'] ||
              meta['attachedParent'] != null &&
                  obj(meta['attachedParent'])['id'] !=
                      obj(snapshot.meta['attachedParent'])['id'] ||
              meta['host'] != null &&
                  meta['host'] != snapshot.chat.entry.host ||
              meta['temporary'] != null &&
                  meta['temporary'] != (snapshot.meta['temporary'] == true)) ||
      meta['id'] != null && meta['id'] != snapshot.chat.id ||
      account != null && account != snapshot.account) {
    throw StateError('消息已变化');
  }
  return data;
}

Future<Json> readBodyPage(
  Gateway api,
  Snapshot snapshot,
  Json row,
  int offset,
  int? length, {
  bool allowImageOnly = false,
  String? backgroundParent,
  bool background = false,
}) async {
  final key = str(row['key']), version = str(row['version']);
  if (key.isEmpty ||
      !RegExp(r'^[a-f0-9]{24}$').hasMatch(version) ||
      offset < 0 ||
      offset > 999999999 ||
      row['detailCursor'] != null && row['detailCursor'] != key) {
    throw StateError('无效正文位置');
  }
  final data = await _readPage(
    api,
    snapshot,
    'mode=body&key=${encode(key)}&version=$version&offset=$offset&wide=1'
    "${background ? '&background=1' : ''}"
    "${backgroundParent == null ? '' : '&parent=${encode(backgroundParent)}'}",
  );
  final text = str(data['text']), total = data['bodyLength'];
  // Gateway offsets count Unicode code points, not UTF-16 code units.
  final count = text.runes.length, end = offset + count;
  if (data['key'] != key ||
      data['version'] != version ||
      data['offset'] != offset ||
      data.containsKey('fileIndex') ||
      data['text'] is! String ||
      data['turnId'] != null && row['turnId'] != data['turnId'] ||
      count == 0 &&
          !(allowImageOnly &&
              total == 0 &&
              offset == 0 &&
              rows(data['attachments']).isNotEmpty) ||
      count > 65536 ||
      total is! int ||
      end > total ||
      length != null && total != length ||
      data['next'] != (end < total ? end : null)) {
    throw StateError('正文版本或长度已变化');
  }
  return data;
}

// The timeline holds the group, not its children. Replay only the original
// read cursor to prove that a step still belongs to this group and page.
class ProcessStepSource {
  ProcessStepSource(
    this.reading,
    Json item, {
    this.previous = '',
    this.next = '',
    required this.active,
  }) : row = Map.unmodifiable(item);
  final Reading reading;
  final Json row;
  final String previous, next;
  final bool Function() active;
  bool get current => active() && reading.current;
  bool get valid =>
      isProcess(reading.root) &&
      !isProcess(row) &&
      str(reading.root['turnId']).isNotEmpty &&
      reading.root['turnId'] == row['turnId'] &&
      row['interaction'] != 'response' &&
      str(row['key']).isNotEmpty &&
      (row['detailCursor'] == null || row['detailCursor'] == row['key']) &&
      RegExp(r'^[0-9a-f]{24}$').hasMatch(str(row['version'])) &&
      RegExp(r'^[0-9a-f]{24}$').hasMatch(str(reading.root['version']));
  Future<Json> verify({Json? body}) async {
    if (!current || !valid) throw StateError('过程已变化');
    final page = await reading.process(previous: previous, next: next);
    final step = rows(
      page['rows'],
    ).where((r) => r['key'] == row['key']).singleOrNull;
    if (!current ||
        step == null ||
        ![
          'turnId',
          'key',
          'version',
          'role',
          'kind',
          'interaction',
          'detailCursor',
        ].every((k) => step[k] == row[k])) {
      throw StateError('执行步骤已更新');
    }
    if (body == null) return step;
    if (body['key'] != row['key'] ||
        body['version'] != row['version'] ||
        body['offset'] != 0) {
      throw StateError('正文来源已变化');
    }
    final fresh = await reading.body(step, 0, body['bodyLength']);
    if (!current ||
        fresh['text'] != body['text'] ||
        fresh['next'] != body['next']) {
      throw StateError('正文已变化');
    }
    return fresh;
  }
}
