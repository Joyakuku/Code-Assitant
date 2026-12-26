part of 'workbench.dart';

// A display-only projection. This object cannot issue requests or construct a
// Snapshot. Only the authenticated session can supply controls and cursors.
class LaunchReading {
  LaunchReading(
    this.scope,
    this.binding,
    this.title,
    this.rows,
    this.prefs,
    this.mark,
    this.open, [
    SessionEditor? active,
  ]) : editor = active ?? SessionEditor();
  final String scope, binding, title;
  final List<Json> rows;
  final DisplayPreferences prefs;
  final ReadingPosition? mark;
  // A user gesture during the network wait supersedes the saved bookmark.
  bool moved = false;
  ReadingPosition? currentMark;
  void moveTo(ReadingPosition? point) {
    moved = true;
    currentMark = point;
  }

  final List<(String, String)> open;
  // Transient only. The encrypted projection never contains editor contents.
  List<Json>? mountedRows;
  int revision = 0;
  bool newTail = false;
  final resized = <String>{};
  bool get durable => rows.isNotEmpty && prefs.startup == 'recent';
  Set<String> mountedGaps = const {};
  BodyShelf? completed;
  final comments = <(String, String, String), List<Json>>{};
  DraftQuotes? quotes;
  List<String> fileNames = const [];
  final SessionEditor editor;
  String? get input => editor.text;
  set input(String? value) => editor.text = value;
  TextSelection? get selection => editor.selection;
  set selection(TextSelection? value) => editor.selection = value;
  bool get edited => editor.dirty;
  set edited(bool value) => editor.dirty = value;
  // Eligibility belongs to the document. A previous partition check cannot
  // authorize typing while the foreground window is validating its owner.
  bool mayEdit = false;
  bool _partitionVerified = true;
  bool get editable => mayEdit && _partitionVerified;
  bool _pendingMessage = false;
  bool get writingNext => _pendingMessage && _partitionVerified;
  String get editorKey => jsonEncode([scope, binding]);
  String get chat => jsonDecode(binding)[0] as String;
  Json get journalData => {
    'schema': 2,
    'newTail': newTail,
    'gaps': mountedGaps.toList(),
    ..._record,
  };
  String get encoded => jsonEncode(_record);
  Json get _record => {
    'scope': scope,
    'binding': binding,
    'title': title,
    'rows': rows,
    'mark': mark?.coordinates.encoded,
    'open': [
      for (final t in open) [t.$1, t.$2],
    ],
  };

  static String _excerpt(String text, int limit, {bool partial = false}) {
    if (!partial && text.length <= limit) return text;
    if (limit < 2) return '';
    if (text.length < limit) return '$text…';
    final out = StringBuffer();
    for (final cluster in text.characters) {
      if (out.length + cluster.length >= limit) break;
      out.write(cluster);
    }
    return out.isEmpty ? '' : '$out…';
  }

  // A cold projection may outlive the process. Keep only counts, geometry,
  // and indices into the bounded excerpt, never a file route or a body page.
  static Json decoration(Reading source, String text, {required bool warm}) {
    final row = source.root, s = source.snapshot;
    if (row['role'] == 'fileChanges') {
      final changes = TurnChanges.parse(row);
      if (changes == null) return {};
      return {
        'changes': [
          changes.files.length,
          changes.added,
          changes.removed,
          changes.basis == '净变更',
          TurnReview(source).matches(source.messages),
        ],
      };
    }
    final body = source.bodies.lookup(s, row);
    final retained = source.bodies.display(s, row);
    // Most history rows were never on screen. Without a file manifest,
    // postpone their display-only path scan until a row is actually built.
    final lazy =
        warm &&
        retained == null &&
        body?.files.isNotEmpty != true &&
        source.replyFiles.files(row).isEmpty;
    final layout = lazy
        ? ReplyLayout.none
        : retained?.layout ??
              ReplyLinks(
                source.replyFiles,
                row,
                body?.text ?? str(row['text']),
                body?.files,
              ).display(row);
    final attachments = attachmentLabels(source);
    final id = warm ? null : displayBodyKey(s, row);
    final complete =
        retained?.text ?? (body?.complete == true ? body?.text : null);
    return {
      if (lazy) 'parsePaths': true,
      if (!layout.empty)
        if (warm) 'layout': layout else 'references': layout.encode(row, text),
      if (attachments.isNotEmpty)
        if (warm)
          'badges': attachments
        else
          'labels': ReplyLayout.labels(attachments, text),
      if (row['truncated'] == true) 'paged': true,
      if (!warm && complete != null && complete == text && id != null)
        'bodyKey': id,
      if ((source.side?.answers ?? source.w.answers).containsKey(row['key']))
        'answer': true,
    };
  }

