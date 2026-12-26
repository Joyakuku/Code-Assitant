import 'release_controller.dart';
import 'provider_quota.dart';
import 'ui_timing.dart';
import 'question_forms.dart';
import 'terminal_editor.dart';
import 'project_positions.dart';
import 'return_positions.dart';
import 'side_position.dart';
import 'task_position.dart';
import 'side_chat.dart' show SideAccess, SideReader, SideView;
import 'background.dart';
import 'draft_quotes.dart';
import 'draft_usage.dart';
import 'draft_cursor.dart';
import 'outbox.dart';
import 'pending_action.dart';
import 'slash_input.dart';
import 'body_reader.dart';
import 'preview_cache.dart';
import 'timing.dart';
import 'agent_notice.dart';
import 'model_directory.dart' show ModelDirectory;
import 'answers.dart';
import 'recent_delta.dart';
import 'task_alerts.dart';
import 'reply_files.dart';
import 'reply_layout.dart';
import 'reading_journal.dart';
import 'reading.dart'
    show Reading, readBodyPage, isProcess, isReasoning, legacyReply;
import 'turn_review.dart' show TurnChanges, TurnReview;
import 'history_image.dart' show attachmentLabels;
import 'offline.dart';
import 'preferences.dart';
import 'reading_position.dart';
import 'turn_folding.dart';
import 'message_queue.dart';
import 'composer.dart';
import 'deepseek.dart';
import 'delivery.dart';
import 'tasks.dart';
import 'project.dart' show projectPath;
import 'attachments.dart';
import 'documents.dart';
import 'dart:typed_data';
import 'dart:async';
import 'dart:io' show HandshakeException, HttpException;
import 'dart:convert';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters, TextSelection;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'gateway.dart';
import 'history_scan.dart';
import 'transport.dart';

part 'root_feed.dart';
part 'route_recovery.dart';
part 'history_paging.dart';
part 'network_probe.dart';
part 'quota_controller.dart';
part 'draft_files.dart';
part 'desktop_attach.dart';
part 'recovery.dart';
part 'startup.dart';
part 'session_resume.dart';
part 'session_store.dart';
part 'timeline_window.dart';
part 'session_runtime.dart';
part 'background_sync.dart';
part 'launch_reading.dart';
part 'workspace_alerts.dart';
part 'offline_sync.dart';
part 'queue_actions.dart';
part 'outbox_actions.dart';
part 'workspace_preferences.dart';

final transportProvider = Provider<Transport>((_) => PrivateTransport());
final workbenchProvider = ChangeNotifierProvider(
  (ref) => Workbench(ref.watch(transportProvider))..init(),
);

class Workbench extends ChangeNotifier {
  Workbench(this.io, {AlertPort? alertPort, BackgroundHost? backgroundHost})
    : alerts = alertPort ?? (io is PrivateTransport ? AndroidAlerts() : null) {
    final owner =
        backgroundHost ?? (io is PrivateTransport ? AndroidBackground() : null);
    _background = owner == null ? null : _BackgroundSync(this, owner);
    if (io case final PrivateTransport port) {
      port.onRouteChanged = _nativeRouteChanged;
    }
  }

  void _nativeRouteChanged() {
    if (!_disposed &&
        connected &&
        view != null &&
        !suspended &&
        !pickerPaused) {
      _readInterrupted(const PrivateRouteChanged());
    }
  }

  late final _BackgroundSync? _background;
  late final releases = ReleaseController(io);
  late final quota = QuotaController(this);
  void _startReleases(int owner) {
    bool active() =>
        owner == connection &&
        connected &&
        !suspended &&
        !pickerPaused &&
        !recovering &&
        !_disposed &&
        api.supportsReleases;
    if (!active()) return;
    releases.attach(scope, active, () async {
      bool idle() =>
          active() &&
          !busy &&
          !projectBusy &&
          !outbox.occupied &&
          !reading &&
          !joiningWindow &&
          pending.isEmpty &&
          view?.active != true &&
          openedSide == null &&
          temporaryDrafts.values.every((v) => v.isEmpty) &&
          terminalEditors.isEmpty &&
          _editorWrites == null;
      if (!idle()) return false;
      final key = draftKey;
      await sideDraftWrites;
      if (!idle() || key != draftKey) return false;
      final saved = await io.read('draft:$key') ?? '';
      return idle() && key == draftKey && (view == null || saved == draft);
    });
  }

  String get backgroundStatus => _background?.status ?? '';
  SideReader? openedSide;
  final AlertPort? alerts;
  AlertFeed? _feed;
  int _tap = 0;
  String alertStatus = '';
  void trimMemory() {
    previews.clear();
    previewRows = const [];
    // Keep the mounted rows, anchor and complete visible text. The next sync
    // can always request a full bounded page instead of these delta hints.
    if (displayReading case final WarmReading local) {
      local.retained = const {};
    }
    if (view == null || suspended || pickerPaused || joiningWindow) return;
    final previous = session.timeline;
    before = session.commit(previous, before, pressure: true);
    final changed = !identical(previous, session.timeline);
    if (changed) _updateReading(view!, const {}, const []);
    if (openedSide?.trimTimeline() == true || changed) notifyListeners();
  }

  void _alertChanged() => notifyListeners();
  late final timing = TimingLog(
    io is PrivateTransport ? (io as PrivateTransport).networkTiming : null,
  );
  final previews = PreviewCache();
  PreviewStore? previewStore;
  void Function(Stage)? _connecting;
  Visit? _visit;
  void Function(Stage)? _opening;
  final Transport io;
  final projectPositions = ProjectPositions();
  final sideReturns = ReturnPositions<SideReturn>();
  final taskReturns = ReturnPositions<TaskReturn>();
  final terminalEditors = <String, TerminalEditor>{};
  late final cursors = DraftCursors(io);
  final session = SessionStore();
  TextSelection? get cursor => session.editor.selection;
  set cursor(TextSelection? value) => session.editor.selection = value;
  String get draft => session.editor.text ?? '';
  set draft(String value) => session.editor.text = value;
  final temporaryDrafts = <String, String>{};
  // Queue drafts compare and replace their prior record under the same lock.
  Future<void>? _editorWrites;
  Future<void> serializeEditor(Future<void> Function() change) {
    final pending = (_editorWrites ?? Future<void>.value()).then(
      (_) => change(),
    );
    final done = pending.catchError((Object _) {});
    _editorWrites = done;
    done.then((_) {
      if (identical(done, _editorWrites)) {
        _editorWrites = null;
        _routeRecovery.wake();
      }
    });
    return pending;
  }

  Future<void> sideDraftWrites = Future.value();
  Future<void> saveSideDraft(String key, String text) {
    final save = sideDraftWrites.then(
      (_) => io.save('draft:$key', text.isEmpty ? null : text),
    );
    sideDraftWrites = save.catchError((Object _) {});
    return save;
  }

  late final library = OfflineLibrary(io, cursors: cursors);
  bool archiveAvailable = false;
  RecoverySettings recovery = const RecoverySettings();
  bool savingRecovery = false;
  String recoveryError = '';
  String? _recoveryRaw;
  LaunchReading? get launchReading => session.local;
  set launchReading(LaunchReading? value) {
    session.local = value;
    if (view == null) session.editor = value?.editor ?? SessionEditor();
  }

  WarmReading? _pickerReading;
  _ReadySignal? _waitingHistory;
  _WarmRetry? _resumeRetry;
  Future<Map<String, String?>?>? _editorBatch;
  String? _editorOwner;
  // While locating a previously visible older row the verified editor and
  // subscriptions are live, but the timeline keeps the previous reading window.
  _HistoryRetry? _history;
  void _historyChanged() => notifyListeners();
  bool _joiningWindow = false;
  bool get joiningWindow =>
      _joiningWindow &&
      !pickerPaused &&
      view != null &&
      launchReading?.editorKey == draftKey;
  LaunchReading? get displayReading => pickerPaused
      ? _pickerReading
      : view == null || joiningWindow
      ? launchReading
      : null;
  void Function(Stage)? resumeTiming;
  void beginForeground() {
    if (suspended || pickerPaused) {
      resumeTiming ??= timing.start(Stage.resume);
    }
  }

  Future<void> resumeSession() async {
    if (!suspended || !WidgetsBindingState.foreground || _disposed) return;
    suspended = false;
    if (launchReading is WarmReading && _resume == null) {
      await retryReading();
      return;
    }
    await connect('https://$host', resuming: true);
  }

  Future<void> _resumeAfterRoute(_ResumeBudget? previous) async {
    final target = _resume;
    if (target == null) return resumeSession();
    suspended = false;
    if (previous == null) {
      // Replace the first confirmed stale socket immediately. A second
      // change on the same fresh reader must wait for its next slot.
      return _connect(
        'https://$host',
        resuming: true,
        budget: _ResumeBudget(used: 1),
      );
    }
    final owner = DraftUsage.owner(target.scope);
    final opportunity = _resumeOpportunity(
      const PrivateRouteChanged(),
      previous,
      owner,
    );
    if (opportunity == null) {
      error = '暂时离线';
    } else {
      _scheduleResumeRetry(opportunity, owner);
    }
    notifyListeners();
  }

  bool _screenEnabled = false, savingScreen = false, resumingScreen = false;
  int? _screenSuppressed;
  TurnLayout? get _screenLayout => session.layout;
  set _screenLayout(TurnLayout? value) => session.layout = value;
  Map<(String, String, String), List<Json>> get _screenComments =>
      session.comments;
  Map<String, String> get _headers => session.headers;
  List<(String, String)> get _expanded => session.expanded;
  set _expanded(List<(String, String)> value) => session.expanded = value;
  List<(String, String)> get restoredTurns => _expanded;
  Timer? _screenTimer;
  String? _lastScreen;
  late final ReadingJournal? _journal =
      io is ReadingPort &&
          const bool.fromEnvironment('ANDROID_READING_V2', defaultValue: true)
      ? ReadingJournal(io as ReadingPort)
      : null;
  String? _migratedHost;
  String? _lastLiveKey;
  bool _wasActive = false;
  bool _unreadTail = false;
  Timer? _passiveSave;

  Future<void> _screenWrites = Future.value();
  Future<void> get screenSaved => _screenWrites;
  List<Json> previewRows = const [];
  void _changedRecovery() => notifyListeners();
  Timer? _syncTimer;
  int? _syncing;
  String syncIssue = '', _synced = '';
  void _offlineChanged() => notifyListeners();
  late Gateway api;
  List<String> computers = [];
  final _aliases = <String, String>{};
  final _loadingAliases = <String>{};
  bool namingComputer = false;
  String alias(String name) => _aliases[name] ?? '';
  String computerLabel(String name) => _aliases[name] ?? name.split('.').first;
  static bool validAlias(String label) =>
      label.characters.length <= 80 &&
      !RegExp(
        r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',
      ).hasMatch(label);

  Future<void> renameComputer(String name, String value, int ticket) async {
    final label = value.trim();
    if (ticket != connection ||
        !computers.contains(name) ||
        removingComputer ||
        namingComputer ||
        phase.isNotEmpty ||
        !validAlias(label)) {
      throw StateError('无法保存电脑名称');
    }
    namingComputer = true;
    notifyListeners();
    try {
      final key = 'computer-name:$name';
      await io.save(key, label.isEmpty ? null : label);
      if ((await io.read(key) ?? '') != label) throw StateError('名称保存未确认');
      _loadingAliases.remove(name);
      if (label.isEmpty) {
        _aliases.remove(name);
      } else {
        _aliases[name] = label;
      }
    } finally {
      namingComputer = false;
      notifyListeners();
    }
  }

  DisplayPreferences preferences = const DisplayPreferences();
  bool preferencesInvalid = false, savingPreferences = false;
  String? _rawPreferences;
  ({String scope, String? chat, String? binding, Set<String>? questions})?
  _resume;
  // A failed transport can leave only a target when previews are disabled.
  // Never use this to restore content or to grant online capabilities.
  bool get awaitingResume =>
      !connected &&
      !suspended &&
      phase.isEmpty &&
      (_resume?.binding != null || launchReading is WarmReading);

  String? _expectedBinding;
  void _changedPreferences() {
    _scheduleSync();
    if (connected &&
        !savingPreferences &&
        !preferencesInvalid &&
        preferences.startup == 'empty') {
      _forgetScreen(host);
    }
    _syncFeed();
    _background?.prepare();
    notifyListeners();
  }

