import 'question_forms.dart';
import 'return_positions.dart';
import 'draft_quotes.dart';
import 'quote_reading.dart';
import 'quote_selection.dart';
import 'draft_cursor.dart';
import 'package:flutter/services.dart' show TextSelection;
import 'model_directory.dart';
import 'slash_input.dart';
import 'body_reader.dart';
import 'answers.dart';
import 'recent_delta.dart';
import 'reply_files.dart';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'attachments.dart';
import 'documents.dart';
import 'dart:convert';
import 'gateway.dart';
import 'message_queue.dart';
import 'transport.dart';
import 'workbench.dart';

part 'side_actions.dart';

final _id = RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$');
final _version = RegExp(r'^[a-f0-9]{24}$');
final _account = RegExp(r'^[a-f0-9]{64}$');
void _check(bool ok, [String why = '侧聊身份或状态已变化，请刷新后核对']) {
  if (!ok) throw StateError(why);
}

List<Json> _rows(dynamic value) {
  _check(value is List && rows(value).length == value.length);
  return rows(value);
}

extension SideAccess on Snapshot {
  bool get canListSides =>
      !deep &&
      _id.hasMatch(chat.id) &&
      meta['attachedParent'] == null &&
      meta['temporary'] != true &&
      meta['archived'] != true &&
      access['canUseSideChat'] == true &&
      caps['sideChat'] != false &&
      str(meta['cwd']).isNotEmpty;
  bool get canCreateSide =>
      canListSides &&
      writable &&
      _version.hasMatch(str(meta['sideVersion'])) &&
      meta['connecting'] != true;
}

bool _link(Json r, String parent) =>
    [
      'parentId',
      'attachedParentId',
      'attached_thread_parent_id',
    ].every((k) => !r.containsKey(k) || r[k] == parent) &&
    r['orphanedSideChat'] != true &&
    r['available'] != false &&
    r['readable'] != false &&
    obj(r['access'])['readable'] != false;

class SideThread {
  SideThread(this.parent, Json row)
    : chat = Chat(parent.entry, row),
      temporary = row['temporary'] == true {
    _check(
      _id.hasMatch(chat.id) &&
          chat.id != parent.id &&
          row['host'] == parent.entry.host &&
          (!row.containsKey('temporary') || row['temporary'] is bool) &&
          row[temporary ? 'parentId' : 'attachedParentId'] == parent.id &&
          _link(row, parent.id),
    );
  }
  final Chat parent, chat;
  final bool temporary;
  String get title => str(chat.row['title']).trim().isEmpty
      ? (temporary ? '临时侧聊' : '未命名侧聊')
      : chat.title;
  bool get archived =>
      chat.row['archived'] == true || chat.row['archived'] == 1;
  String get closeVersion => str(chat.row['closeVersion']);
  bool get closable =>
      temporary && !archived && _version.hasMatch(closeVersion);
  bool same(SideThread next) =>
      chat.key == next.chat.key &&
      parent.key == next.parent.key &&
      temporary == next.temporary &&
      !archived &&
      !next.archived &&
      chat.row['cwd'] == next.chat.row['cwd'];
  void validate(Json m) {
    final link = obj(m['attachedParent']);
    _check(
      !archived &&
          m['id'] == chat.id &&
          m['host'] == parent.entry.host &&
          _link(m, parent.id) &&
          link['id'] == parent.id &&
          link['host'] == parent.entry.host &&
          link['available'] == true &&
          (temporary
              ? m['temporary'] == true
              : m['temporary'] == null || m['temporary'] == false) &&
          m['archived'] != true &&
          m['archived'] != 1 &&
          (str(chat.row['cwd']).isEmpty || chat.row['cwd'] == m['cwd']) &&
          (!temporary || m['draftAccountIdentity'] == 'temporary:${chat.id}'),
    );
  }
}

class SideDirectory {
  SideDirectory(Chat parent, Json data)
    : multiple = data['multipleTemporary'] == true {
    _check(data['parentId'] == parent.id);
    final main = _rows(data['chats']);
    final extra = data.containsKey('additionalTemporary')
        ? _rows(data['additionalTemporary'])
        : <Json>[];
    _check(
      (multiple || !data.containsKey('additionalTemporary')) &&
          extra.length <= 7,
    );
    final ids = <String>{};
    var temp = false;
    for (final (i, row) in [...main, ...extra].indexed) {
      final c = SideThread(parent, row);
      _check(
        ids.add(c.chat.id) &&
            (i < main.length
                ? !(temp && c.temporary)
                : temp && c.temporary && !c.archived),
      );
      items.add(c);
      temp = temp || c.temporary;
    }
  }
  final bool multiple;
  final items = <SideThread>[];
  SideThread? find(String id) =>
      items.where((t) => t.chat.id == id).singleOrNull;
  bool get canAddTemporary =>
      items.where((t) => t.temporary).length < (multiple ? 8 : 1);
}