  void restoreBodies(Workbench w, Snapshot fresh) {
    final displayed = {
      for (final row in rows)
        if (row['bodyKey'] != null) row['key']: row,
    };
    if (displayed.isEmpty) return;
    for (final row in (fresh.wire['rows'] as List).whereType<Json>()) {
      final saved = displayed[row['key']];
      if (saved == null ||
          saved['version'] != row['version'] ||
          saved['role'] != row['role'] ||
          saved['bodyKey'] != displayBodyKey(fresh, row)) {
        continue;
      }
      final layout = ReplyLayout.decode(saved);
      if (layout != null) {
        w.bodies.rememberDisplay(fresh, row, (
          text: str(saved['text']),
          layout: layout,
        ));
      }
    }
  }

  static bool publicRow(Json row) =>
      ['user', 'assistant'].contains(row['role']) &&
      !isProcess(row) &&
      !isReasoning(row) &&
      row['interaction'] != 'response' &&
      [null, '', 'commentary', 'final_answer'].contains(row['phase']) &&
      ![
        'plan',
        'loading',
        'placeholder',
        'contextCompaction',
      ].contains(row['kind']);

  static Json warmRow(Reading source) {
    final row = source.root, s = source.snapshot;
    final text =
        source.bodies.display(s, row)?.text ??
        source.bodies.lookup(s, row)?.text ??
        str(row['text']);
    return {
      'key': row['key'],
      'version': str(row['version']),
      'role': row['role'],
      'text': text,
      if (row['turnId'] is String) 'turnId': row['turnId'],
      if (row['phase'] == 'commentary') 'phase': 'commentary',
      ...decoration(source, text, warm: true),
      if (row['role'] == 'user') 'timestamp': row['timestamp'],
      if (delegatedInput(row)) 'kind': 'functionCallOutput',
      'actions':
          (source.side?.answers ?? source.w.answers).containsKey(row['key']) ||
          legacyReply(row),
    };
  }

  static LaunchReading? capture(Workbench w) {
    final s = w.view;
    if (s == null ||
        !w.connected ||
        w.suspended ||
        w.pickerPaused ||
        !w.archiveAvailable ||
        w.selected?.key != s.chat.key ||
        w.entry != s.chat.entry ||
        s.access['readable'] == false ||
        s.wire['readable'] == false ||
        w.preferencesInvalid ||
        w.preferences.startup != 'recent' ||
        w.preferences.hidden.contains(s.chat.entry.id) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(s.account) ||
        s.wire['gaps'] == true ||
        s.wire['hasNewer'] == true ||
        [s.chat.row, s.meta].any(
          (m) =>
              m['temporary'] == true ||
              m['sideChat'] == true ||
              m['attachedParent'] != null ||
              m['archived'] == true ||
              m['readable'] == false ||
              m['loadingHistory'] == true,
        )) {
      return null;
    }
    final layout = w._visibleLayout;
    final items = layout.items;
    final owner = layout.hiddenBy[w.location?.key];
    final anchor = owner != null && w.location!.unique(w.messages)
        ? ReadingPosition.at(owner)
        : w.location;
    if (w._journal != null) {
      return _rolling(w, s, layout, anchor);
    }
    final start = anchor == null ? -1 : items.indexWhere(anchor.matches);
    final list = <Json>[];
    int remaining = 24000;
    final backwards = start < 0;
    final gaps = w.session.timeline.gaps;
    // The disk format describes a single contiguous excerpt. Never imply
    // adjacency between the reading position and a disconnected recent page.
    Iterable<Json> contiguous() sync* {
      for (
        int i = backwards ? items.length - 1 : start;
        i >= 0 && i < items.length;
        i += backwards ? -1 : 1
      ) {
        if (!backwards && i != start && gaps.contains(items[i]['key'])) break;
        yield items[i];
        if (backwards && gaps.contains(items[i]['key'])) break;
      }
    }

    final roots = contiguous();
    final projected = roots.expand<Json>((row) {
      final comments = w._screenComments[_groupKey(row)];
      if (comments == null) return [row];
      return backwards ? comments.reversed : comments;
    });
    final seen = <String>{};
    for (final r in projected) {
      if (list.length == 10 || remaining < 2) break;
      var text = str(r['text']);
      if (r['role'] == 'fileChanges') {
        final summary = decoration(Reading(w, r), '', warm: false);
        if (summary.isNotEmpty && seen.add(str(r['key']))) {
          list.add({
            'key': r['key'],
            'version': r['version'],
            'role': 'fileChanges',
            'text': '',
            ...summary,
          });
        }
        continue;
      }
      if (isProcess(r) ||
          isReasoning(r) ||
          !['assistant', 'user'].contains(r['role']) ||
          text.trim().isEmpty &&
              (r['attachments'] is! List ||
                  (r['attachments'] as List).isEmpty) ||
          r['interaction'] == 'response' ||
          r['truncated'] == true && r['role'] != 'assistant' ||
          ![null, '', 'commentary', 'final_answer'].contains(r['phase']) ||
          [
            'plan',
            'loading',
            'placeholder',
            'contextCompaction',
          ].contains(r['kind'])) {
        continue;
      }
      final key = str(r['key']);
      if (key.isEmpty || !seen.add(key)) continue;
      final body = r['truncated'] == true ? w.bodies.lookup(s, r) : null;
      text = _excerpt(
        w.bodies.display(s, r)?.text ?? body?.text ?? text,
        remaining,
        partial:
            r['truncated'] == true &&
            body?.complete != true &&
            w.bodies.display(s, r) == null,
      );
      if (text.trim().isEmpty &&
          (r['attachments'] is! List || (r['attachments'] as List).isEmpty)) {
        continue;
      }
      remaining -= text.length;
      list.add({
        'key': str(r['key']),
        'role': r['role'],
        'text': text,
        'version': str(r['version']),
        ...decoration(Reading(w, r), text, warm: false),
        if (delegatedInput(r)) 'kind': 'functionCallOutput',
        if (r['role'] == 'user' &&
            (r['timestamp'] is num ||
                r['timestamp'] is String && r['timestamp'].length <= 64))
          'timestamp': r['timestamp'],
        if (w.answers.containsKey(key) || legacyReply(r)) 'actions': true,
        'changesAfter': ?layout.deferred[r],
        if (w._expanded.any((t) => t.$2 == key)) 'expanded': true,
        if (w._headers.containsKey(r['key'])) 'summary': w._headers[r['key']],
      });
    }
    if (list.isEmpty) return null;
    return LaunchReading(
      w.scope,
      s.binding,
      s.chat.title,
      start < 0 ? list.reversed.toList() : list,
      w.preferences,
      start >= 0 ? anchor : null,
      w._expanded,
    );
  }