  List<DraftAttachment> files = const [];
  Composition composition = Composition();
  Future<void> configure(Snapshot s, int ticket, Composition next) =>
      projectMutation(() async {
        final key = draftKey;
        void guard() {
          if (generation != ticket ||
              view?.binding != s.binding ||
              !connected ||
              !view!.supportsSkills &&
                  next.skills.any((v) => !composition.skills.contains(v)) ||
              next.mode == 'plan' &&
                  composition.mode != 'plan' &&
                  !view!.supportsPlan) {
            throw StateError('草稿选项已变化');
          }
        }

        guard();
        await io.save('composition:$key', next.encoded);
        guard();
        composition = next;
      });

  Future<SkillPage> skills(
    Snapshot s,
    int ticket,
    List<String> ids, {
    String query = '',
    int offset = 0,
    bool reload = false,
  }) async {
    if (!s.supportsSkills) throw StateError('无法使用技能');
    final fresh = await verifyTarget(s, ticket);
    final page = await readSkills(
      io,
      fresh,
      ids,
      query: query,
      offset: offset,
      refresh: reload,
    );
    if (ticket != generation ||
        view?.binding != s.binding ||
        !view!.supportsSkills) {
      throw StateError('技能目录已变化');
    }
    return page;
  }

  Future<PermissionCatalog> permissions(Snapshot s, int ticket) async {
    if (!s.canPermissions || ticket != generation || view?.proof != s.proof) {
      throw StateError('权限已变化');
    }
    final wire = await io.request(
      s.chat.route(s.deep ? 'access' : 'permissions'),
    );
    final fresh = await verifyTarget(s, ticket);
    if (fresh.proof != s.proof || view?.proof != s.proof) {
      throw StateError('会话已变化');
    }
    return PermissionCatalog(fresh, wire);
  }

  void _replaceFiles(List<DraftAttachment> value) {
    files = List.unmodifiable(value);
    notifyListeners();
  }

  // Keep the picker's original proof for verifyTarget, but paint only inert
  // content while its document result is waiting for a verified connection.
  bool picking = false;
  Completer<bool>? _resumePicker;
  Object? _pickerAttempt;
  Future<void>? _closing;
  Future<void> _parkTransport() {
    final transport = io;
    return transport is SuspendableTransport
        ? (transport as SuspendableTransport).park()
        : transport.close();
  }

  bool get pickerPaused => _resumePicker != null;
  void pausePicker() {
    if (!picking || pickerPaused && _pickerAttempt == null) return;
    _clearRecoveryNotice();
    _pickerAttempt = null;
    resumeTiming = null;
    _stopFeed();
    _stopRoot();
    _background?.reset();
    _closing = _parkTransport();
    if (!pickerPaused) {
      try {
        _pickerReading = WarmReading.fromSession(this);
      } catch (_) {
        _pickerReading = null;
      }
    }
    _resumePicker ??= Completer<bool>();
    bodies.clear();
    previews.clear();
    notifyListeners();
  }

  Future<void> resumePicker() async {
    final done = _resumePicker, ticket = generation;
    if (done == null ||
        done.isCompleted ||
        _pickerAttempt != null ||
        !WidgetsBindingState.foreground) {
      return;
    }
    final attempt = _pickerAttempt = Object();
    bool current() =>
        attempt == _pickerAttempt &&
        generation == ticket &&
        done == _resumePicker &&
        !done.isCompleted;
    final reading = _pickerReading;
    if (reading != null) _startRecoveryNotice();
    final partition = reading != null && library.supported
        ? _checkPartition(reading, connection, active: current)
        : null;
    try {
      await _closing;
      if (!current()) return;
      if (io is PrivateTransport) {
        await (io as PrivateTransport).connect(host, (_) {}, restoreOnly: true);
      } else {
        await io.connect(host, (_) {});
      }
      if (partition != null) await partition;
      if (!current()) return;
      Set<String> topics = const {};
      final fresh = await verifyTarget(
        view!,
        ticket,
        writable: false,
        active: current,
        updateSupport: (value) => topics = value,
      );
      if (!current()) return;
      checkReading(fresh, view);
      final local = _pickerReading;
      _clearRecoveryNotice();
      _resumePicker = null;
      _pickerReading = null;
      if (local != null &&
          local.editorKey == draftKey &&
          fresh.binding == view?.binding) {
        if (local.moved) unawaited(remember(local.currentMark));
        if (local.completed case final shelf?) bodies.resumeText(shelf, fresh);
        _persistLocalEditor(local);
      }
      _syncFeed();
      _background?.prepare();
      watch(topics: topics);
      resumeTiming?.call(Stage.sessionVerified);
      if (canSubmit) resumeTiming?.call(Stage.sendReady);
      done.complete(true);
      notifyListeners();
    } catch (failure) {
      if (partition != null && transientReadFailure(failure)) await partition;
      if (current()) {
        done.complete(false);
        _resumePicker = null;
        if (transientReadFailure(failure)) launchReading = _pickerReading;
        if (failure is GatewayIdentityRejected ||
            failure is GatewayHttpFailure && failure.denied) {
          _accessDenied();
          return;
        }
        await disconnect(keepReading: launchReading != null);
        if (!connected && phase.isEmpty) {
          error = '文件选择返回后未能核验原电脑，请重新连接';
          notifyListeners();
        }
      }
    } finally {
      if (_pickerAttempt == attempt) _pickerAttempt = null;
    }
  }

  Future<T> withPicker<T>(Future<T> Function() select) async {
    if (picking || !connected || view == null) throw StateError('选择器不可用');
    picking = true;
    final ticket = generation, binding = view!.binding;
    T? result;
    try {
      try {
        result = await select();
      } finally {
        final resume = _resumePicker;
        if (resume != null && !await resume.future) throw StateError('已离开原会话');
      }
      if (ticket != generation || !connected || binding != view?.binding) {
        throw StateError('已离开原会话');
      }
      return result as T;
    } catch (_) {
      if (result is Document) await result.close();
      rethrow;
    } finally {
      picking = false;
      _routeRecovery.wake();
    }
  }

  Outbox outbox = const Outbox.empty();
  DraftQuotes quotes = const DraftQuotes.empty();
  String get messageText => quotes.message(draft);
  Future<void> changeQuotes(DraftQuotes next, int ticket) =>
      projectMutation(() async {
        final key = draftKey;
        void guard() {
          if (ticket != generation ||
              !connected ||
              view?.writable != true ||
              key != draftKey ||
              !recovery.compose) {
            throw StateError('会话或引用权限已变化');
          }
        }

        guard();
        await io.save('quotes:$key', next.encoded);
        guard();
        quotes = next;
      });

  String host = '', phase = '', error = '', pending = '', before = '';
  String? _mismatchedApproval;
  PendingAction get pendingAction =>
      PendingAction.identify(pending, mismatch: pending == _mismatchedApproval);
  bool connected = false, busy = false, reading = false, suspended = false;
  // Serializes project mutations across all routes, including a dialog being
  // dismissed while its request is still in flight.
  bool projectBusy = false;
  Object? _projectPermit;

  // The same conversation can regain access after an interruption. An
  // earlier user action must never borrow the freshly verified grant.
  Object? get writePermit =>
      !_disposed &&
          connected &&
          !onlineActionsPaused &&
          !runtime.hidden &&
          !suspended &&
          !pickerPaused &&
          WidgetsBindingState.foreground
      ? (connection, generation, _displayEpoch, _writeEpoch)
      : null;
  bool get projectWriteCurrent =>
      _projectPermit != null && _projectPermit == writePermit;

  Future<T> projectMutation<T>(Future<T> Function() operation) async {
    if (busy || projectBusy || pending.isNotEmpty) {
      throw StateError('请先核对正在进行的操作');
    }
    projectBusy = true;
    // Local-only draft edits remain possible when there is no online permit.
    // Each remote dispatch checks this permit after its last async operation.
    _projectPermit = writePermit;
    notifyListeners();
    try {
      return await operation();
    } finally {
      _projectPermit = null;
      projectBusy = false;
      if (connected) notifyListeners();
    }
  }

  Entry? entry;
  List<Chat> chats = [];
  int directoryOffset = 0;
  bool moreChats = false, loadingChats = false;
  String directoryError = '';
  int _listing = 0;
  Chat? selected;
  Snapshot? view;
  var questionForms = QuestionForms();
  List<Json> get messages => session.rows;
  set messages(List<Json> value) => session.rows = value;
  Map<String, Answer> answers = {};
  final bodies = BodyShelf();
  final replyFiles = ReplyFiles();
  void _updateReading(Snapshot s, Json wire, List<Json> page) {
    _screenLayout = null;
    bodies.retain(s, messages);
    replyFiles.update(s, wire, page, messages);
    answers = collectAnswers(
      messages,
      gaps: wire['gaps'] == true || s.wire['gaps'] == true,
      newer: s.wire['hasNewer'] == true,
      breaks: session.timeline.gaps,
      previous: answers,
    );
  }

  late final bookmarks = ReadingBookmarks(io);
  ReadingPosition? get location => session.anchor;
  set location(ReadingPosition? value) => session.anchor = value;
  ReadingPosition? _explicitTarget;
  bool takeReveal(ReadingPosition mark) {
    final reveal = identical(_explicitTarget, mark);
    _explicitTarget = null;
    return reveal;
  }

  ReadingPosition? get readableLocation =>
      location?.resolve(messages, earlier: before.isNotEmpty);
  String? _lastBookmark;
  int navigation = 0;
  // Only the first authoritative read of the original resume target can
  // rebind an already mounted route. Old readers keep their invalid tickets.
  int _resumedGeneration = -1;
  int _restoredWindowGeneration = -1;
  static const _automaticPages = 3;
  bool resumedTarget(String originalKey) =>
      connected &&
      view != null &&
      generation == _resumedGeneration &&
      draftKey == originalKey;
  bool get recovering =>
      view == null && (suspended || resumingScreen || launchReading != null);
  bool readingSame(String binding) =>
      (recovering || pickerPaused) && displayReading?.binding == binding;
  Object? _seeking;
  bool get seeking => _seeking != null;
  void cancelSeek() {
    if (!seeking) return;
    _seeking = null;
    notifyListeners();
  }

  Future<void> remember(ReadingPosition? mark) async {
    if (view == null ||
        !connected ||
        (mark != null && !mark.unique(messages))) {
      return;
    }
    // Searches keep their live cursor separately from the on-disk proof.
    final position = mark != null && mark.version.isEmpty && mark.digest.isEmpty
        ? ReadingPosition.at(messages.singleWhere(mark.matches), mark.offset)
        : mark;
    location = mark != null && mark.term.isNotEmpty ? mark : position;
    if (position == null) _unreadTail = false;
    final data = position?.encoded;
    if (data == _lastBookmark) return;
    _lastBookmark = data;
    if (_screenLayout != null) scheduleScreen();
    await bookmarks.save(draftKey, data);
  }

  void endSearch() {
    final mark = location;
    if (mark != null && mark.term.isNotEmpty) {
      location = ReadingPosition.parse(_lastBookmark) ?? mark.coordinates;
    }
  }

  bool locate(int ticket, ReadingPosition mark, {bool reveal = true}) {
    if (ticket != generation || view == null || !mark.unique(messages)) {
      return false;
    }
    unawaited(remember(mark));
    _explicitTarget = reveal ? location : null;
    navigation++;
    notifyListeners();
    return true;
  }

  final runtime = SessionRuntime();
  int get generation => runtime.generation;
  set generation(int value) => runtime.generation = value;
  int get connection => runtime.connection;
  set connection(int value) => runtime.connection = value;
  _RootFeed? _rootFeed;
  int accessRevision = 0;
  int _displayEpoch = 0;

  // The delay belongs to the interruption, not to an individual HTTP attempt.
  // Losing a stream immediately invalidates any pending authorization to send.
  Timer? _recoveryNotice;
  int _writeEpoch = 0;
  bool _actionsPaused = false;
  bool get onlineActionsPaused => _actionsPaused;
  bool get showRecoveryNotice => _recoveryNotice?.isActive == false;
  static const _syncFailure = '更新失败，请检查连接后刷新';
  bool get inlineSyncError =>
      _actionsPaused && view != null && error == _syncFailure;

  void _startRecoveryNotice() {
    _recoveryNotice ??= Timer(const Duration(seconds: 1), () {
      if (!_disposed && !suspended) notifyListeners();
    });
  }

  void _clearRecoveryNotice() {
    _recoveryNotice?.cancel();
    _recoveryNotice = null;
  }

  final agentNotices = ValueNotifier<List<AgentNotice>>(const []);
  final _agentTracker = AgentNoticeTracker();