// Keep the root selected. Children never use its editor or delivery path.
class SideSpace {
  SideSpace(this.w) : root = w.view!, ticket = w.generation, scope = w.scope {
    _check(root.canListSides);
  }
  final Workbench w;
  final Snapshot root;
  final int ticket;
  final String scope;
  bool closed = false;
  bool get current =>
      !closed &&
      w.connected &&
      !w.suspended &&
      !w.pickerPaused &&
      w.generation == ticket &&
      w.scope == scope &&
      w.view?.binding == root.binding &&
      w.view?.canListSides == true;
  String get path => root.chat.route('side-chat');
  String get key => 'side:${jsonEncode([scope, root.binding])}';
  String childKey(SideThread t, String account) =>
      '$key:${jsonEncode([t.chat.key, t.temporary, account])}';
  void guard() => _check(current, '主聊已变化，请返回重新打开');
  Future<Snapshot> verifyRoot({
    void Function(Set<String>)? updateSupport,
  }) async {
    guard();
    final enabled = await w.api.authenticate(updateSupport: updateSupport);
    guard();
    _check(enabled.contains(root.chat.entry.id));
    final chat = await w.api.member(
      root.chat.entry,
      root.chat.id,
      offset: w.directoryOffset,
    );
    guard();
    _check(
      chat != null &&
          chat.key == root.chat.key &&
          chat.row['cwd'] == root.meta['cwd'],
    );
    final fresh = await w.api.recent(chat!);
    guard();
    _check(
      fresh.canListSides &&
          fresh.binding == root.binding &&
          fresh.chat.readOnly == root.chat.readOnly,
    );
    return fresh;
  }

  Future<SideDirectory> _list() async {
    guard();
    final data = await w.io.request('$path&view=native');
    guard();
    return SideDirectory(root.chat, data);
  }

  Future<SideDirectory> directory({void Function(bool)? support}) async {
    var advertised = false;
    await verifyRoot(
      updateSupport: (topics) => advertised = topics.contains('side-directory'),
    );
    final result = await _list();
    final entry = root.chat.entry;
    support?.call(
      advertised &&
          entry.family == 'codex' &&
          (entry.host == 'local' && entry.id == 'codex' ||
              entry.host == entry.id &&
                  RegExp(r'^codex:[0-9a-f]{32}$').hasMatch(entry.host)),
    );
    return result;
  }

  Stream<void> directoryChanges() {
    guard();
    final chat = root.chat;
    return w.io.updates([
      {
        'kind': 'side-directory',
        ...chat.entry.spec,
        'host': chat.entry.host,
        'id': chat.id,
      },
    ]);
  }

  Future<void> verifyThread(
    SideThread t, {
    bool write = false,
    void Function(Set<String>)? updateSupport,
  }) async {
    final parent = await verifyRoot(updateSupport: updateSupport);
    _check(!write || w.recovery.compose && parent.writable);
    final fresh = (await _list()).find(t.chat.id);
    _check(fresh != null && t.same(fresh), '原侧聊已失效或归属变化，未重新创建');
  }

  Future<String?> pending(String name) async {
    guard();
    final marker = await w.io.read('pending:$name');
    guard();
    return marker;
  }

  Future<void> acknowledge(String name, String marker) =>
      w.projectMutation(() async {
        await verifyRoot();
        _check(await pending(name) == marker);
        await w.io.save('pending:$name', null);
      });
  Future<T> dispatch<T>(
    String name,
    Json marker,
    bool Function() valid,
    Future<T> Function() post,
  ) async {
    _check(w.recovery.compose);
    _check(await pending(name) == null, '请先核对上次操作');
    guard();
    _check(valid() && w.projectWriteCurrent);
    final value = jsonEncode(marker);
    await w.io.save('pending:$name', value);
    if (!current || !w.projectWriteCurrent || !valid()) {
      if (await w.io.read('pending:$name') == value) {
        await w.io.save('pending:$name', null);
      }
      throw StateError('提交前目标已变化');
    }
    try {
      final result = await post();
      guard();
      _check(w.projectWriteCurrent);
      _check(await pending(name) == value);
      await w.io.save('pending:$name', null);
      return result;
    } catch (_) {
      throw StateError('操作结果待核对，请检查电脑端。不会自动重试。');
    }
  }