  // Keep the reading position independent of the recent tail. Preserve
  // discontinuities and never serialize tools, live file capabilities or drafts.
  static LaunchReading? _rolling(
    Workbench w,
    Snapshot s,
    TurnLayout layout,
    ReadingPosition? anchor,
  ) {
    final projected = <Json>[];
    final gaps = <String>{};
    var gap = false;
    for (final r in layout.items) {
      gap = gap || w.session.timeline.gaps.contains(r['key']);
      final comments = w._screenComments[_groupKey(r)];
      for (final row in comments ?? [r]) {
        if (!publicRow(row) && row['role'] != 'fileChanges') continue;
        if (gap) gaps.add(str(row['key']));
        projected.add(row);
        gap = false;
      }
    }
    final saved = _select(projected, gaps, anchor, (r, budget) {
      if (r['role'] == 'fileChanges') {
        final meta = decoration(Reading(w, r), '', warm: false);
        return meta.isEmpty
            ? null
            : {
                'key': r['key'],
                'version': str(r['version']),
                'role': 'fileChanges',
                'text': '',
                ...meta,
              };
      }
      final body = r['truncated'] == true ? w.bodies.lookup(s, r) : null;
      final shown = w.bodies.display(s, r);
      final text = _tail(shown?.text ?? body?.text ?? str(r['text']), budget);
      if (text.trim().isEmpty &&
          (r['attachments'] is! List || (r['attachments'] as List).isEmpty)) {
        return null;
      }
      // Do not rescan old Markdown or megabyte-long text on every tick.
      // Rows without a manifest can resolve paths lazily when mounted.
      final simple =
          shown == null &&
          body == null &&
          r['attachments'] == null &&
          w.replyFiles.files(r).isEmpty;
      final meta = simple
          ? <String, dynamic>{
              'parsePaths': true,
              if (r['truncated'] == true) 'paged': true,
              if (w.answers.containsKey(r['key'])) 'answer': true,
            }
          : decoration(Reading(w, r), text, warm: false);
      final partial =
          (r['truncated'] == true && shown == null && body?.complete != true) ||
          (s.active &&
              identical(r, projected.last) &&
              r['role'] == 'assistant');
      return {
        'key': r['key'],
        'role': r['role'],
        'text': text,
        'version': str(r['version']),
        ...meta,
        if (partial) 'partial': true,
        if (delegatedInput(r)) 'kind': 'functionCallOutput',
        if (r['role'] == 'user' &&
            (r['timestamp'] is num ||
                r['timestamp'] is String && r['timestamp'].length <= 64))
          'timestamp': r['timestamp'],
        if (w.answers.containsKey(r['key']) || legacyReply(r)) 'actions': true,
        if (!partial) 'changesAfter': ?layout.deferred[r],
        if (w._expanded.any((t) => t.$2 == r['key'])) 'expanded': true,
        if (w._headers.containsKey(r['key'])) 'summary': w._headers[r['key']],
      };
    });
    if (saved.rows.isEmpty) return null;
    return LaunchReading(
        w.scope,
        s.binding,
        s.chat.title,
        saved.rows,
        w.preferences,
        anchor,
        w._expanded,
      )
      ..newTail = anchor != null && w._unreadTail
      ..mountedGaps = saved.gaps;
  }