  void _clearAgentNotices() {
    _agentTracker.reset();
    if (!_disposed && agentNotices.value.isNotEmpty) {
      agentNotices.value = const [];
    }
  }

  void _acceptAgentPage(Snapshot s, List<Json> page, {bool silent = false}) {
    if (_disposed ||
        suspended ||
        pickerPaused ||
        !WidgetsBindingState.foreground ||
        !connected ||
        host.isEmpty ||
        api.identity.isEmpty ||
        !s.chat.entry.codex ||
        !s.canReadTasks ||
        s.meta['sideChat'] == true ||
        s.chat.row['sideChat'] == true ||
        s.chat.row['temporary'] == true ||
        s.chat.row['archived'] == true ||
        s.meta['loadingHistory'] == true ||
        s.meta['archived'] == true ||
        s.wire['gaps'] == true ||
        s.meta['id'] != s.chat.id ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(s.account)) {
      _clearAgentNotices();
      return;
    }
    final batch = _agentTracker.accept(
      jsonEncode([scope, s.binding]),
      s.chat.id,
      page,
      silent: silent || _actionsPaused || joiningWindow,
    );
    if (batch.isNotEmpty) {
      agentNotices.value = List.unmodifiable(batch);
    } else if (_agentTracker.baseline && agentNotices.value.isNotEmpty) {
      agentNotices.value = const [];
    }
  }

  void _pauseOnlineActions() {
    _clearAgentNotices();
    _writeEpoch++;
    if (_actionsPaused) return;
    _actionsPaused = true;
    if (io case final PrivateTransport port) port.pauseWrites(true);
    _startRecoveryNotice();
    notifyListeners();
  }

  void _resumeOnlineActions({bool notify = false, bool keepNotice = false}) {
    if (!_actionsPaused) return;
    _actionsPaused = false;
    if (io case final PrivateTransport port) port.pauseWrites(false);
    if (!keepNotice) _clearRecoveryNotice();
    if (notify) notifyListeners();
  }

  void _stopRoot({bool keepNotice = false}) {
    _clearAgentNotices();
    _routeRecovery.clear();
    _resumeOnlineActions(keepNotice: keepNotice);
    _rootFeed?.close();
    _rootFeed = null;
    _displayEpoch++;
    _finishRefresh();
    dirty = false;
  }

  void _readInterrupted(Object failure) {
    if (failure is PrivateRouteChanged) {
      _routeRecovery.signal();
    }
    if (error.isEmpty || inlineHistoryError) error = _syncFailure;
    if (_actionsPaused || view == null) {
      notifyListeners();
    } else {
      _rootFeed?.retryRead(failure);
      _pauseOnlineActions();
    }
  }

  GatewayAuthScope _authScope(int ticket) {
    final target = generation, epoch = _displayEpoch;
    bool current() =>
        !_disposed &&
        connected &&
        !pickerPaused &&
        connection == ticket &&
        generation == target &&
        _displayEpoch == epoch;
    return (
      entry: current() ? view?.chat.entry.id : null,
      owner: current() ? (ticket, target, epoch, host, selected?.key) : null,
      reject: (reason) {
        if (current()) _accessDenied(reason);
      },
    );
  }

  // Child callers must first verify their own reader/revision. Unscoped
  // denials withdraw the parent too, even when received on a child stream.
  void rejectUnscopedRead(int ticket, GatewayHttpFailure failure) {
    if (ticket == generation &&
        connected &&
        !suspended &&
        !pickerPaused &&
        failure.denied &&
        !failure.sessionDenied) {
      _accessDenied();
    }
  }

  void rejectHistoryRead(
    int ticket,
    String binding,
    GatewayHttpFailure failure,
  ) {
    if (ticket == generation &&
        connected &&
        !pickerPaused &&
        !suspended &&
        failure.sessionDenied &&
        binding == view?.binding) {
      _withdrawSession();
    } else {
      rejectUnscopedRead(ticket, failure);
    }
  }

  void _withdrawSession() {
    final target = selected?.key;
    terminalEditors.removeWhere((_, editor) => editor.chatKey == target);
    _cancel();
    _forgetScreen(host);
    accessRevision++;
    error = '会话身份或读取权限已变化，请重新选择';
    watch();
    notifyListeners();
  }

  void _accessDenied([AuthFailure? reason]) {
    if (reason == AuthFailure.version) {
      // Mismatched versions cannot give us online access or revoke local data.
      accessRevision++;
      unawaited(disconnect().catchError((Object _) {}));
      error = GatewayIdentityRejected(AuthFailure.version).message;
      notifyListeners();
      return;
    }
    // A single stream can cover both directory and selected history.
    // Invalidate both immediately, without forgetting saved credentials.
    _forgetScreen(host);
    accessRevision++;
    final revoked = library.reject(host);
    unawaited(disconnect().catchError((Object _) {}));
    final ticket = connection;
    unawaited(
      revoked.catchError((Object _) {
        if (ticket != connection) return;
        error = '访问已失效，本机离线锁定未确认，请重新连接电脑';
        notifyListeners();
      }),
    );
    error = switch (reason) {
      AuthFailure.protocol => '网关协议不兼容，已锁定访问，请核对电脑版本',
      AuthFailure.incomplete => '网关身份信息不完整，已锁定访问，请重新连接电脑',
      AuthFailure.expired => '登录已过期，访问已失效，请重新连接电脑',
      AuthFailure.entry => '原接入已停用，访问已失效，请重新连接电脑',
      _ => '访问已失效，请重新连接电脑',
    };
    notifyListeners();
  }

  int? refreshing, _attaching;
  Completer<void>? _attachAfterRefresh;

  void _finishRefresh() {
    refreshing = null;
    _attachAfterRefresh?.complete();
    _attachAfterRefresh = null;
  }

  bool dirty = false, _directoryDirty = false;
  final _rails = <Object>{};
  bool _targeted = false;
  Future<void>? _discovering;
  bool get _memberOnly => _targeted && _rails.isEmpty;
  String get scope => jsonEncode([host, api.identity]);
  String get draftKey => jsonEncode([scope, view?.binding]);
  bool _ready = false;
  bool _launchConsumed = false, connectOnLaunch = true, savingStartup = false;
  bool restoringComputer = false;
  String startupIssue = '';
  void _sidebarChanged() {
    if (!_disposed) notifyListeners();
  }

  void _changedStartup() {
    if (!_disposed) notifyListeners();
  }

  bool _disposed = false;
  late final Future<void> initialized = _initialize().whenComplete(
    () => _ready = true,
  );
  Future<void>? _aliasesReady;
  Future<void> init() async {
    await initialized;
    await _aliasesReady;
  }

  Future<void> _initialize() async {
    final ticket = connection;
    await Future.wait([
      _readStartup(ticket),
      _readRecovery().then((_) => _readScreenOption()),
      _readComputers(ticket),
    ]);
    if (ticket == connection) notifyListeners();
  }

  Future<void> _readComputers(int ticket) async {
    try {
      final saved = (jsonDecode(await io.read('computers') ?? '[]') as List)
          .whereType<String>()
          .where((host) {
            try {
              return serveHost('https://$host') == host;
            } catch (_) {
              return false;
            }
          })
          .toSet()
          .toList();
      if (ticket != connection) return;
      computers = saved;
      _aliasesReady = _readAliases(saved);
    } catch (_) {
      if (ticket != connection) return;
      error = '无法读取已保存的电脑';
    }
  }

  Future<void> _readAliases(List<String> saved) async {
    // An alias is display-only. A slow keystore read must not delay dialing
    // or overwrite a rename/removal confirmed after this read started.
    var changed = false;
    _loadingAliases.addAll(saved);
    await Future.wait(
      saved.map((name) async {
        try {
          final label = await io.read('computer-name:$name');
          if (!_disposed &&
              _loadingAliases.contains(name) &&
              computers.contains(name) &&
              label != null &&
              label.isNotEmpty &&
              validAlias(label)) {
            _aliases[name] = label;
            changed = true;
          }
        } catch (_) {
          // A damaged alias must not hide a saved address.
        } finally {
          _loadingAliases.remove(name);
        }
      }),
    );
    if (changed && !_disposed) notifyListeners();
  }

  Future<void> _checkPartition(
    LaunchReading local,
    int ticket, {
    bool Function()? active,
  }) async {
    local._partitionVerified = false;
    bool valid;
    try {
      final owner = await io
          .read('offline-owner:$host')
          .timeout(const Duration(seconds: 4));
      valid = owner == DraftUsage.owner(local.scope);
    } catch (_) {
      valid = false;
    }
    if (_disposed ||
        connection != ticket ||
        displayReading != local ||
        active?.call() == false) {
      return;
    }
    if (valid) {
      local._partitionVerified = true;
      if (pickerPaused) notifyListeners();
      return;
    }
    _forgetScreen(host);
    _resume = null;
    accessRevision++;
    unawaited(disconnect().catchError((Object _) {}));
    error = '无法核对原账号，请重新连接';
    notifyListeners();
  }

  Future<void> connect(
    String input, {
    bool resuming = false,
    String? startupOwner,
    Future<LaunchReading?>? coldReading,
  }) => _connect(
    input,
    resuming: resuming,
    startupOwner: startupOwner,
    coldReading: coldReading,
    budget: _ResumeBudget(),
  );