  Future<SideThread?> manage(
    Snapshot shown, {
    bool temporary = false,
    SideThread? end,
  }) => w.projectMutation(() async {
    final parent = await verifyRoot();
    final version = shown.meta['sideVersion'];
    bool valid() =>
        shown.binding == root.binding &&
        shown.canCreateSide &&
        parent.canCreateSide &&
        parent.meta['sideVersion'] == version &&
        w.view?.meta['sideVersion'] == version &&
        w.view?.canCreateSide == true;
    _check(valid());
    final directory = await _list();
    final action = end != null
        ? 'end-temporary'
        : temporary
        ? 'create-temporary'
        : 'create';
    final id = uuid.v4();
    String? memoryKey;
    if (end != null) {
      final fresh = directory.find(end.chat.id);
      _check(
        fresh != null &&
            end.same(fresh) &&
            end.closable &&
            fresh.closeVersion == end.closeVersion,
      );
      memoryKey = childKey(end, 'temporary:${end.chat.id}');
      _check(await pending(memoryKey) == null, '请先在这条侧聊核对未确认的操作');
    } else if (temporary) {
      _check(directory.canAddTemporary, '临时侧聊数量已达上限');
    }
    final body = {
      'action': action,
      'account': parent.account,
      'version': version,
      if (end != null) ...{
        'id': end.chat.id,
        'closeVersion': end.closeVersion,
      } else ...{
        'creationId': id,
        if (temporary && directory.multiple) 'newTemporary': true,
      },
    };
    return dispatch(key, {'action': action, 'id': id}, valid, () async {
      final result = await w.io.request(path, body);
      guard();
      final child = str(result['id']);
      _check(
        result['host'] == root.chat.entry.host &&
            result['parentId'] == root.chat.id &&
            _id.hasMatch(child) &&
            child != root.chat.id,
      );
      if (end != null) {
        _check(result['closed'] == true && child == end.chat.id);
        w.temporaryDrafts.remove(memoryKey);
        w.temporaryDrafts.remove('files:$memoryKey');
        w.temporaryDrafts.remove('quotes:$memoryKey');
        w.temporaryDrafts.remove('cursor:$memoryKey');
        w.temporaryDrafts.remove('receipt:$memoryKey');
        w.temporaryDrafts.remove('queue-editor:$memoryKey');
        return null;
      }
      _check(
        (result['temporary'] ?? false) == temporary &&
            directory.find(child) == null,
      );
      final created = (await this.directory()).find(child);
      _check(
        created != null && !created.archived && created.temporary == temporary,
      );
      return created;
    });
  });
}

class SideView {
  SideView(this.thread, this.snapshot) {
    thread.validate(snapshot.meta);
    _check(
      control.isEmpty ||
          control['parentId'] == thread.parent.id &&
              control['temporary'] == thread.temporary,
    );
    final page = _rows(snapshot.wire['rows']);
    _check(
      page.every((r) => str(r['key']).isNotEmpty) &&
          page.map((r) => r['key']).toSet().length == page.length,
    );
  }
  final SideThread thread;
  final Snapshot snapshot;
  Json get meta => snapshot.meta;
  Json get control => obj(meta['sideControl']);
  String get account => snapshot.account;
  String get proof => jsonEncode([
    snapshot.proof,
    control,
    snapshot.access,
    snapshot.caps,
    meta['modelProvider'],
  ]);
  bool get editable =>
      !thread.archived &&
      (thread.temporary || _account.hasMatch(account)) &&
      meta['connected'] == true &&
      meta['requests'] is List &&
      snapshot.caps['send'] != false &&
      snapshot.access['canSend'] == true &&
      snapshot.access['readOnly'] != true &&
      ![
        'readOnly',
        'activating',
        'connecting',
        'preview',
        'loadingHistory',
      ].any((k) => meta[k] == true);
  bool get idle =>
      editable &&
      meta['status'] == 'idle' &&
      (meta['requests'] as List).isEmpty;
  String get turn {
    final last = rows(snapshot.wire['rows']).lastOrNull;
    final id = snapshot.turn;
    return editable &&
            snapshot.active &&
            id.isNotEmpty &&
            id != 'history' &&
            id == control['turnId'] &&
            last?['turnId'] == id &&
            last?['turnStatus'] == 'inProgress' &&
            last?['role'] != 'error' &&
            [
              'thinking',
              'tool',
              'output',
              'running',
            ].contains(obj(meta['liveActivity'])['phase'])
        ? id
        : '';
  }