  static String _tail(String text, int budget) {
    if (text.length <= budget) return text;
    int start = text.length - budget + 1;
    if ((text.codeUnitAt(start) & 0xfc00) == 0xdc00) start++;
    return '…${text.substring(start)}';
  }

  static ({List<Json> rows, Set<String> gaps}) _select(
    List<Json> source,
    Set<String> gaps,
    ReadingPosition? mark,
    Json? Function(Json, int) project,
  ) {
    final anchor = mark == null ? -1 : source.indexWhere(mark.matches);
    final kept = <int, Json>{};
    final seen = <String>{};
    var remaining = 1200000;
    void take(int i, int limit) {
      final key = str(source[i]['key']);
      if (key.isEmpty || seen.contains(key) || limit < 2) return;
      final item = project(source[i], limit);
      if (item == null) return;
      kept[i] = item;
      seen.add(key);
      remaining -= str(item['text']).length;
    }

    // Reserve space for a distant bookmark before taking the latest rows.
    if (anchor >= 0 && anchor < source.length - 1) {
      for (
        int i = anchor;
        i < source.length - 1 && i < anchor + 10 && remaining > 1100000;
        i++
      ) {
        take(i, remaining - 1100000);
      }
    }
    int count = 0;
    for (
      int i = source.length - 1;
      i >= 0 && remaining >= 2 && count < 100;
      i--
    ) {
      take(i, remaining);
      if (kept.containsKey(i)) count++;
    }
    final order = kept.keys.toList()..sort();
    final breaks = <String>{};
    int previous = -1;
    for (final i in order) {
      final row = kept[i]!, key = str(row['key']);
      if (i > previous + 1 ||
          gaps.contains(key) ||
          str(row['text']).startsWith('…') &&
              str(row['text']) != str(source[i]['text'])) {
        breaks.add(key);
      }
      previous = i;
    }
    return (rows: [for (final i in order) kept[i]!], gaps: breaks);
  }