  Future<void> _connect(
    String input, {
    required bool resuming,
    required _ResumeBudget budget,
    String? startupOwner,
    Future<LaunchReading?>? coldReading,
  }) async {
    if (!_ready) {
      final pending = connection;
      await initialized;
      if (pending != connection) return;
    }
    if (phase.isNotEmpty ||
        removingComputer ||
        namingComputer ||
        savingRecovery) {
      return;
    }
    try {
      host = serveHost(input);
    } catch (_) {
      error = '请填写完整的 Tailscale HTTPS 根地址';
      notifyListeners();
      return;
    }
    _resumeRetry?.cancel();
    _resumeRetry = null;
    library.closeRetained();
    final restore = resuming ? _resume : null;
    String? confirmedScope = restore?.scope;
    // A cold launch interrupted while dialing still has to verify its
    // original gateway. A later foreground event cannot weaken that check.
    if (resuming && restore == null && launchReading != null) {
      startupOwner = DraftUsage.owner(launchReading!.scope);
    }
    if (!resuming) _resume = null;
    releases.pause();
    final ticket = ++connection;
    final local = launchReading;
    final settings = restore != null && restore.scope == local?.scope
        ? _readPreferences(restore.scope)
        : null;
    // Check the encrypted partition in parallel with the private-network
    // probe. A later bind must never overwrite the evidence of an owner change.
    final partition =
        (resuming || startupOwner != null) && local != null && library.supported
        ? _checkPartition(local, ticket)
        : null;
    error = '';
    final mark = _connecting = resuming
        ? resumeTiming ?? timing.start(Stage.resume)
        : timing.start(Stage.connect);
    resumeTiming = resuming || startupOwner != null ? mark : null;
    if (!resuming && startupOwner == null) launchReading = null;
    if (coldReading != null) {
      unawaited(
        coldReading.then((page) {
          if (page == null ||
              connection != ticket ||
              !restoringComputer ||
              connected ||
              suspended ||
              launchReading != null ||
              !localLaunchEnabled) {
            return;
          }
          launchReading = page;
          _startRecoveryNotice();
          unawaited(prepareLocalInput(page));
          notifyListeners();
        }),
      );
    }
    if (local != null && partition != null) {
      unawaited(
        partition.then((_) {
          if (connection != ticket || launchReading != local || suspended) {
            return;
          }
          if (local.editable && recovery.compose) mark(Stage.localEditable);
          if (local is WarmReading) _prefetchEditor(local);
          notifyListeners();
        }),
      );
    }
    resumingScreen = resuming;
    if (launchReading != null) {
      _startRecoveryNotice();
      unawaited(prepareLocalInput(launchReading!));
    }
    restoringComputer = startupOwner != null;
    phase = '准备连接';
    notifyListeners();
    try {
      if (resuming && io is SuspendableTransport) {
        await _closing;
        mark(Stage.handoffDone);
      } else {
        await io.close();
      }
      if (ticket != connection) return;
      void report(String value) {
        if (ticket == connection && value != phase) {
          if (value == '请在浏览器中授权后返回') mark(Stage.authorize);
          if (value == '正在启动私网') mark(Stage.nodeStart);
          if (value == '正在复核私网节点') mark(Stage.nodeWake);
          if (value == '正在复核私网节点' && io is! PrivateTransport) mark(Stage.probe);
          if (value == '已复用私网节点') mark(Stage.reused);
          if (value == '正在重新建立私网') mark(Stage.rebuild);
          if (value == '正在连接电脑') mark(Stage.dial);
          phase = value;
          notifyListeners();
        }
      }

      if ((startupOwner != null ||
              resuming &&
                  (launchReading != null || restore?.binding != null)) &&
          io is PrivateTransport) {
        await (io as PrivateTransport).connect(
          host,
          report,
          restoreOnly: true,
          onProbe: () => mark(Stage.probe),
          onRebuild: (timeout) =>
              mark(switch ((io as PrivateTransport).probeFailure) {
                NodeProbeFailure.changed => Stage.routeChanged,
                NodeProbeFailure.missing => Stage.probeMissing,
                NodeProbeFailure.offline => Stage.probeOffline,
                NodeProbeFailure.timeout => Stage.probeTimeout,
                _ => timeout ? Stage.probeTimeout : Stage.probeUnavailable,
              }),
        );
      } else {
        await io.connect(host, report);
      }
      if (ticket != connection) return;
      mark(Stage.ready);
      final gateway = Gateway(io, authScope: () => _authScope(ticket));
      mark(Stage.firstHttps);
      final enabled = await gateway.identify();
      if (ticket != connection) return;
      mark(Stage.identity);
      final nextScope = jsonEncode([host, gateway.identity]);
      confirmedScope = nextScope;
      if (restore?.binding != null && restore?.scope != nextScope) {
        throw GatewayIdentityRejected();
      }
      if (startupOwner != null &&
          DraftUsage.owner(jsonEncode([host, gateway.identity])) !=
              startupOwner) {
        throw GatewayIdentityRejected();
      }
      if (budget.pending case final pending?) {
        if (pending.login == null ||
            pending.login != gateway.resumeLogin ||
            !pending.scan.permits()) {
          throw HistoryScanStopped();
        }
      }
      if (partition != null) {
        await partition;
        if (ticket != connection) return;
      }
      final target =
          restore?.binding == null ||
              restore?.chat == null ||
              !gateway.supportsResume
          ? null
          : _resumeTarget(restore!.chat!, enabled);
      if (target == null) {
        gateway.entries = await gateway.clients(
          enabled,
          current: () => connection == ticket,
        );
        if (ticket != connection) return;
      } else {
        gateway.entries = [target.entry];
      }
      if (target == null) mark(Stage.authenticated);
      api = gateway;
      if (launchReading != null && launchReading!.scope != scope) {
        _forgetScreen(host);
      }
      if (restore?.scope != scope) _clearScopeMemory();
      if (!resuming || computers.firstOrNull != host) {
        computers = [host, ...computers.where((x) => x != host)];
        await io.save('computers', jsonEncode(computers));
        if (ticket != connection) return;
      }
      try {
        await library.bind(host, scope);
        if (ticket != connection) return;
        archiveAvailable = library.supported;
      } catch (_) {
        if (ticket != connection) return;
        archiveAvailable = false;
      }
      if (library.supported && !archiveAvailable && launchReading != null) {
        _forgetScreen(host);
      }
      await _loadPreferences(
        ticket,
        prefetched: restore?.scope == scope ? settings : null,
      );
      if (ticket != connection) return;
      mark(Stage.preferences);
      _connecting = null;
      String? last;
      var blank = preferences.startup == 'empty';
      if (restore != null) {
        blank = restore.scope != scope || restore.chat == null;
        if (!blank) last = restore.chat;
      } else if (!blank) {
        try {
          last = await io.read('last:$scope');
          if (last != null && savedEntry(last) == null ||
              last == null && startupOwner != null) {
            blank = true;
          }
        } catch (_) {
          blank = true;
        }
      }
      if (ticket != connection) return;
      if (launchReading != null &&
          (blank ||
              last != launchReading!.chat ||
              preferencesInvalid ||
              preferences.hidden.contains(savedEntry(last)))) {
        _forgetScreen(host);
      }
      Snapshot? resumed;
      if (target != null &&
          !blank &&
          !preferencesInvalid &&
          !preferences.hidden.contains(target.entry.id)) {
        try {
          resumed = await _readResume(
            target,
            restore!.binding!,
            ticket,
            mark,
            budget,
          );
        } catch (failure) {
          if (failure is GatewayHttpFailure && failure.sessionDenied) {
            // Confirmed denial of this original member only. Withdraw its
            // reader, retain the authenticated directory and select nothing.
            resumed = null;
          } else if (transientReadFailure(failure) ||
              failure is GatewayIdentityRejected ||
              failure is GatewayHttpFailure && failure.denied) {
            rethrow;
          } else {
            throw ReadingRevoked();
          }
        }
        if (ticket != connection) return;
        if (resumed == null) {
          _forgetScreen(host);
          blank = true;
          last = null;
          _resume = null;
        }
      }
      if (target != null && resumed == null) {
        gateway.entries = await gateway.clients(
          enabled,
          current: () => connection == ticket,
        );
        if (ticket != connection) return;
      }
      restoringComputer = false;
      _targeted = resumed != null;
      connected = true;
      _syncFeed();
      _background?.prepare();
      phase = '';
      if (api.entries.isEmpty) {
        _resume = null;
        _forgetScreen(host);
        resumingScreen = false;
        _startReleases(ticket);
        error = '电脑没有启用 Codex 或 DeepSeek';
        notifyListeners();
        return;
      }
      final entries = visibleEntries;
      if (entries.isEmpty) {
        _resume = null;
        _forgetScreen(host);
        resumingScreen = false;
        _startReleases(ticket);
        notifyListeners();
        return;
      }
      final current = entries
          .where((e) => e.id == savedEntry(last))
          .firstOrNull;
      if (last != null && current == null) {
        blank = true;
        _forgetScreen(host);
      }
      if (resumed != null) {
        entry = resumed.chat.entry;
        chats = [resumed.chat];
        moreChats = false;
        directoryOffset = 0;
        final opening = generation + 1;
        await _open(
          resumed.chat,
          mark: mark,
          expectedBinding: restore!.binding,
          initial: resumed,
        );
        if (ticket != connection) return;
        if (generation != opening) {
          _resume = null;
          resumingScreen = false;
          return;
        }
        if (view != null && _rails.isNotEmpty) unawaited(requestDirectory());
      } else {
        await _choose(
          current ?? entries.first,
          blank ? null : last,
          timingMark: mark,
          blank: blank,
          strict: restore != null || startupOwner != null && last != null,
          expectedBinding: restore?.binding ?? launchReading?.binding,
          preview:
              restore == null &&
              last != null &&
              !blank &&
              launchReading == null &&
              recovery.preview &&
              archiveAvailable,
        );
      }
      if (ticket == connection) {
        _editorBatch = null;
        _editorOwner = null;
        _resume = null;
        final needsReveal = resumingScreen && view == null;
        resumingScreen = false;
        if (needsReveal && launchReading == null) notifyListeners();
        if (launchReading != null) {
          if (view == null &&
              (error.startsWith('更新失败') || error.startsWith('读取对话失败'))) {
            await disconnect(keepReading: true);
            if (connection != ticket + 1) return;
            error = '暂时离线';
          } else if (view == null) {
            _forgetScreen(host);
          } else if (!joiningWindow) {
            launchReading = null;
          }
          notifyListeners();
        }
      }
      if (ticket == connection) _routeRecovery.confirmed(budget);
      _startReleases(ticket);
    } catch (failure) {
      if (ticket != connection) return;
      mark(Stage.failed);
      _connecting = null;
      if (failure is GatewayIdentityRejected ||
          failure is GatewayHttpFailure && failure.denied) {
        _accessDenied(
          failure is GatewayIdentityRejected ? failure.reason : null,
        );
        return;
      }
      final invalid =
          failure is PrivateFailure && !failure.retryable ||
          failure is ReadingRevoked ||
          failure is FormatException ||
          failure is GatewayHttpFailure && !transientReadFailure(failure);
      if (invalid) _forgetScreen(host);
      if (coldReading != null && transientReadFailure(failure)) {
        // An immediate offline error may win the race with the encrypted
        // excerpt. Only the same cold launch can finish its local read.
        await coldReading;
        if (ticket != connection) return;
      }
      if (!invalid && partition != null) {
        await partition;
        if (ticket != connection) return;
      }
      final owner = confirmedScope == null
          ? startupOwner
          : DraftUsage.owner(confirmedScope);
      final opportunity = invalid
          ? null
          : _resumeOpportunity(failure, budget, owner);
      // An HTTP error proves the route answered. Withdraw the client and
      // credentials, but let the next same-host attempt re-probe the node.
      await _disconnect(
        keepReading: !invalid && launchReading != null,
        keepTarget: restore?.binding != null && transientReadFailure(failure),
        parkForRetry: opportunity?.park == true,
      );
      if (connection != ticket + 1) return;
      if (opportunity != null) _scheduleResumeRetry(opportunity, owner);
      error = failure is PrivateFailure
          ? failure.reason
          : transientReadFailure(failure) && launchReading != null
          ? '暂时离线'
          : '连接失败，请核对私网授权和电脑地址';
      notifyListeners();
    } finally {
      if (ticket == connection && !_actionsPaused) _clearRecoveryNotice();
      _routeRecovery.wake();
    }
  }

  void flushEdits() {
    if (io is PrivateTransport) (io as PrivateTransport).flushEdits();
  }

  void _cancel() {
    _resumeRetry?.cancel();
    _resumeRetry = null;
    _clearHistoryRetry();
    _joiningWindow = false;
    _waitingHistory?.close();
    _screenTimer?.cancel();
    _discovering = null;
    session.releaseOnline();
    flushEdits();
    bodies.clear();
    previewStore = null;
    _opening = null;
    _expectedBinding = null;
    previewRows = const [];
    _lastLiveKey = null;
    _wasActive = false;
    _unreadTail = false;
    _syncTimer?.cancel();
    syncIssue = _synced = '';
    previews.clear();
    ++generation;
    _seeking = null;
    _explicitTarget = null;
    _lastBookmark = null;
    composition = Composition();
    files = const [];
    if (_resumePicker?.isCompleted == false) _resumePicker!.complete(false);
    _resumePicker = null;
    _pickerReading = null;
    _pickerAttempt = null;
    ++_listing;
    loadingChats = false;
    directoryError = '';
    _stopRoot();
    selected = null;
    view = null;
    questionForms = QuestionForms();
    answers = {};
    replyFiles.reset();
    quotes = const DraftQuotes.empty();
    outbox = const Outbox.empty();
    pending = before = '';
    reading = false;
    dirty = false;
  }

  Future<void> reconnect() async {
    final address = 'https://$host';
    // Explicit reconnect rereads the selected chat under its current binding.
    // This also exposes an unresolved desktop attachment after runtime changes.
    final restore = connected
        ? (scope: scope, chat: selected?.key, binding: null, questions: null)
        : null;
    await disconnect();
    if (!suspended && !connected && phase.isEmpty) {
      _resume = restore;
      await connect(address, resuming: true);
    }
  }

  late final _routeRecovery = _RouteRecovery(this);

  Future<void> disconnect({
    bool pause = false,
    bool keepReading = false,
    bool keepTarget = false,
    bool releaseNode = false,
  }) => _disconnect(
    pause: pause,
    keepReading: keepReading,
    keepTarget: keepTarget,
    releaseNode: releaseNode,
  );