  String get activity => turn.isEmpty
      ? ''
      : const {
          'thinking': '思考中',
          'tool': '正在执行工具',
          'output': '正在输出',
          'running': '执行中',
        }[obj(meta['liveActivity'])['phase']]!;
  bool grant(String field) =>
      editable && _version.hasMatch(str(control[field]));
  bool get canUpload =>
      grant('uploadVersion') &&
      modes.isNotEmpty &&
      snapshot.caps['attachments'] != false;
  bool get canStop =>
      turn.isNotEmpty &&
      grant('stopVersion') &&
      snapshot.access['canInterrupt'] == true;
  bool get canModel =>
      idle &&
      grant('modelVersion') &&
      snapshot.access['canChangeModel'] == true;
  List<String> get modes => [
    if (idle && obj(snapshot.caps['sendModes'])['send'] != false) 'send',
    if (turn.isNotEmpty && (meta['requests'] as List).isEmpty)
      for (final m in ['queue', 'steer'])
        if (snapshot.caps[m] != false &&
            obj(snapshot.caps['sendModes'])[m] != false)
          m,
  ];
  List<Json> get cards => turn.isEmpty || snapshot.access['canApprove'] != true
      ? []
      : snapshot
            .approvalCards(rows(control['approvalVersions']))
            .where(
              (c) =>
                  c['method'] != planMethod &&
                  c['method'] != 'bridge/requestUserInputAsync',
            )
            .toList();
}

class SideReader {
  SideReader(
    this.space,
    this.thread, {
    this.expectedBinding,
    this.expectedIdentity,
  });
  final String? expectedIdentity;
  final String? expectedBinding;
  String? get binding => view?.snapshot.binding ?? expectedBinding;
  bool invalid = false;
  final SideSpace space;
  final SideThread thread;
  Workbench get w => space.w;
  SideView? view;
  final questionForms = QuestionForms();
  bool closed = false;
  final session = SessionStore();
  final pausedRows = <String, Json>{};
  String before = '';
  String get draft => session.editor.text ?? '';
  set draft(String value) => session.editor.text = value;
  TextSelection? get cursor => session.editor.selection;
  set cursor(TextSelection? value) => session.editor.selection = value;

  // Called after verifying the parent, side member, account and receipt.
  bool resumeEditor(SideReader previous, String? pending) {
    guard();
    _check(
      !invalid &&
          previous.binding == binding &&
          previous.thread.same(thread) &&
          previous.key == key &&
          previous.space.root.binding == space.root.binding,
    );
    final held = previous.session.editor;
    if (pending != null ||
        !view!.editable ||
        !w.recovery.compose ||
        !held.dirty && draft != held.text) {
      return false;
    }
    session.editor = held;
    _setCursor(held.selection);
    final changed = held.dirty;
    held.dirty = false;
    return changed;
  }

  DraftQuotes quotes = const DraftQuotes.empty();
  String get messageText => quotes.message(draft);
  Future<void> _storeQuotes(DraftQuotes next) async {
    guard();
    final name = 'quotes:$key', raw = next.encoded;
    if (thread.temporary) {
      if (raw == null) {
        w.temporaryDrafts.remove(name);
      } else {
        w.temporaryDrafts[name] = raw;
      }
    } else {
      await w.io.save(name, raw);
    }
    guard();
    quotes = next;
  }

  Future<void> removeQuote(DraftQuote quote) => w.projectMutation(() async {
    guard();
    _check(
      !invalid && view?.editable == true && await space.pending(key) == null,
    );
    await _storeQuotes(quotes.remove(quote));
  });
  List<Json> get messages => session.rows;
  set messages(List<Json> value) => session.rows = value;
  Map<String, Answer> answers = {};
  final bodies = BodyShelf();
  final replyFiles = ReplyFiles();
  void _updateReading(Json wire, List<Json> page) {
    final snapshot = view!.snapshot;
    bodies.retain(snapshot, messages);
    replyFiles.update(snapshot, wire, page, messages);
    answers = collectAnswers(
      messages,
      gaps: wire['gaps'] == true || snapshot.wire['gaps'] == true,
      newer: snapshot.wire['hasNewer'] == true,
      breaks: session.timeline.gaps,
      previous: answers,
    );
  }