  static Future<LaunchReading?> read(
    Transport io,
    String host,
    String owner, {
    ReadingJournal? journal,
  }) async {
    final frames = await journal?.port.readFrames(host);
    final extended = frames != null && frames.isNotEmpty;
    final Json data;
    if (extended) {
      data = frames.fold<int>(0, (sum, f) => sum + f.length) > 65536
          ? await compute(ReadingJournal.restore, frames)
          : ReadingJournal.restore(frames);
    } else {
      final raw = await io.read(_screenKey(host));
      if (raw == null || raw.length > 160000) return null;
      data = obj(jsonDecode(raw));
    }
    final scope = str(data['scope']), binding = str(data['binding']);
    final identity = jsonDecode(scope), parts = jsonDecode(binding);
    if (identity is! List ||
        identity.length != 2 ||
        identity.first != host ||
        DraftUsage.owner(scope) != owner ||
        parts is! List ||
        parts.length != 7 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(str(parts[1]))) {
      return null;
    }
    final chat = str(parts.first), entry = savedEntry(chat);
    if (entry == null) return null;
    final values = await Future.wait([
      io.read('last:$scope'),
      io.read(preferenceKey(scope)),
    ]);
    if (values.first != chat) return null;
    final prefs = DisplayPreferences.decode(values.last);
    if (prefs.startup != 'recent' || prefs.hidden.contains(entry)) return null;
    final list = (data['rows'] as List).cast<Json>();
    final keys = <String>{};
    int remaining = extended ? 1200000 : 24000;
    if (list.isEmpty || list.length > (extended ? 110 : 10)) return null;
    for (final row in list) {
      if (row['role'] == 'fileChanges') {
        if (row['changes'] case [
          int count,
          int plus,
          int minus,
          bool _,
          bool _,
        ]) {
          if (str(row['key']).isEmpty ||
              !keys.add(row['key']) ||
              row['version'] is! String ||
              row['text'] != '' ||
              row.length != 5 ||
              count < 1 ||
              count > 512 ||
              plus < 0 ||
              minus < 0 ||
              plus > count * 0x7fffffff ||
              minus > count * 0x7fffffff) {
            return null;
          }
          continue;
        }
        return null;
      }
      final labels = ReplyLayout.readLabels(
        row['labels'] ?? [],
        str(row['text']),
      );
      if (labels == null ||
          ReplyLayout.decode(row) == null ||
          row['paged'] != null && row['paged'] != true ||
          row['answer'] != null && row['answer'] != true ||
          row['bodyKey'] != null &&
              (row['paged'] != true ||
                  !RegExp(r'^[a-f0-9]{64}$').hasMatch(str(row['bodyKey'])))) {
        return null;
      }
      remaining -= str(row['text']).length;
      if (remaining < 0 ||
          str(row['key']).isEmpty ||
          !keys.add(str(row['key'])) ||
          !['user', 'assistant'].contains(row['role']) ||
          str(row['text']).trim().isEmpty && labels.isEmpty ||
          row['version'] is! String ||
          row['summary'] != null &&
              (row['summary'] is! String || row['summary'].length > 96) ||
          row['expanded'] != null && row['expanded'] is! bool ||
          row['actions'] != null && row['actions'] is! bool ||
          row.containsKey('changesAfter') &&
              !TurnLayout.validSavedToolbar(row) ||
          row['timestamp'] != null &&
              row['timestamp'] is! num &&
              !(row['timestamp'] is String && row['timestamp'].length <= 64) ||
          row.keys.any(
            (k) => !{
              if (extended && row['partial'] == true) 'partial',
              if (extended && row['parsePaths'] == true) 'parsePaths',
              'key',
              'role',
              'text',
              'version',
              'summary',
              'references',
              'labels',
              'answer',
              'paged',
              'bodyKey',
              'timestamp',
              'actions',
              'changesAfter',
              'expanded',
              'kind',
            }.contains(k),
          )) {
        return null;
      }
    }
    final open = [
      for (final item in (data['open'] as List).take(10))
        (item[0] as String, item[1] as String),
    ];
    return LaunchReading(
        scope,
        binding,
        str(data['title']),
        list,
        prefs,
        ReadingPosition.parse(data['mark']),
        open,
      )
      ..newTail = extended && data['newTail'] == true
      ..mountedGaps = extended
          ? (data['gaps'] as List).cast<String>().where(keys.contains).toSet()
          : const {};
  }
}

// A live route owns its display even if the cold excerpt is empty or the
// user's startup destination is blank. Only the separately filtered excerpt
// can enter the encrypted launch record.
final class WarmReading extends LaunchReading {
  Map<String, Json> retained = const {};
  // Budget belongs to the mounted reader, not an individual socket attempt.

  WarmReading._(
    Workbench w,
    Snapshot s,
    ReadingPosition? point,
    LaunchReading? cold,
  ) : super(
        w.scope,
        s.binding,
        s.chat.title,
        cold?.rows ?? const [],
        w.preferences,
        point,
        w._expanded,
        w.session.editor,
      );

  static WarmReading? fromSession(Workbench w, {LaunchReading? cold}) {
    final s = w.view;
    if (s == null ||
        !w.connected ||
        w.suspended ||
        !w.localLaunchEnabled ||
        w._screenSuppressed == w.generation ||
        w.preferencesInvalid ||
        w.preferences.hidden.contains(s.chat.entry.id) ||
        w.selected?.key != s.chat.key ||
        w.entry != s.chat.entry ||
        s.access['readable'] == false ||
        s.wire['readable'] == false ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(s.account) ||
        w.library.supported && !w.archiveAvailable ||
        [s.chat.row, s.meta].any(
          (m) =>
              m['archived'] == true ||
              m['temporary'] == true ||
              m['sideChat'] == true ||
              m['attachedParent'] != null ||
              m['readable'] == false,
        )) {
      return null;
    }
    final layout = w._visibleLayout;
    final owner = layout.hiddenBy[w.location?.key];
    final point = owner != null && w.location!.unique(w.messages)
        ? ReadingPosition.at(owner)
        : w.location;
    final editable =
        w.recovery.compose && !w.busy && !w.projectBusy && w.pending.isEmpty;
    return WarmReading._(w, s, point, cold)
      ..newTail = cold?.newTail ?? false
      .._retainVisible(w)
      .._pendingMessage = w.recovery.compose && w.canCheckMessage
      ..mayEdit = editable;
  }