  Future<void> _disconnect({
    bool pause = false,
    bool keepReading = false,
    bool keepTarget = false,
    bool releaseNode = false,
    bool routeChanged = false,
    bool parkForRetry = false,
  }) async {
    if (!routeChanged) _clearRecoveryNotice();
    releases.pause();
    final handoff = pause && !releaseNode && _background?.handingOff == true;
    if (!handoff) _background?.reset();
    _connecting?.call(Stage.cancelled);
    _connecting = null;
    if (pause && suspended && !connected && phase.isEmpty) {
      // A detached host loses its parked native node. A second projection
      // would discard the only surviving editor and reset its reading anchor.
      if (releaseNode) await (_closing = io.close());
      return;
    }
    _stopFeed();
    _stopRoot(keepNotice: routeChanged);
    _targeted = false;
    _discovering = null;
    // Withdraw credentials before projecting rows. Keep the mounted target
    // through every intermediate directory / history read, including retries.
    _editorBatch = null;
    _editorOwner = null;
    _waitingHistory?.close();
    final closing = _closing = handoff
        ? Future<void>.value()
        : (pause || parkForRetry) && !releaseNode
        ? _parkTransport()
        : io.close();
    final interrupted =
        resumingScreen && (view == null || joiningWindow) && _resume != null;
    if (launchReading case final WarmReading local
        when pause && joiningWindow) {
      local.mayEdit =
          recovery.compose && !busy && !projectBusy && pending.isEmpty;
    }
    resumingScreen = false;
    resumeTiming = null;
    if (!pause) {
      if (!keepReading) launchReading = null;
      if (!keepTarget) _resume = null;
    } else if (connected &&
        !interrupted &&
        (view != null || launchReading == null)) {
      if (view != null && !joiningWindow) {
        LaunchReading? cold;
        if (!routeChanged) {
          try {
            cold = saveScreen();
          } catch (_) {
            // A bad optional excerpt must not strand a revoked transport.
          }
        }
        try {
          launchReading = WarmReading.fromSession(this, cold: cold);
        } catch (_) {
          launchReading = cold;
        }
      }
      _resume = (
        scope: scope,
        chat: selected?.key,
        binding: view?.binding ?? _expectedBinding,
        questions: view?.deep == false && view?.meta['requests'] is List
            ? QuestionForms.versions(view?.cards)
            : null,
      );
    }
    connection++;
    if (!pause && !keepReading) _clearScopeMemory();
    archiveAvailable = false;
    preferences = launchReading?.prefs ?? const DisplayPreferences();
    preferencesInvalid = savingPreferences = false;
    _rawPreferences = null;
    _cancel();
    restoringComputer = false;
    suspended = pause;
    connected = false;
    phase = error = '';
    entry = null;
    chats = [];
    notifyListeners();
    final ticket = connection;
    try {
      await closing;
    } catch (_) {
      if (!routeChanged) rethrow;
      if (ticket != connection || _disposed) return;
      // An unconfirmed native stop cannot be reused. Keep all grants
      // withdrawn and leave an explicit retry under the same reader.
      suspended = false;
      error = '暂时离线';
      notifyListeners();
    }
  }

  void _clearScopeMemory() {
    projectPositions.clear();
    sideReturns.clear();
    taskReturns.clear();
    temporaryDrafts.clear();
    terminalEditors.clear();
  }

  bool removingComputer = false;
  Future<void> resetAuthorization(String name, int ticket) async {
    if (ticket != connection ||
        connected ||
        phase.isNotEmpty ||
        removingComputer ||
        namingComputer ||
        !computers.contains(name)) {
      throw StateError('请先断开电脑');
    }
    removingComputer = true;
    _clearScopeMemory();
    final reset = ++connection;
    _forgetScreen(name);
    _resume = null;
    suspended = false;
    notifyListeners();
    try {
      await io.close();
      if (connection != reset) throw StateError('连接已变化');
      await alerts?.clear(name);
      if (connection != reset) throw StateError('连接已变化');
      previews.clear();
      try {
        await library.forgetPreviews(name);
      } finally {
        // A broken local cache must never prevent revoking the network identity.
        if (connection == reset) await io.forget(name);
      }
      if (connection != reset) throw StateError('连接已变化');
      error = '';
    } finally {
      removingComputer = false;
      notifyListeners();
    }
  }

  Future<void> remove(String name, {bool retain = false}) async {
    if (connected ||
        phase.isNotEmpty ||
        removingComputer ||
        namingComputer ||
        !computers.contains(name)) {
      return;
    }
    removingComputer = true;
    ++connection;
    _clearScopeMemory();
    _forgetScreen(name);
    suspended = false;
    _resume = null;
    notifyListeners();
    try {
      await io.close();
      await alerts?.clear(name);
      if (retain) {
        await library.detach(name);
        await library.forgetPreviews(name);
      } else {
        await library.forget(name);
      }
      await io.forget(name);
      _loadingAliases.remove(name);
      await io.save('computer-name:$name', null);
      _aliases.remove(name);
      final next = computers.where((item) => item != name).toList();
      await io.save('computers', jsonEncode(next));
      if (await io.read('computers') != jsonEncode(next)) {
        throw StateError('电脑列表保存未确认');
      }
      computers = next;
    } finally {
      removingComputer = false;
      notifyListeners();
    }
  }

  Future<void> showDirectory(Entry e) => _choose(e, null, blank: true);

  Future<void> chooseExact(Entry e, String key) =>
      _choose(e, key, strict: true);
  Future<void> choose(Entry e, [String? last]) => _choose(e, last);
  Future<void> _choose(
    Entry e,
    String? last, {
    bool blank = false,
    bool strict = false,
    String? expectedBinding,
    void Function(Stage)? timingMark,
    bool preview = false,
  }) async {
    if (!connected || !visibleEntries.contains(e)) return;
    if (timingMark == null) {
      if (joiningWindow) launchReading = null;
      _resume = null;
      resumeTiming = null;
    }
    _cancel();
    final mark = timingMark ?? timing.start(Stage.directory);
    mark(Stage.directory);
    directoryOffset = 0;
    moreChats = false;
    entry = e;
    chats = [];
    error = '';
    reading = true;
    notifyListeners();
    final ticket = generation;
    final local = launchReading;
    final retained =
        strict &&
            local is WarmReading &&
            local.binding == expectedBinding &&
            local.chat == last
        ? str(jsonDecode(local.chat)[2])
        : null;
    Chat? chat;
    try {
      // A bounded list may lag behind the resumed target, even on page one.
      final result = retained == null
          ? await api.directory(e)
          : await _restoreDirectory(e, retained);
      if (ticket != generation) return;
      mark(Stage.listed);
      chats = result.chats;
      moreChats = result.more;
      chat = chats.where((c) => c.key == last).firstOrNull;
      if (chat == null && retained != null) {
        final exact = await _restoreDirectory(e, retained, exact: true);
        if (ticket != generation) return;
        chat = exact.chats.singleOrNull;
        if (chat == null) throw TimeoutException('目录仍在核对');
        chats = [chat, ...chats];
      } else if (chat == null && last != null && moreChats) {
        final saved = jsonDecode(last);
        if (saved is List &&
            saved.length == 3 &&
            saved[0] == e.id &&
            saved[1] == e.host) {
          chat = await api.member(e, str(saved[2]), offset: 9900);
          if (ticket != generation) return;
          if (chat != null) chats = [chat, ...chats];
        }
      }
      reading = false;
      if (!blank && !strict) chat ??= chats.firstOrNull;
    } catch (failure) {
      if (ticket == generation &&
          (failure is GatewayIdentityRejected ||
              failure is GatewayHttpFailure && failure.denied)) {
        _accessDenied(
          failure is GatewayIdentityRejected ? failure.reason : null,
        );
      } else if (ticket == generation) {
        if (timingMark != null && interruptedNetwork(failure)) {
          rethrow;
        }
        if (retained != null) {
          if (transientReadFailure(failure)) rethrow;
          throw ReadingRevoked();
        }
        reading = false;
        mark(Stage.failed);
        error = '读取对话失败，请刷新';
        notifyListeners();
      }
      return;
    }
    // Opening advances generation. Its warm-start failures must reach
    // connect under the new ticket, outside the directory-only handler.
    if (chat != null) {
      await _open(
        chat,
        preview: preview && chat.key == last,
        mark: mark,
        expectedBinding: expectedBinding,
        connecting: timingMark != null,
      );
    } else {
      watch();
      notifyListeners();
    }
  }

  Future<void> loadMoreChats() async {
    final e = entry;
    if (e == null || !moreChats || loadingChats) return;
    final ticket = ++_listing, next = directoryOffset + 100;
    loadingChats = true;
    directoryError = '';
    notifyListeners();
    try {
      final result = await api.directory(e, offset: next);
      if (ticket != _listing) return;
      directoryOffset = next;
      moreChats = result.more;
      chats = result.chats;
    } catch (failure) {
      if (ticket == _listing &&
          failure is GatewayHttpFailure &&
          failure.denied) {
        _accessDenied();
      } else if (ticket == _listing) {
        directoryError = '无法加载更多对话，请重试';
      }
    } finally {
      if (ticket == _listing) {
        loadingChats = false;
        notifyListeners();
      }
    }
  }

  Future<void> open(Chat chat, {bool preview = false}) =>
      _open(chat, preview: preview);
  Future<void> _open(
    Chat chat, {
    bool preview = false,
    void Function(Stage)? mark,
    Snapshot? attached,
    Snapshot? initial,
    String? expectedBinding,
    bool connecting = false,
  }) async {
    if (!connected || chat.entry != entry) return;
    if (mark == null) {
      if (joiningWindow) launchReading = null;
      _resume = null;
      resumeTiming = null;
    }
    _cancel();
    _expectedBinding = expectedBinding;
    _visit = timing.ui.start(Surface.chat, waiting: true);
    final sample = _opening = mark ?? timing.start(Stage.chat);
    sample(Stage.recent);
    selected = chat;
    reading = true;
    error = '';
    notifyListeners();
    final ticket = generation;
    if (preview) unawaited(_preview(chat, ticket));
    await refresh(
      directory: false,
      attached: attached,
      initial: initial,
      connecting: connecting,
    );
    if (ticket == generation) {
      previewRows = const [];
      sample(view == null ? Stage.failed : Stage.merged);
    }
    if (ticket == generation &&
        view != null &&
        preferences.unread.contains(chat.key) &&
        !savingPreferences &&
        !preferencesInvalid) {
      try {
        await markUnread(chat, false);
      } catch (_) {}
    }
    if (ticket == generation) {
      reading = false;
      if (_rootFeed == null) watch();
      notifyListeners();
      if (ticket == generation &&
          view != null &&
          location != null &&
          _restoredWindowGeneration != ticket) {
        unawaited(seekBookmark(automatic: true));
      }
    }
  }

  void watch({Set<String>? topics}) {
    if (pickerPaused || !connected || entry == null) return;
    _rootFeed?.close();
    final feed = _rootFeed = _RootFeed(
      this,
      generation,
      entry!,
      selected,
      _opening,
    );
    feed.start(topics ?? api.discoveredTopics);
  }

  Future<void> refreshOnline() async {
    final feed = _rootFeed;
    if (feed != null) {
      await feed.recheck(manual: true);
      return;
    }
    final ticket = generation;
    await refresh();
    if (ticket == generation &&
        _rootFeed == null &&
        !reading &&
        !error.startsWith('更新失败') &&
        entry != null) {
      watch();
    }
  }

  bool listEqualsByChat(List<Chat> old, List<Chat> next) {
    if (old.length != next.length) return false;
    for (int i = 0; i < old.length; i++) {
      if (old[i].entry != next[i].entry ||
          !samePayload(old[i].row, next[i].row)) {
        return false;
      }
    }
    return true;
  }

  Future<void> _checkDirectory(
    Entry e,
    Chat? c,
    bool Function() current, {
    bool publish = false,
  }) async {
    final revision = _listing, offset = directoryOffset;
    final compact = _memberOnly && c != null;
    final result = compact
        ? (
            chats: <Chat>[
              if (await api.member(e, c.id, offset: offset)
                  case final Chat member)
                member,
            ],
            more: false,
          )
        : await api.directory(e, offset: offset);
    if (!current()) return;
    Chat? match = result.chats.where((x) => x.id == c?.id).firstOrNull;
    if (match == null && c != null && result.more) {
      match = await api.member(e, c.id, offset: 9900);
      if (!current()) return;
    }
    final previous = chats, prior = selected, previousMore = moreChats;
    if (!compact &&
        revision == _listing &&
        directoryOffset == offset &&
        !loadingChats) {
      final next = <Chat>[
        if (match != null && !result.chats.any((x) => x.id == match!.id)) match,
        ...result.chats,
      ];
      if (!listEqualsByChat(chats, next)) chats = next;
      moreChats = result.more;
    }
    if (c != null &&
        (match == null ||
            match.readOnly != c.readOnly ||
            match.row['cwd'] != c.row['cwd'])) {
      _cancel();
      _forgetScreen(host);
      error = '此会话已不可用';
      watch();
      notifyListeners();
      return;
    }
    if (match != null && !samePayload(selected?.row, match.row)) {
      selected = match;
    }
    if (publish &&
        (previous != chats || previousMore != moreChats || prior != selected)) {
      notifyListeners();
    }
  }