  int _revision = 0;
  int _loss = 0, _verified = 0;
  bool get interrupted => _loss != _verified;
  bool get actionsPaused => interrupted || w.onlineActionsPaused;
  void interrupt() => _loss++;
  List<DraftAttachment> files = [];
  Future<Snapshot> verifyReading() async => (await _read()).snapshot;
  bool get current => !closed && space.current;
  void guard() => _check(current, '侧聊已切换');
  String get key => space.childKey(thread, view!.account);
  bool supportsStream = false;
  Stream<void> changes() {
    guard();
    _check(supportsStream && !invalid && view != null);
    final child = thread.chat;
    return w.io.updates([
      {
        'kind': 'session',
        ...child.entry.spec,
        'host': child.entry.host,
        'id': child.id,
      },
    ]);
  }

  void cancelObservation() {
    _revision++;
  }

  Future<SideView> _read({
    bool write = false,
    int? refreshTicket,
    void Function(Set<String>)? updateSupport,
  }) async {
    guard();
    await space.verifyThread(
      thread,
      write: write,
      updateSupport: updateSupport,
    );
    guard();
    final next = SideView(
      thread,
      refreshTicket != null && w.useDelta
          ? await w.api.refreshPage(
              thread.chat,
              view?.snapshot,
              () => current && refreshTicket == _revision,
              bodies: bodies,
            )
          : await w.api.recent(thread.chat),
    );
    guard();
    _check(binding == null || binding == next.snapshot.binding);
    _check(
      expectedIdentity == null ||
          expectedIdentity == bindingDigest(next.snapshot.binding),
    );
    return next;
  }

  Future<void> refresh() async {
    final ticket = ++_revision;
    final loss = _loss;
    final SideView next;
    var advertised = false;
    try {
      next = await _read(
        refreshTicket: ticket,
        updateSupport: (topics) => advertised = topics.contains('session'),
      );
    } on GatewayHttpFailure catch (failure) {
      if (ticket == _revision &&
          (failure.denied || const [400, 404, 410].contains(failure.status))) {
        invalid = true;
        if (current) w.rejectUnscopedRead(space.ticket, failure);
      }
      rethrow;
    } on StateError {
      if (ticket == _revision) invalid = true;
      rethrow;
    }
    if (ticket != _revision) return;
    if (!invalid &&
        view != null &&
        supportsStream == advertised &&
        samePayload(view!.snapshot.wire, next.snapshot.wire) &&
        samePayload(view!.snapshot.meta, next.snapshot.meta) &&
        samePayload(view!.snapshot.chat.row, next.snapshot.chat.row)) {
      if (next.snapshot.meta['loadingHistory'] != true) _verified = loss;
      return;
    }
    if (view != null && next.snapshot.meta['loadingHistory'] == true) return;
    final page = TimelineWindow.page(next.snapshot.wire);
    final cursor = page.isEmpty && next.snapshot.wire['hasMore'] != true
        ? ''
        : str(next.snapshot.wire['before']);
    final switching =
        view != null &&
        view!.snapshot.separateProse != next.snapshot.separateProse;
    final priorWindow = switching ? const TimelineWindow([]) : session.timeline;
    final result = priorWindow.recent(
      page,
      more: cursor.isNotEmpty || next.snapshot.wire['hasMore'] == true,
      anchor: session.protectedKey,
    );
    if (view == null) {
      final name = space.childKey(thread, next.account);
      await w.sideDraftWrites;
      final text = thread.temporary
          ? w.temporaryDrafts[name]
          : await w.io.read('draft:$name');
      final savedCursor = thread.temporary
          ? DraftCursor.parse(text ?? '', w.temporaryDrafts['cursor:$name'])
          : await w.cursors.read(name, text ?? '');
      final quoted = thread.temporary
          ? w.temporaryDrafts['quotes:$name']
          : await w.io.read('quotes:$name');
      final raw = thread.temporary
          ? w.temporaryDrafts['files:$name']
          : await w.io.read('files:$name');
      guard();
      if (ticket != _revision) return;
      final restored = DraftAttachment.restore(raw);
      _check(
        restored.every(
          (f) => f.reference == null && f.row['expectedImage'] == null,
        ),
      );
      quotes = DraftQuotes.restore(quoted);
      files = restored;
      draft = text ?? '';
      this.cursor = savedCursor;
    }
    final previous = view?.snapshot;
    final window = result.window.withContext(next.snapshot.wire);
    before = session.commit(
      window,
      result.keptHead
          ? before
          : identical(window, result.window)
          ? cursor
          : str(window.items.first['key']),
      sourceRows: next.snapshot.wire['index'] == null ? page.length : 0,
    );
    invalid = false;
    supportsStream = advertised;
    view = next;
    questionForms.sync(next.snapshot, next.cards);
    _updateReading(
      next.snapshot.wire,
      identical(window, result.window) ? page : window.items,
    );
    final base = session.timeline, focus = session.protectedKey;
    bool valid() =>
        current &&
        ticket == _revision &&
        !invalid &&
        identical(view, next) &&
        identical(base, session.timeline) &&
        focus == session.protectedKey;
    try {
      final patch = await base.recheck(
        w.api,
        previous,
        next.snapshot,
        focus,
        () => current && ticket == _revision && identical(view, next),
      );
      if (patch != null && valid()) {
        before = session.commit(patch.window, before);
        _updateReading(patch.wire, patch.page);
      }
      if (current &&
          ticket == _revision &&
          !invalid &&
          next.snapshot.meta['loadingHistory'] != true) {
        _verified = loss;
      }
    } catch (error) {
      if (current && ticket == _revision) _rejectPage(error);
      rethrow;
    }
  }