  // No disk limit or serialization on the warm rendering path. Project
  // unavailable rows to stable slots. Do not retain tool payloads or grants.
  void _retainVisible(Workbench w) {
    final layout = w._visibleLayout;
    if (w.useDelta) {
      final visible = layout.items.map((r) => r['key']).toSet();
      retained = RecentDelta.retain(
        w.view!,
        (row) => visible.contains(row['key']) && LaunchReading.publicRow(row),
      );
    }
    completed = w.bodies.displayCopy(w.view!, w.replyFiles);
    comments.addAll(w._screenComments);
    quotes = w.quotes;
    fileNames = [for (final file in w.files) str(file.row['name'])];
    mountedGaps = w.session.timeline.gaps;
    mountedRows = [
      for (final row in layout.items)
        {
          'key': row['key'],
          'version': str(row['version']),
          'role': row['role'],
          if (LaunchReading.publicRow(row)) ...{
            ...LaunchReading.warmRow(Reading(w, row)),
            'changesAfter': ?layout.deferred[row],
            if (w._headers.containsKey(row['key']))
              'summary': w._headers[row['key']],
            if (w._expanded.any((t) => t.$2 == row['key'])) 'expanded': true,
          } else if (row['role'] == 'fileChanges') ...{
            ...LaunchReading.decoration(Reading(w, row), '', warm: true),
          } else ...{
            'slot': true,
            if (isProcess(row)) ...{
              'turnId': row['turnId'],
              // In-memory geometry only. Count the steps hidden by this
              // mounted slot when a passive page folds prose into one group.
              if (w.view!.separateProse &&
                  row['processCursor'] == row['key'] &&
                  row['processCount'] is int &&
                  row['processCount'] > 0)
                'processCount': row['processCount'],
            },
            if (comments.containsKey(_groupKey(row)))
              'comments': comments[_groupKey(row)],
            'text':
                w._screenComments[_groupKey(row)]
                    ?.map((e) => str(e['text']))
                    .join('\n') ??
                '',
          },
        },
    ];
  }
}

String _screenKey(String host) => 'launch-reading:v1:$host';
const _enabledKey = 'local:launch-reading:v1';

(String, String, String) _groupKey(Json row) =>
    (str(row['key']), str(row['version']), str(row['turnId']));

extension ReadingRecovery on Workbench {
  // Called only after the entire process group has passed its digest check.
  // Keep bounded display text, never steps, attachments or control payloads.
  void screenComments(int ticket, String binding, Json root, List<Json> steps) {
    if (!localLaunchEnabled ||
        !archiveAvailable ||
        ticket != generation ||
        _screenSuppressed == generation ||
        view?.binding != binding ||
        !RegExp(r'^process-[a-f0-9]{24}$').hasMatch(str(root['key']))) {
      return;
    }
    final key = _groupKey(root);
    final previous = _screenComments[key];
    final comments = <Json>[];
    var remaining = 24000;
    for (final r in steps.reversed) {
      if (remaining < 2 || comments.length == 10) break;
      if (r['role'] != 'assistant' ||
          r['phase'] != 'commentary' ||
          r['kind'] != 'agentMessage' ||
          r['interaction'] != null ||
          r['turnId'] != root['turnId'] ||
          str(r['text']).trim().isEmpty) {
        continue;
      }
      final preview = str(r['text']);
      final old = r['truncated'] == true
          ? previous
                ?.where(
                  (row) =>
                      row['key'] == r['key'] &&
                      row['version'] == r['version'] &&
                      str(row['text']).startsWith(preview),
                )
                .firstOrNull
          : null;
      final text = LaunchReading._excerpt(
        old == null ? preview : str(old['text']),
        remaining,
        partial: old == null && r['truncated'] == true,
      );
      remaining -= text.length;
      comments.add({
        'key': r['key'],
        'version': r['version'],
        'role': 'assistant',
        'phase': 'commentary',
        'text': text,
      });
    }
    _screenComments.removeWhere((k, _) => k.$1 == key.$1);
    if (comments.isEmpty) return;
    _screenComments[key] = comments.reversed.toList();
    while (_screenComments.length > 10) {
      _screenComments.remove(_screenComments.keys.first);
    }
    scheduleScreen();
  }

  List<Json> resumedComments(int ticket, String binding, Json root) {
    if (ticket != generation ||
        view?.binding != binding ||
        !localLaunchEnabled ||
        _screenSuppressed == generation ||
        !resumedTarget(draftKey)) {
      return const [];
    }
    return _screenComments[_groupKey(root)] ?? const [];
  }

  void completeScreenComment(int ticket, Json root, Json item, String text) {
    if (ticket != generation || !localLaunchEnabled) return;
    final comments = _screenComments[_groupKey(root)];
    if (comments == null) return;
    for (final row in comments) {
      if (row['key'] == item['key'] && row['version'] == item['version']) {
        row['text'] = LaunchReading._excerpt(text, 24000);
        scheduleScreen();
        return;
      }
    }
  }