  Future<void> refresh({
    bool directory = true,
    bool full = false,
    Snapshot? attached,
    Snapshot? initial,
    void Function()? verified,
    bool connecting = false,
  }) async {
    if (_attaching == generation) return;
    final ticket = generation, c = selected, e = entry;
    if (!connected || e == null || pickerPaused) return;
    if (refreshing == ticket) {
      _directoryDirty |= directory;
      dirty = true;
      return;
    }
    final epoch = _displayEpoch;
    bool current() =>
        ticket == generation &&
        epoch == _displayEpoch &&
        connected &&
        !pickerPaused;
    final beforePublish = (view, messages, chats, moreChats, selected, error);
    refreshing = ticket;
    _directoryDirty = false;
    try {
      if (directory) {
        await _checkDirectory(e, c, current);
        if (!current()) return;
      }
      if (c != null) {
        var fresh =
            initial ??
            await api.refreshPage(
              c,
              useDelta && !full ? view : null,
              current,
              bodies: bodies,
            );
        if (!current()) return;
        // Resume may return the older, mixed process index. Keep the warm
        // viewport mounted while verifying its public messages. Do not accept
        // a different binding or apply an old process cursor to a new index.
        if (initial != null && initial.separateProse != api.separateProse(c)) {
          fresh = await api.refreshPage(c, useDelta ? initial : null, current);
          if (!current()) return;
          if (fresh.binding != initial.binding) throw ReadingRevoked();
        }
        // A gateway can acknowledge the session before its history is ready.
        // Keep the display-only reader and its editor mounted in that gap.
        // Only repeat the passive read, never cross a binding or generation.
        final local = launchReading;
        if (view == null && local != null && local.chat == c.key) {
          if (fresh.meta['loadingHistory'] == true &&
              fresh.binding == local.binding) {
            fresh = await _whenReady(
              c,
              fresh,
              (s) =>
                  s.meta['loadingHistory'] != true ||
                  s.binding != local.binding,
              () => api.refreshPage(c, null, current),
              () => current() && launchReading == local,
            );
            if (!current() || launchReading != local) return;
          }
        }
        projectPositions.reconcile(scope, fresh);
        sideReturns.reconcile(scope, fresh, fresh.canListSides);
        taskReturns.reconcile(scope, fresh, fresh.canReadTasks);
        if (terminalEditors.isNotEmpty) {
          final permitted = 'pty:${jsonEncode([scope, fresh.binding])}';
          terminalEditors.removeWhere(
            (key, editor) =>
                editor.chatKey == c.key &&
                (key != permitted ||
                    !fresh.writable ||
                    fresh.caps['terminal'] == false),
          );
        }
        if (attached != null &&
            (fresh.binding != attached.binding ||
                fresh.attachmentIdentity != attached.attachmentIdentity ||
                !fresh.writable)) {
          throw ReadingRevoked();
        }
        final expected = _expectedBinding;
        final priorQuestions =
            resumingScreen &&
                _resume?.scope == scope &&
                _resume?.binding == fresh.binding &&
                _resume?.chat == fresh.chat.key
            ? _resume?.questions
            : null;
        if (view != null && view!.binding != fresh.binding) {
          checkReading(fresh, view);
        }
        if (expected != null &&
            expected != fresh.binding &&
            !fresh._desktopReadingTransition(expected)) {
          if (view?.account != fresh.account &&
              archiveAvailable &&
              io is PreviewTransport) {
            // Revoke the reader immediately even if the cache is unavailable.
            unawaited(library.forgetPreviews(host).catchError((Object _) {}));
          }
          _cancel();
          _forgetScreen(host);
          error = '会话身份已变化，请重新选择';
          watch();
          notifyListeners();
          return;
        }
        final old = view;
        if (old != null &&
            attached == null &&
            !pending.startsWith('attach:') &&
            rows(fresh.wire["files"]).isEmpty &&
            samePayload(old.chat.row, fresh.chat.row) &&
            samePayload(old.wire, fresh.wire) &&
            samePayload(old.meta, fresh.meta)) {
          if (error.startsWith('更新失败') || error.startsWith('读取对话失败')) {
            error = '';
          }
          if (_actionsPaused && fresh.meta['loadingHistory'] != true) {
            // A verified reconnect can return the identical wire snapshot.
            _acceptAgentPage(
              fresh,
              TimelineWindow.page(fresh.wire),
              silent: true,
            );
          }
          if (fresh.meta['loadingHistory'] != true) verified?.call();
          return;
        }
        if (old != null && fresh.meta['loadingHistory'] == true) return;
        final page = TimelineWindow.page(fresh.wire);
        var cursor = page.isEmpty && fresh.wire['hasMore'] != true
            ? ''
            : str(fresh.wire['before']);
        final restoredPages = <(Json, List<Json>)>[];
        final switching =
            old != null && old.separateProse != fresh.separateProse;
        // Prefix cursors and gaps are projection-specific, even when both
        // indexes share the exact same public question or source revision.
        final base = switching ? const TimelineWindow([]) : session.timeline;
        final result = base.recent(
          page,
          more: cursor.isNotEmpty || fresh.wire['hasMore'] == true,
          anchor: session.protectedKey,
        );
        final merged = result.window.items;
        final keys = merged.map((row) => str(row['key'])).toSet();
        final first = view == null;
        if (switching) {
          _clearHistoryRetry();
          final mark = location;
          if (mark != null &&
              mark.unique(messages) &&
              !keys.contains(mark.key) &&
              cursor.isNotEmpty) {
            cursor = await _restoreHistory(
              c,
              fresh,
              cursor,
              mark,
              () => location,
              merged,
              keys,
              restoredPages,
              current,
            );
            if (!current()) return;
            if (historyPaused && location == mark && launchReading == null) {
              // Preserve only the inert, sanitized viewport until paging can
              // prove the same anchor. The editor remains owned by this chat.
              session.local = WarmReading.fromSession(this);
            }
          }
        }
        if (first) {
          _visit?.synced();
          final key = jsonEncode([scope, fresh.binding]);
          if (archiveAvailable &&
              io is DraftDirectoryPort &&
              RegExp(r'^[a-f0-9]{64}$').hasMatch(fresh.account) &&
              fresh.meta['temporary'] != true &&
              fresh.meta['sideChat'] != true &&
              fresh.meta['attachedParent'] == null &&
              fresh.chat.row['temporary'] != true &&
              fresh.chat.row['sideChat'] != true) {
            (io as DraftDirectoryPort).describeDraft(
              key,
              fresh.chat.title,
              fresh.chat.project,
              fresh.chat.entry.name,
            );
          }
          final port = io;
          final attachKey = fresh.attachmentIdentity == null
              ? null
              : _attachKey(fresh);
          Map<String, String?>? batch;
          if (port is PrivateTransport) {
            port.flushEdits();
            await Future.wait([cursors.drain(key), bookmarks.drain(key)]);
            if (!current()) return;
            batch = _editorOwner == key ? await _editorBatch : null;
            if (!current()) return;
            _editorBatch = null;
            _editorOwner = null;
            if (!current()) return;
            if (batch != null && attachKey != null) {
              batch[attachKey] = await io.read(attachKey);
            }
            batch ??= await port.readEditor([
              for (final prefix in [
                'draft',
                'cursor',
                'quotes',
                'outbox',
                'pending',
                'composition',
                'files',
                'reading',
              ])
                '$prefix:$key',
              ?attachKey,
            ]);
            if (!current()) return;
          }
          Future<String?> read(String name) async =>
              batch == null ? port.read(name) : batch[name];
          final saved = await read('draft:$key') ?? '';
          final savedCursor = batch == null
              ? await cursors.read(key, saved)
              : DraftCursor.parse(saved, batch['cursor:$key']);
          final savedQuotes = DraftQuotes.restore(await read('quotes:$key'));
          final savedMail = Outbox.restore(await read('outbox:$key'));
          final attempt = await read('pending:$key') ?? '';
          var attach = attachKey == null ? '' : await read(attachKey) ?? '';
          if (attempt.isEmpty &&
              attach.isNotEmpty &&
              await _settleAttachment(fresh, attach, current)) {
            attach = '';
          }
          final options = Composition.restore(await read('composition:$key'));
          final attachments = DraftAttachment.restore(await read('files:$key'));
          if (!current()) return;
          final storedMark = batch == null
              ? await bookmarks.read(key)
              : ReadingPosition.parse(batch['reading:$key']);
          ReadingPosition? activeMark() =>
              local != null && local.editorKey == key && local.moved
              ? local.currentMark
              : storedMark;
          final mark = activeMark();
          if (!current()) return;
          if (expected == fresh.binding && local != null) {
            resumeTiming?.call(Stage.sessionVerified);
          }
          composition = options;
          files = List.unmodifiable(attachments);
          outbox = savedMail;
          quotes = savedQuotes;
          pending = attempt.isNotEmpty ? attempt : attach;
          session.bindEditor(
            key,
            saved,
            savedCursor,
            allowChanges: pending.isEmpty && recovery.compose,
          );
          // Resolve the original reader's bookmark before publishing a different
          // window. Use the same validation, cursors and budget as older().
          if (local != null &&
              local.editorKey == key &&
              mark != null &&
              (local.moved ||
                  local.mark?.coordinates.encoded == mark.encoded) &&
              !keys.contains(mark.key) &&
              cursor.isNotEmpty) {
            _restoredWindowGeneration = ticket;
            if (initial != null &&
                expected == fresh.binding &&
                local is WarmReading &&
                mark.resolve(merged, earlier: true) == null) {
              // Publish authority only after the current response, editor and
              // pending receipt have all passed their normal checks.
              view = fresh;
              _joiningWindow = true;
              _resumedGeneration = ticket;
              messages = List.of(merged);
              before = cursor;
              questionForms.sync(fresh, fresh.cards);
              questionForms.hold(fresh.cards, previous: priorQuestions);
              _persistLocalEditor(local);
              if (canSubmit) resumeTiming?.call(Stage.sendReady);
              watch();
              notifyListeners();
            }
            cursor = await _restoreHistory(
              c,
              fresh,
              cursor,
              mark,
              activeMark,
              merged,
              keys,
              restoredPages,
              () => current() && launchReading == local,
            );
            if (!current() || launchReading != local) return;
          }
          final latest = activeMark();
          _lastBookmark = storedMark?.encoded;
          location =
              latest?.resolve(merged, earlier: cursor.isNotEmpty) ?? latest;
          if (local?.moved == true && local?.editorKey == key) {
            _restoredWindowGeneration = ticket;
            _lastBookmark = location?.encoded;
            unawaited(bookmarks.save(key, _lastBookmark));
          }
        }
        if (first) {
          _visit?.restored();
          _visit?.content();
          _visit = null;
        }
        if (!first && pending.startsWith('attach:')) {
          final marker = pending;
          if (await _settleAttachment(
            fresh,
            marker,
            () => current() && pending == marker,
          )) {
            pending = '';
          }
          if (!current()) return;
        }
        // Budget before publishing a new snapshot or surrendering the local view.
        final window = result.window.withContext(fresh.wire);
        final windowCursor = session.commit(
          window,
          result.keptHead
              ? before
              : identical(window, result.window)
              ? cursor
              : str(window.items.first['key']),
          sourceRows: fresh.wire['index'] == null ? page.length : 0,
        );
        previewRows = const [];
        final resumedLocal = first ? launchReading : null;
        _joiningWindow =
            historyPaused &&
            launchReading?.binding == fresh.binding &&
            launchReading?.editorKey == jsonEncode([scope, fresh.binding]);
        if (first &&
            launchReading != null &&
            (launchReading!.binding == fresh.binding ||
                fresh._desktopReadingTransition(launchReading!.binding))) {
          _expanded = launchReading!.open;
          if (!_joiningWindow) session.local = null;
        }
        view = fresh;
        if (first) {
          resumeTiming?.call(Stage.sessionVerified);
          if (!joiningWindow) resumeTiming?.call(Stage.historyReady);
        }
        if (first &&
            expected == fresh.binding &&
            (resumingScreen || resumedLocal?.mountedRows != null)) {
          _resumedGeneration = generation;
        }
        if (resumedLocal?.editorKey == draftKey &&
            resumedLocal?.completed != null) {
          bodies.resumeText(resumedLocal!.completed!, fresh);
          for (final row in merged) {
            final key = _groupKey(row),
                text = resumedLocal.comments[_groupKey(row)];
            if (text != null &&
                row['processCursor'] == row['key'] &&
                key.$2.isNotEmpty &&
                key.$3.isNotEmpty) {
              _screenComments[key] = text;
            }
          }
        }
        if (resumedLocal?.editorKey == draftKey &&
            resumedLocal?.mountedRows == null) {
          resumedLocal!.restoreBodies(this, fresh);
        }
        questionForms.sync(fresh, fresh.cards);
        if (first &&
            (resumingScreen || restoringComputer || resumedLocal != null)) {
          questionForms.hold(fresh.cards, previous: priorQuestions);
        }
        _persistLocalEditor(resumedLocal);
        _expectedBinding = null;
        before = windowCursor;
        if (!first && joiningWindow) _joinHistory();
        _updateReading(
          fresh,
          fresh.wire,
          identical(window, result.window) ? page : window.items,
        );
        for (final (wire, history) in restoredPages) {
          _updateReading(fresh, wire, history);
        }
        if (old != null && session.protectedKey != null) {
          final base = session.timeline;
          final focus = session.protectedKey;
          bool valid() =>
              current() &&
              identical(view, fresh) &&
              identical(base, session.timeline) &&
              session.protectedKey == focus;
          final patch = await base.recheck(
            api,
            old,
            fresh,
            focus,
            () => current() && identical(view, fresh),
          );
          if (!current()) return;
          if (patch != null && valid()) {
            before = session.commit(patch.window, before);
            _updateReading(fresh, patch.wire, patch.page);
          }
        }
        _acceptAgentPage(
          fresh,
          page,
          silent: first || switching || attached != null,
        );
        if (first) {
          // Publish verified content before optional cache setup. Keep open()
          // awaitable through lease validation for readers using disk previews.
          final owner = scope, computer = host;
          final grant = archiveAvailable && io is PreviewTransport
              ? library.grantPreviews(computer, owner, fresh)
              : null;
          final remember = io.save('last:$owner', c.key);
          if (canSubmit) resumeTiming?.call(Stage.sendReady);
          notifyListeners();
          try {
            await remember;
          } catch (_) {
            if (current() && scope == owner && error.isEmpty) {
              error = '最近会话未保存';
            }
          }
          final store = await grant;
          if (!current() ||
              owner != scope ||
              computer != host ||
              view?.binding != fresh.binding ||
              view?.account != fresh.account ||
              selected?.key != c.key) {
            return;
          }
          if (archiveAvailable && !suspended) previewStore = store;
        }
        _scheduleSync();
        if (_journal != null && current() && view == fresh) {
          final key = messages.lastOrNull?['key'] as String?;
          final changedKey = _lastLiveKey != null && key != _lastLiveKey;
          final finished = changedKey || _wasActive && !fresh.active;
          if (location == null) {
            _unreadTail = false;
          } else if (changedKey || resumedLocal?.newTail == true) {
            _unreadTail = true;
          }
          _lastLiveKey = key;
          _wasActive = fresh.active;
          if (finished) {
            saveScreen();
          } else {
            scheduleScreen();
          }
        }
      }
      if (error.startsWith('更新失败') || error.startsWith('读取对话失败')) error = '';
      if (view?.meta['loadingHistory'] != true) verified?.call();
    } on ReadingRevoked catch (failure) {
      if (current()) {
        terminalEditors.clear();
        final next = failure.changedBinding, old = view;
        if (attached == null &&
            old != null &&
            next != null &&
            next._desktopReadingTransition(old.binding) &&
            old._desktopReadingTransition(next.binding) &&
            old.attachmentIdentity == next.attachmentIdentity) {
          // Invalidate the old feed and editor before reading the new scope.
          await _open(selected!, expectedBinding: next.binding);
          return;
        }
        if (next != null &&
            old?.account != next.account &&
            archiveAvailable &&
            io is PreviewTransport) {
          unawaited(library.forgetPreviews(host).catchError((Object _) {}));
        }
        _withdrawSession();
      }
    } catch (failure) {
      if (current() && failure is GatewayHttpFailure && failure.sessionDenied) {
        _withdrawSession();
      } else if (current() &&
          (failure is GatewayIdentityRejected ||
              failure is GatewayHttpFailure && failure.denied)) {
        _accessDenied(
          failure is GatewayIdentityRejected ? failure.reason : null,
        );
      } else if (current() &&
          failure is GatewayHttpFailure &&
          const [404, 410].contains(failure.status) &&
          (view == null || joiningWindow) &&
          launchReading != null) {
        _cancel();
        _forgetScreen(host);
        error = '原会话已失效，请重新选择';
        notifyListeners();
      } else if (current()) {
        if (connecting && view == null && interruptedNetwork(failure)) {
          rethrow;
        }
        if (view == null &&
            resumingScreen &&
            launchReading is WarmReading &&
            transientReadFailure(failure)) {
          rethrow;
        }
        if (view != null &&
            _rootFeed?.current == true &&
            transientReadFailure(failure)) {
          _readInterrupted(failure);
        } else {
          error = _syncFailure;
        }
      }
    } finally {
      if (current()) _finishRefresh();
      if (current()) {
        _rootFeed?.syncInterval();
        if (beforePublish !=
            (view, messages, chats, moreChats, selected, error)) {
          notifyListeners();
        }
        if (current() && _rootFeed?.verifyPending() == true) {
          // Full verification already includes the directory and latest page.
          dirty = false;
        } else if (dirty && current()) {
          dirty = false;
          unawaited(refresh(directory: _directoryDirty));
        }
      }
    }
  }