  void _rejectPage(Object error) {
    if (error is ReadingRevoked ||
        error is GatewayIdentityRejected ||
        error is GatewayHttpFailure && error.denied) {
      invalid = true;
      if (current && error is GatewayHttpFailure) {
        w.rejectUnscopedRead(space.ticket, error);
      }
      session.releaseOnline();
      pausedRows.clear();
      replyFiles.reset();
      bodies.clear();
      answers = {};
    }
  }

  bool trimTimeline() {
    if (!current || invalid || view == null) return false;
    final previous = session.timeline;
    before = session.commit(previous, before, pressure: true);
    if (identical(previous, session.timeline)) return false;
    _updateReading(const {}, const []);
    return true;
  }

  Future<void> older({String? gap}) async {
    final base = session.timeline;
    if (gap != null && !base.gaps.contains(gap)) return;
    final cursor = gap ?? before, ticket = ++_revision;
    _check(cursor.isNotEmpty && view != null);
    final Json data;
    try {
      try {
        await space.verifyThread(thread);
      } on StateError {
        throw ReadingRevoked();
      }
      guard();
      if (ticket != _revision) return;
      data = await w.api.page(
        thread.chat,
        'mode=older&limit=50&before=${encode(cursor)}',
        prose: view!.snapshot.separateProse,
      );
      guard();
      if (ticket != _revision) return;
      final meta = obj(data['meta']);
      if (meta.isNotEmpty) {
        try {
          thread.validate(meta);
        } on StateError {
          throw ReadingRevoked();
        }
      }
      if (data['readable'] == false ||
          meta['readable'] == false ||
          obj(meta['access'])['readable'] == false ||
          [meta, data].any(
            (m) =>
                m['draftAccountIdentity'] != null &&
                m['draftAccountIdentity'] != view!.account,
          ) ||
          ['owner', 'provider', 'auth', 'modelProvider'].any(
            (k) => meta.containsKey(k) && meta[k] != view!.snapshot.meta[k],
          )) {
        throw ReadingRevoked();
      }
    } catch (error) {
      if (current && ticket == _revision) _rejectPage(error);
      rethrow;
    }
    _check(
      data['reset'] != true &&
          data['pending'] != true &&
          data['scanReset'] != true &&
          data['before'] != cursor,
    );
    final keys = messages.map((r) => r['key']).toSet();
    final page = _rows(data['rows']);
    _check(
      page.every((r) => str(r['key']).isNotEmpty) &&
          page.map((r) => r['key']).toSet().length == page.length,
    );
    final older = gap == null
        ? page.where((r) => keys.add(r['key'])).toList()
        : page;
    final head = str(data['before']);
    if (!identical(base, session.timeline)) return;
    final next = gap == null
        ? base.prepend(older)
        : base.fill(gap, page, more: head.isNotEmpty);
    before = session.commit(
      next,
      gap == null ? head : before,
      incoming: older.firstOrNull?['key'],
    );
    _updateReading(data, older);
  }

  Future<void> quote(
    String text, {
    Answer? answer,
    Json? row,
    TextSelection? selection,
  }) async {
    _check((answer == null) != (row == null));
    final ticket = w.generation;
    await _commitQuote(
      answer?.key ?? str(row?['key']),
      answer?.parts ?? [row!],
      () => answer != null
          ? answers[answer.key]?.signature == answer.signature
          : messages.any((r) => sameQuoteRow(row!, r)),
      () async {
        final original = answer != null
            ? await answer.resolve(w, ticket, side: this)
            : str(row!['text']);
        final selected = QuoteSlice(original, selection).resolve(original);
        _check(selected == text, '选中文字已变化，请重新选择');
        return selected;
      },
    );
  }

  Future<void> quoteReading(ReadingQuote source, QuoteSlice selection) async {
    _check(identical(source.reading.side, this));
    await _commitQuote(
      source.sourceKey,
      [source.reading.root],
      () => source.current,
      () => source.resolve(selection),
    );
  }