  bool get localLaunchEnabled => _screenEnabled && recoveryError.isEmpty;
  Future<void> _readScreenOption() async {
    try {
      final value = await io
          .read(_enabledKey)
          .timeout(const Duration(seconds: 4));
      _screenEnabled =
          value == 'on' ||
          value == null && (_recoveryRaw == null || recovery.preview);
    } catch (_) {
      _screenEnabled = false;
    }
  }

  Future<void> _writeScreen(String name, String? data) {
    final result = _screenWrites.then((_) async {
      if (data == null) _migratedHost = null;
      await Future.wait([
        if (data == null && io is ReadingPort)
          (_journal ?? ReadingJournal(io as ReadingPort)).erase(name),
        io.save(_screenKey(name), data),
      ]);
      if (data == null) _lastScreen = null;
    });
    _screenWrites = result.catchError((Object _) {});
    return result;
  }

  Future<void> clearLaunchReading({bool all = false}) async {
    _passiveSave?.cancel();
    _screenTimer?.cancel();
    _screenComments.clear();
    _screenSuppressed = generation;
    _lastScreen = null;
    launchReading = null;
    await Future.wait(
      (all ? computers.toList() : [host]).map((name) async {
        await _writeScreen(name, null);
        if (await io.read(_screenKey(name)) != null) throw StateError('清除未确认');
      }),
    );
  }

  Future<void> setLaunchReading(bool value) async {
    if (savingScreen) return;
    savingScreen = true;
    _changedStartup();
    try {
      final expected = value ? 'on' : 'off';
      await io.save(_enabledKey, expected);
      if (await io.read(_enabledKey) != expected) throw StateError('保存未确认');
      _screenEnabled = value;
      if (!value) {
        await clearLaunchReading(all: true);
      } else {
        _screenSuppressed = null;
        scheduleScreen();
      }
    } finally {
      savingScreen = false;
      _changedStartup();
    }
  }

  void _forgetScreen(String name) {
    _passiveSave?.cancel();
    _screenTimer?.cancel();
    launchReading = null;
    _lastScreen = null;
    unawaited(_writeScreen(name, null).catchError((Object _) {}));
  }

  // A refresh can complete immediately before pause, ahead of the next
  // widget build. Apply the same disclosure rules even in that interval.
  TurnLayout get _visibleLayout {
    final current = _screenLayout;
    if (current != null) return current;
    final s = view!;
    final turns = TurnChoices()..restore(s.binding, _expanded);
    final layout = turns.project(
      s,
      messages,
      answers,
      complete: (row) => bodies.presentedComplete(s, row),
      verified: (row) => bodies.complete(s, row),
    );
    session.record(layout);
    return layout;
  }

  void screenRows(TurnLayout layout) {
    session.record(layout);
    scheduleScreen();
  }

  void releaseScreen(int ticket) {
    if (ticket == generation && !_disposed) {
      _screenTimer?.cancel();
      if (_screenLayout != null) saveScreen();
    }
  }

  void scheduleScreen() {
    if (!localLaunchEnabled ||
        !archiveAvailable ||
        view == null ||
        _screenSuppressed == generation) {
      return;
    }
    if (_journal != null) {
      // A trailing debounce never fires during continuous output.
      if (_screenTimer?.isActive != true) {
        _screenTimer = Timer(const Duration(seconds: 1), saveScreen);
      }
      return;
    }
    _screenTimer?.cancel();
    _screenTimer = Timer(const Duration(milliseconds: 650), saveScreen);
  }

  LaunchReading? saveScreen() {
    _screenTimer?.cancel();
    if (joiningWindow) return null;
    if (!localLaunchEnabled || _screenSuppressed == generation) return null;
    final LaunchReading? local;
    try {
      local = LaunchReading.capture(this);
    } catch (_) {
      timing.start(Stage.cacheFailure);
      return null;
    }
    if (local != null) {
      // Queue the immutable, bounded disk projection. Erasure uses the same
      // lane so a delayed save cannot restore a cleared preview.
      final name = host;
      if (_journal != null) {
        _queueReading(local.journalData, idle: view?.active != true);
        return local;
      }
      _screenWrites = _screenWrites
          .then((_) async {
            final data = local!.encoded;
            if (data.length > 160000 || data == _lastScreen) return;
            await io.save(_screenKey(name), data);
            _lastScreen = data;
          })
          .catchError((Object _) {
            _lastScreen = null;
          });
    }
    return local;
  }