  void rememberCursor(
    int ticket,
    String key,
    String text,
    TextSelection selection,
  ) {
    if (ticket != generation ||
        !connected ||
        view == null ||
        key != draftKey ||
        text != draft ||
        !DraftCursor.valid(text, selection)) {
      return;
    }
    final next = DraftCursor.position(text, selection);
    if (cursor == next) return;
    cursor = next;
    unawaited(cursors.write(key, text, next));
  }

  void _persistLocalEditor(LaunchReading? held) {
    if (held == null ||
        held.editorKey != draftKey ||
        held.editor != session.editor ||
        pending.isNotEmpty ||
        !recovery.compose) {
      return;
    }
    if (held.edited) {
      held.edited = false;
      unawaited(edit(draft, selection: cursor));
    } else if (held.input != null) {
      unawaited(cursors.write(draftKey, draft, cursor));
    }
  }

  final editorRevision = ValueNotifier<int>(0);

  // Only labels travel from a verified picker to this editor. A write still
  // requires a new capability check and the authoritative model directory.
  Object? _modelNameScope;
  Map<String, String> _modelNames = const {};

  Object _modelScope(Snapshot source) =>
      (generation, source.binding, source.meta['modelCatalogIdentity']);

  String modelLabel(Snapshot source) {
    final id = str(source.meta['model']);
    if (id.isEmpty) return '模型';
    return _modelNameScope == _modelScope(source) ? _modelNames[id] ?? id : id;
  }

  void rememberModelNames(Snapshot source, ModelDirectory directory) {
    if (view?.proof != source.proof ||
        !source.canModel ||
        directory.model != source.meta['model'] ||
        directory.effort != str(source.meta['effort'])) {
      return;
    }
    _modelNameScope = _modelScope(source);
    _modelNames = {for (final row in directory.options) row.id: row.name};
    editorRevision.value++;
  }

  Future<void> edit(String text, {TextSelection? selection}) async {
    final key = draftKey, ticket = generation;
    final old = cursor;
    draft = text;
    cursor = DraftCursor.position(text, selection);
    if (old != null || cursor != null) {
      unawaited(cursors.write(key, text, cursor));
    }
    editorRevision.value++;
    if (canSubmit) resumeTiming?.call(Stage.sendReady);
    try {
      final port = io;
      if (port is PrivateTransport) {
        await port.queueEdit('draft:$key', text);
      } else {
        await port.save('draft:$key', text);
      }
    } catch (_) {
      if (ticket != generation || key != draftKey || draft != text) return;
      error = '草稿未保存';
      notifyListeners();
    }
  }

  void _reportComposerError(String message) {
    error = message;
    notifyListeners();
  }

  void _notifyQueue() => notifyListeners();
  Future<bool> _clearSent(String key, int ticket, int revision) async {
    bool current() =>
        ticket == generation &&
        key == draftKey &&
        revision == session.editor.revision;
    if (!current()) return false;
    await io.save('draft:$key', null);
    if (!current()) return false;
    await cursors.write(key, '', null);
    await io.save('files:$key', null);
    await io.save('composition:$key', null);
    await io.save('quotes:$key', null);
    if (current()) {
      composition = Composition();
      quotes = const DraftQuotes.empty();
      cursor = null;
      draft = '';
      files = const [];
      return true;
    }
    return false;
  }

  Future<void> acknowledge() async {
    if (busy || projectBusy || pending.isEmpty || suspended || pickerPaused) {
      return;
    }
    await _removePending(view, generation, pending);
  }

  Future<void> _removePending(Snapshot? target, int t, String marker) async {
    final attach = target?.attachmentIdentity == null
        ? null
        : _attachKey(target!);
    final key = marker.startsWith('attach:') && attach != null
        ? attach
        : 'pending:$draftKey';
    if (await io.read(key) != marker ||
        generation != t ||
        view?.binding != target?.binding ||
        pending != marker ||
        suspended ||
        pickerPaused) {
      throw StateError('原操作记录已变化');
    }
    await io.save(key, null);
    final remaining = attach != null && key != attach
        ? await io.read(attach) ?? ''
        : '';
    if (t == generation && pending == marker) {
      pending = remaining;
      error = '';
      notifyListeners();
    }
  }