  Future<void> _commitQuote(
    String sourceKey,
    List<Json> originals,
    bool Function() currentSource,
    Future<String> Function() resolve,
  ) async {
    guard();
    _check(
      !invalid &&
          view?.editable == true &&
          currentSource() &&
          !actionsPaused &&
          !w.suspended &&
          !w.pickerPaused &&
          w.recovery.compose,
    );
    final initial = draft, initialQuotes = quotes;
    final snapshot = view!.snapshot;
    final text = await resolve();
    final source = await verifyReading();
    final pending = await space.pending(key);
    guard();
    final recent = rows(source.wire['rows']);
    for (final original in originals) {
      final matches = recent.where((r) => r['key'] == original['key']);
      if (matches.isNotEmpty) {
        _check(sameQuoteRow(original, matches.singleOrNull));
      }
    }
    bool currentDraft() =>
        view?.editable == true &&
        !invalid &&
        !actionsPaused &&
        !w.suspended &&
        !w.pickerPaused &&
        w.recovery.compose &&
        initial == draft &&
        initialQuotes == quotes &&
        currentSource() &&
        view!.snapshot.binding == snapshot.binding &&
        view!.snapshot.wire['sourceVersion'] == snapshot.wire['sourceVersion'];
    _check(
      currentDraft() &&
          pending == null &&
          !w.busy &&
          !w.projectBusy &&
          w.pending.isEmpty &&
          source.binding == snapshot.binding &&
          source.wire['sourceVersion'] == snapshot.wire['sourceVersion'] &&
          source.access['canSend'] == true &&
          source.access['readOnly'] != true &&
          source.meta['readOnly'] != true &&
          source.meta['connected'] == true,
      '侧聊或草稿已变化，请刷新后重试',
    );
    await w.projectMutation(() async {
      guard();
      _check(currentDraft());
      await _storeQuotes(quotes.add(text, sourceKey));
    });
  }

  void rememberCursor(String text, TextSelection selection) {
    if (!current ||
        invalid ||
        view == null ||
        text != draft ||
        !DraftCursor.valid(text, selection)) {
      return;
    }
    final next = DraftCursor.position(text, selection);
    if (cursor != next) _setCursor(next);
  }

  void _setCursor(TextSelection? next) {
    cursor = next;
    if (thread.temporary) {
      final raw = DraftCursor.encode(draft, next);
      if (raw == null) {
        w.temporaryDrafts.remove('cursor:$key');
      } else {
        w.temporaryDrafts['cursor:$key'] = raw;
      }
    } else {
      w.cursors.write(key, draft, next);
    }
  }

  Future<void> edit(String text, {TextSelection? selection}) async {
    guard();
    _check(!invalid && view?.editable == true && !w.projectBusy);
    draft = text;
    final next = DraftCursor.position(text, selection);
    if (cursor != null || next != null) _setCursor(next);
    await _save(text);
  }

  Future<void> _save(String text) async {
    if (thread.temporary) {
      if (text.isEmpty) {
        w.temporaryDrafts.remove(key);
      } else {
        w.temporaryDrafts[key] = text;
      }
    } else {
      await w.saveSideDraft(key, text);
    }
  }

  Future<SideView> verify(SideView shown) async {
    final loss = _loss;
    _check(!actionsPaused, '正在恢复连接');
    final fresh = await _read(write: true);
    _check(
      !actionsPaused &&
          loss == _loss &&
          !invalid &&
          view?.proof == shown.proof &&
          fresh.proof == shown.proof &&
          fresh.editable &&
          fresh.turn == shown.turn &&
          _account.hasMatch(space.root.account),
    );
    return fresh;
  }

  Json scope(SideView v, String version) => {
    'id': thread.chat.id,
    'temporary': thread.temporary,
    'account': v.account,
    'parentAccount': space.root.account,
    'version': version,
  };
  bool scoped(Json result, String version) =>
      result['version'] == version &&
      result['host'] == thread.parent.entry.host &&
      result['id'] == thread.chat.id &&
      result['parentId'] == thread.parent.id &&
      result['temporary'] == thread.temporary;
  Future<Json> query(
    SideView v,
    String type, {
    bool refresh = false,
    String receipt = '',
  }) async {
    guard();
    final version = str(
      v.control[type == 'models' ? 'modelVersion' : 'queueVersion'],
    );
    _check(
      _version.hasMatch(version) &&
          (type == 'queue' || type == 'models' && v.canModel) &&
          (receipt.isEmpty || type == 'queue' && _id.hasMatch(receipt)),
    );
    final data = await w.io.request(
      '${space.path}&view=$type&id=${thread.chat.id}&temporary=${thread.temporary}&version=$version'
      '${refresh ? '&refresh=true' : ''}${receipt.isEmpty ? '' : '&receipt=$receipt'}',
    );
    guard();
    _check(
      scoped(data, version) &&
          data['parentAccount'] == space.root.account &&
          view?.proof == v.proof,
    );
    if (type == 'models') {
      _check(
        data['account'] == v.account && _version.hasMatch(str(data['catalog'])),
      );
      return data;
    }
    final page = obj(data['page']);
    _check(
      page['draftAccountIdentity'] == v.account &&
          page['identityPending'] != true,
    );
    return page;
  }