  void _savePassive(WarmReading local, {required bool finalPage}) {
    if (_journal == null ||
        !local.durable ||
        !localLaunchEnabled ||
        !identical(launchReading, local)) {
      return;
    }
    void persist() {
      if (!identical(launchReading, local) ||
          !localLaunchEnabled ||
          _disposed) {
        return;
      }
      final mark = local.moved ? local.currentMark : local.mark;
      final live = <Json>[];
      final gaps = <String>{};
      var gap = false;
      for (final row in local.mountedRows!) {
        gap = gap || local.mountedGaps.contains(row['key']);
        final nested = row['comments'];
        for (final visible in nested is List<Json> ? nested : [row]) {
          if (visible['slot'] == true ||
              !(LaunchReading.publicRow(visible) ||
                  visible['role'] == 'fileChanges')) {
            continue;
          }
          if (gap) gaps.add(str(visible['key']));
          gap = false;
          live.add(visible);
        }
      }
      final metadata = {for (final row in local.rows) row['key']: row};
      final saved = LaunchReading._select(live, gaps, mark, (row, budget) {
        if (row['role'] == 'fileChanges') return metadata[row['key']];
        if (row['slot'] == true || !LaunchReading.publicRow(row)) return null;
        final text = LaunchReading._tail(str(row['text']), budget);
        final old = metadata[row['key']];
        if (old != null &&
            old['version'] == row['version'] &&
            old['text'] == text &&
            old['partial'] == row['partial'] &&
            old['summary'] == row['summary']) {
          return old;
        }
        if (text.trim().isEmpty) return null;
        return {
          'key': row['key'],
          'role': row['role'],
          'text': text,
          'version': str(row['version']),
          if (row['partial'] == true) 'partial': true,
          if (row['summary'] is String) 'summary': row['summary'],
          'parsePaths': true,
        };
      });
      if (saved.rows.isEmpty) return;
      _queueReading({
        ...local.journalData,
        'rows': saved.rows,
        'mark': mark?.coordinates.encoded,
        'newTail': mark != null && local.newTail,
        'gaps': saved.gaps.toList(),
      }, idle: finalPage);
    }

    if (finalPage) {
      _passiveSave?.cancel();
      persist();
    } else if (_passiveSave?.isActive != true) {
      _passiveSave = Timer(const Duration(seconds: 1), persist);
    }
  }

  void _queueReading(Json record, {required bool idle}) {
    final name = host, journal = _journal!;
    _screenWrites = _screenWrites
        .then((_) async {
          await journal.save(name, record, idle: idle);
          if (_migratedHost != name) {
            await io.save(_screenKey(name), null);
            _migratedHost = name;
          }
        })
        .catchError((Object _) {
          journal.reset();
          timing.start(Stage.cacheFailure);
        });
  }

  // Read only the original encrypted partition. Never consult a different
  // account's drafts while the gateway is being verified.
  Future<void> prepareLocalInput(LaunchReading local) async {
    bool current() =>
        !_disposed &&
        identical(local, launchReading) &&
        view == null &&
        recovery.compose &&
        localLaunchEnabled;
    if (!current() || local is WarmReading || local.input != null) return;
    try {
      final owner = DraftUsage.owner(local.scope), key = local.editorKey;
      final values = await Future.wait([
        io.read('draft:$key'),
        io.read('cursor:$key'),
        io.read('pending:$key'),
      ]);
      if (!current() ||
          (values[2] ?? '').isNotEmpty ||
          await io.read('offline-owner:$host') != owner ||
          !current() ||
          local.edited ||
          local.input != null) {
        return;
      }
      local.input = values[0] ?? '';
      local.selection = DraftCursor.parse(local.input!, values[1]);
      local.mayEdit = true;
      if (local.editable) resumeTiming?.call(Stage.localEditable);
      _changedStartup();
    } catch (_) {
      /* Leave the editor locked until authoritative reload. */
    }
  }

  void typeLocally(LaunchReading local, String value, TextSelection selection) {
    if (!identical(displayReading, local) ||
        (view != null && !pickerPaused) ||
        !local.editable ||
        !recovery.compose ||
        !WidgetsBindingState.foreground) {
      return;
    }
    local.editor.change(value, selection);
  }

  Future<void> retryReading() async {
    final local = launchReading;
    if (phase.isNotEmpty ||
        connected ||
        suspended ||
        !WidgetsBindingState.foreground) {
      return;
    }
    if (local == null) {
      if (awaitingResume) {
        await connect('https://$host', resuming: true);
      }
      return;
    }
    if (local is WarmReading) {
      _resume = (
        scope: local.scope,
        chat: local.chat,
        binding: local.binding,
        questions: null,
      );
      await connect(
        'https://$host',
        resuming: true,
        startupOwner: DraftUsage.owner(local.scope),
      );
    } else {
      await connect(
        'https://$host',
        startupOwner: DraftUsage.owner(local.scope),
      );
    }
  }

  void dismissReading() {
    launchReading = null;
    _changedStartup();
  }
}