  Future<bool> act(Snapshot s, String action, [Json args = const {}]) async {
    if (!connected ||
        onlineActionsPaused ||
        suspended ||
        pickerPaused ||
        projectBusy ||
        busy ||
        pending.isNotEmpty ||
        view?.proof != s.proof ||
        !recovery.compose ||
        !s.writable) {
      return false;
    }
    final ticket = generation,
        permit = writePermit,
        key = draftKey,
        id = uuid.v4(),
        original = draft,
        revision = session.editor.revision,
        quoted = quotes;
    final options = composition;
    final sending = ['send', 'queue', 'steer'].contains(action);
    if (sending &&
        (outbox.occupied ||
            SlashInput(original).reserved ||
            !quoted.fits(original))) {
      return false;
    }
    final text = sending ? quoted.message(original) : original;
    if (sending) flushEdits();
    final marker = pendingMarker(action, args['action'], id);
    bool dispatched = false;
    busy = true;
    error = '';
    notifyListeners();
    void check(bool valid) {
      if (!valid ||
          ticket != generation ||
          permit == null ||
          permit != writePermit ||
          view?.proof != s.proof) {
        throw StateError('状态已变化');
      }
    }

    try {
      final enabled = await api.authenticate();
      check(enabled.contains(s.chat.entry.id));
      final current = await api.member(
        s.chat.entry,
        s.chat.id,
        offset: directoryOffset,
      );
      check(
        current != null &&
            !current.readOnly &&
            current.row['cwd'] == s.chat.row['cwd'],
      );
      final fresh = await api.recent(current!);
      check(fresh.writable && s.proof == fresh.proof);
      String path = s.chat.route(action);
      Json body = {...args};
      if (sending) {
        check(
          (action == 'send'
                  ? fresh.canSend
                  : fresh.liveModes(options).contains(action) &&
                        s.liveModes(options).contains(action)) &&
              options.available(fresh) &&
              (text.trim().isNotEmpty || files.isNotEmpty) &&
              text.length <= 100000 &&
              attachmentsReady(fresh, files),
        );
        if (options.skills.isNotEmpty) {
          final catalog = await readSkills(io, fresh, options.ids);
          check(
            !catalog.cached &&
                catalog.selected.length == options.skills.length &&
                options.skills.every(
                  (skill) => catalog.selected.any(
                    (v) => v.id == skill.id && v.name == skill.name,
                  ),
                ),
          );
        }
        DraftAttachment.validate(files);
        for (final file in files.where((f) => f.reference != null)) {
          final info = await io.request(
            "${s.chat.route('workspace/info')}&path=${encode(file.path)}",
          );
          check(
            info['absolutePath'] == file.reference!['absolutePath'] &&
                info['kind'] == file.row['kind'] &&
                info['path'] == file.path &&
                info['scope'] != 'host',
          );
        }
        if (action == 'send') {
          path = deliveryPath(s, id, api.gatewayId);
          final pre = await io.request(path);
          check(
            pre['deliveryVersion'] == 1 &&
                pre['account'] == s.account &&
                (!pre.containsKey('id') || pre['id'] == id) &&
                pre['status'] == 'notFound' &&
                pre['ready'] == true,
          );
        } else {
          final latest = await api.recent(current);
          check(
            latest.proof == fresh.proof &&
                latest.liveModes(options).contains(action),
          );
          path = fresh.deep ? s.chat.entry.base('send') : s.chat.route('send');
        }
        check(original == draft && quoted == quotes && options == composition);
        body = {
          'id': id,
          if (action == 'send' || fresh.deep) 'sessionId': s.chat.id,
          'text': text,
          'mode': action,
          if ((fresh.deep ? action == 'send' : action != 'steer') &&
              fresh.supportsPlan)
            'workMode': options.plan(fresh) ? 'plan' : 'default',
          if (options.skills.isNotEmpty)
            if (fresh.deep)
              'plugins': [for (final skill in options.skills) skill.name]
            else
              'skills': options.ids,
          if (!fresh.deep) 'uiLocale': 'zh-CN',
          if (files.isNotEmpty) ...{
            'attachments': [
              for (final f in files)
                if (f.reference == null) f.id,
            ],
            if (!fresh.deep)
              'references': [
                for (final f in files)
                  if (f.reference != null) f.reference,
              ],
          },
        };
      } else if (action == 'permissions') {
        final preset = str(args['preset']);
        final catalog = await permissions(s, ticket);
        check(
          catalog.allows(preset) &&
              (preset != 'full-access' || args['confirmed'] == true),
        );
        if (s.deep) {
          check(
            args['confirmed'] == true && args['label'] == catalog.label(preset),
          );
          path = s.chat.entry.base('access');
          body = {'mode': preset};
        } else {
          body = {
            'preset': preset,
            'confirmed': preset == 'full-access',
            'expectedRuntime': fresh.access['runtime'],
          };
        }
      } else if (action == 'composer-action') {
        final op = str(args['action']),
            objective = str(args['objective']).trim();
        check(
          fresh.commands.contains(op) &&
              (['create', 'edit'].contains(op)
                  ? objective.isNotEmpty &&
                        objective.length <= 4000 &&
                        quotes.items.isEmpty &&
                        files.isEmpty &&
                        composition.skills.isEmpty
                  : objective.isEmpty),
        );
        if (s.deep) {
          final command = fresh.deepCommand(op, objective, id);
          path = command.path;
          body = command.body;
        } else {
          body = {
            'action': op,
            'objective': objective,
            'id': id,
            'version': fresh.meta['composerVersion'],
            'account': fresh.account,
          };
        }
      } else if (action == 'stop-task') {
        final row = args['task'];
        check(
          fresh.deepControl &&
              fresh.canReadTasks &&
              row is TaskRow &&
              row.stoppable,
        );
        final data = await io.request(fresh.chat.route('tasks'));
        final tasks = TaskList(fresh, data);
        check(tasks.items.any((row as TaskRow).sameTask));
        body = {'taskId': row.id};
      } else if (action == 'stop') {
        check(fresh.canStop);
        if (!s.deep) {
          path = s.chat.route('interrupt-turn');
          body = {
            'version': s.meta['stopVersion'],
            'account': s.account,
            'turnId': s.turn,
          };
        }
      } else if (action == 'respond') {
        check(
          fresh.cards.any(
            (c) =>
                c['id'] == args['requestId'] &&
                c['version'] == args['version'] &&
                (c['method'] == planMethod
                    ? validPlanResponse(obj(args['response']))
                    : questionForms.validAnswer(
                        c,
                        obj(args['response']),
                        fresh.deep,
                      )),
          ),
        );
        if (!s.deep) {
          path = s.chat.route('reply-request');
          body['account'] = s.account;
        } else {
          body = {'requestId': args['requestId'], ...obj(args['response'])};
        }
      } else if (action == 'settings') {
        check(fresh.canModel);
        final directory = await api.modelDirectory(fresh);
        check(directory.matches(args) && view?.canModel == true);
        if (s.deep) {
          body['modelCatalogIdentity'] = fresh.meta['modelCatalogIdentity'];
        } else {
          path =
              "${s.chat.route('model-choice')}&version=${s.meta['modelVersion']}";
          body['account'] = s.account;
        }
      } else {
        return false;
      }
      if (s.deep && !sending) {
        if (!['permissions', 'composer-action'].contains(action)) {
          path = s.chat.entry.base(action);
        }
        body.addAll({'id': id, 'sessionId': s.chat.id});
      }
      if (fresh.requiresVersion && action != 'send') {
        body.addAll({
          'webVersion': fresh.stateVersion,
          'webAccount': fresh.account,
        });
      }
      check(true);
      await io.save('pending:$key', marker);
      if (ticket != generation ||
          permit == null ||
          permit != writePermit ||
          view?.proof != s.proof ||
          action == 'respond' &&
              obj(args['response']).containsKey('sketch') &&
              !view!.cards.any(
                (c) =>
                    c['id'] == args['requestId'] &&
                    c['version'] == args['version'] &&
                    questionForms.validAnswer(c, obj(args['response']), s.deep),
              ) ||
          sending &&
              (original != draft ||
                  quoted != quotes ||
                  options != composition)) {
        // The mutation lock is still ours. No request reached the gateway.
        if (await io.read('pending:$key') == marker) {
          await io.save('pending:$key', null);
        }
        throw StateError('提交前会话已变化');
      }
      dispatched = true;
      final result = await io.request(path, body);
      if (ticket != generation) return false;
      if (action == 'respond' &&
          ((!s.deep &&
                  (result['status'] != 'submitted' ||
                      result['version'] != args['version'])) ||
              result.containsKey('requestId') &&
                  result['requestId'] != args['requestId'])) {
        _mismatchedApproval = marker;
        throw StateError('审批回执不匹配');
      }
      if (s.deep &&
          ['permissions', 'composer-action', 'stop-task'].contains(action)) {
        if (result['status'] != 'accepted' ||
            action == 'permissions' && result['mode'] != body['mode']) {
          throw StateError('原生操作待核对');
        }
      } else if (action == 'permissions') {
        if (result['applied'] != true ||
            result['confirmed'] != true ||
            result['permissionMode'] != body['preset']) {
          throw StateError('权限结果待核对');
        }
      } else if (action == 'composer-action') {
        if (!commandReceipt(result, body['action'], id, s.chat.id)) {
          throw StateError('目标结果待核对');
        }
      } else if (![
        'accepted',
        'queued',
        'sent',
        'delivered',
        'ready',
        'submitted',
        'requested',
        'applied',
        'confirmed',
      ].contains(result['status'])) {
        throw StateError('未确认写入');
      }
      if (action == 'settings') {
        check(
          s.deep
              ? result['status'] == 'accepted' &&
                    result['model'] == args['model'] &&
                    (args['effort'] == '' || result['effort'] == args['effort'])
              : result['status'] == 'applied' &&
                    result['version'] == s.meta['modelVersion'],
        );
      } else if (sending) {
        if ((s.deep && action != 'send'
            ? result.containsKey('id') && result['id'] != id ||
                  !['queued', 'accepted'].contains(result['status'])
            : result['id'] != id ||
                  !acceptedMessage.contains(result['status']))) {
          throw StateError('消息回执待核对');
        }
        await _clearSent(key, ticket, revision);
      } else if (action == 'stop' && !s.deep && result['turnId'] != s.turn) {
        throw StateError('停止回执不匹配');
      }
      await io.save('pending:$key', null);
      return true;
    } catch (_) {
      if (ticket == generation) {
        if (dispatched) {
          pending = marker;
        } else {
          error = '状态已变化，操作未提交，请刷新后重试';
        }
      }
      return false;
    } finally {
      busy = false;
      notifyListeners();
      if (ticket == generation) await refresh();
    }
  }

  String _creationKey(Entry e) =>
      'creation:${jsonEncode([scope, e.id, e.host])}';
  static final _creationId = RegExp(
    r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
  );

  bool _canCreate(Entry e, int ticket) =>
      connected &&
      !suspended &&
      !pickerPaused &&
      recovery.compose &&
      generation == ticket &&
      entry == e &&
      e.create;

  bool get canOpenCreation {
    final target = entry;
    return target != null &&
        _canCreate(target, generation) &&
        !busy &&
        !projectBusy &&
        !onlineActionsPaused;
  }

  Future<String> creationReceipt(Entry e) async {
    final ticket = generation, key = _creationKey(e);
    if (!_canCreate(e, ticket) ||
        !(await api.authenticate()).contains(e.id) ||
        !_canCreate(e, ticket)) {
      throw StateError('接入已变化');
    }
    final marker = await io.read(key);
    if (!_canCreate(e, ticket) ||
        key != _creationKey(e) ||
        marker != null && !_creationId.hasMatch(marker)) {
      throw StateError('创建记录已变化');
    }
    return marker ?? '';
  }

  Future<void> acknowledgeCreation(
    Entry e,
    String id,
    bool Function() current,
  ) async {
    if (busy || projectBusy || id.isEmpty || !current()) {
      throw StateError('操作已变化');
    }
    busy = true;
    notifyListeners();
    try {
      final key = _creationKey(e);
      if (await creationReceipt(e) != id ||
          !current() ||
          key != _creationKey(e)) {
        throw StateError('创建记录已变化');
      }
      await io.save(key, null);
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> create(
    Entry e,
    String project,
    String title, {
    Json? expected,
    bool Function()? sourceValid,
    Future<void> Function()? onCreated,
  }) async {
    final t = generation, key = _creationKey(e), id = uuid.v4();
    final permit = writePermit;
    bool current() =>
        permit != null &&
        permit == writePermit &&
        _canCreate(e, t) &&
        key == _creationKey(e) &&
        sourceValid?.call() != false;
    if (!current() ||
        projectBusy ||
        busy ||
        project.isEmpty ||
        title.runes.length > 120) {
      return;
    }
    busy = true;
    notifyListeners();
    var sent = false;
    try {
      if ((await creationReceipt(e)).isNotEmpty) {
        if (current()) error = '创建结果待核对，请先刷新列表';
        return;
      }
      if (!current()) return;
      final fresh = (await api.projects(
        e,
      )).where((p) => p['key'] == project).singleOrNull;
      if (fresh == null ||
          expected != null &&
              [
                'key',
                'name',
                'host',
                'type',
                'cwd',
                'projectId',
                'workspaceId',
                'environment',
                'hostIdentity',
                'surface',
                'provider',
                'auth',
                'owner',
              ].any((k) => expected[k] != fresh[k])) {
        throw StateError('项目已变化');
      }
      if (!current()) return;
      if (e.id == 'codex' && project != 'local|independent') {
        final trust = await io.request('/api/projects/trust', {
          'key': project,
          'confirmed': false,
        });
        if (trust['required'] != false) throw StateError('目录未受信任');
      }
      if (!current() || (await creationReceipt(e)).isNotEmpty || !current()) {
        return;
      }
      // Reserve before dispatch. A failed or stale reply leaves the marker intact.
      await io.save(key, id);
      if (!current()) {
        if (await io.read(key) == id) await io.save(key, null);
        return;
      }
      sent = true;
      final result = await io
          .request(e.deep ? e.base('create') : '/api/sessions${e.suffix}', {
            'id': id,
            'title': title,
            if (e.deep) 'projectKey': project else 'project': project,
            if (e.id == 'codex') 'kind': 'desktop',
          });
      if (!current()) return;
      final sid = str(e.deep ? obj(result['result'])['id'] : result['id']);
      if (e.deep
          ? result['status'] != 'ready' ||
                sid.trim().isEmpty ||
                sid.runes.length > 512 ||
                RegExp(r'[\x00-\x1f\x7f]').hasMatch(sid)
          : !_creationId.hasMatch(sid) || result['host'] != e.host) {
        throw StateError('结果待核对');
      }
      if (await creationReceipt(e) != id || !current()) return;
      await io.save(key, null);
      if (!current()) return;
      await onCreated?.call();
      if (t == generation) {
        await chooseExact(e, jsonEncode([e.id, e.host, sid]));
      }
    } catch (_) {
      if (t == generation) error = sent ? '创建结果待核对，请先刷新列表' : '请检查项目与接入状态';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _clearRecoveryNotice();
    _passiveSave?.cancel();
    _disposed = true;
    if (io case final PrivateTransport port
        when port.onRouteChanged == _nativeRouteChanged) {
      port.onRouteChanged = null;
    }
    quota.dispose();
    releases.dispose();
    _background?.dispose();
    timing.ui.enable(false);
    editorRevision.dispose();
    agentNotices.dispose();
    library.closeRetained();
    _clearScopeMemory();
    launchReading = null;
    _stopFeed();
    connection++;
    _cancel();
    unawaited(io.close());
    super.dispose();
  }
}