  Future<ModelDirectory> modelDirectory(
    SideView shown, {
    bool refresh = false,
  }) async => ModelDirectory(
    await models(shown, refresh: refresh),
    deep: false,
    model: str(shown.meta['model']),
    effort: str(shown.meta['effort']),
  );
  Future<Json> models(SideView shown, {bool refresh = false}) async {
    final v = await verify(shown);
    var result = await query(v, 'models', refresh: refresh);
    if (!refresh && result['fresh'] != true) {
      result = await query(v, 'models', refresh: true);
    }
    _check(result['fresh'] == true);
    return result;
  }

  Future<void> act(
    SideView shown,
    String action, [
    Json args = const {},
  ]) => w.projectMutation(() async {
    final original = draft, quoted = quotes;
    final loss = _loss;
    final text = messageText;
    if (['send', 'queue', 'steer'].contains(action)) {
      _check(!SlashInput(original).reserved, '请先处理侧聊指令');
    }
    final fresh = await verify(shown);
    await w.sideDraftWrites;
    guard();
    final id = uuid.v4();
    final sending = ['send', 'queue', 'steer'].contains(action);
    String path = space.path;
    final Json body;
    if (sending) {
      _check(
        fresh.modes.contains(action) &&
            (text.trim().isNotEmpty || files.isNotEmpty) &&
            ready &&
            quoted.fits(original),
      );
      path = thread.chat.route('send');
      body = {
        'id': id,
        'mode': action,
        'text': text,
        'skills': <String>[],
        'workMode': action == 'steer' ? null : 'default',
        'uiLocale': 'zh-CN',
        'attachments': [for (final f in files) f.id],
      };
    } else if (action == 'model-choice') {
      final catalog = await modelDirectory(shown);
      _check(catalog.matches(args) && view?.proof == shown.proof);
      body = {
        ...scope(fresh, fresh.control['modelVersion']),
        'action': action,
        'model': args['model'],
        'effort': args['effort'],
        'catalog': args['catalog'],
      };
    } else if (action == 'interrupt-turn') {
      _check(fresh.canStop);
      body = {
        ...scope(fresh, fresh.control['stopVersion']),
        'action': action,
        'turnId': fresh.turn,
      };
    } else {
      _check(action == 'reply-request');
      final card = fresh.cards
          .where(
            (r) =>
                r['id'] == args['requestId'] && r['version'] == args['version'],
          )
          .singleOrNull;
      _check(card != null && validReply(card, obj(args['response']), false));
      body = {
        ...scope(fresh, card!['version']),
        'action': action,
        'turnId': fresh.turn,
        'requestId': card['id'],
        'response': args['response'],
      };
    }
    if (sending && thread.temporary) {
      _check(await space.pending(key) == null);
      w.temporaryDrafts['receipt:$key'] = draftHash;
    }
    await space.dispatch(
      key,
      {
        'id': id,
        'action': action,
        if (sending && !thread.temporary) 'draftHash': draftHash,
      },
      () =>
          current &&
          !actionsPaused &&
          loss == _loss &&
          shown.proof == view?.proof &&
          draft == original &&
          quotes == quoted,
      () async {
        final result = await w.io.request(path, body);
        guard();
        if (sending) {
          _check(
            result['id'] == id && acceptedMessage.contains(result['status']),
          );
          _check(draft == original && quotes == quoted);
          await clearDraft();
        } else if (action == 'model-choice') {
          _check(
            scoped(result, body['version']) && result['status'] == 'applied',
          );
        } else {
          _check(
            result['id'] == thread.chat.id &&
                result['turnId'] == fresh.turn &&
                result['version'] == body['version'] &&
                result['status'] ==
                    (action == 'interrupt-turn' ? 'requested' : 'submitted'),
          );
        }
      },
    );
  });
}
