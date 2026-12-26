import 'agent_notice.dart';
import 'passive_scope.dart';
import 'offline_process.dart';
import 'dart:convert';
import 'offline.dart';
import 'gateway.dart';
import 'reading.dart';
import 'transport.dart';
import 'workbench.dart';

class OfflineCapture {
  OfflineCapture(this.w)
    : ticket = w.generation,
      s = w.view!,
      host = w.host,
      scope = w.scope,
      initial = rows(jsonDecode(jsonEncode(w.messages))),
      cursor = w.before,
      batch = null;

  OfflineCapture._passive(OfflineBatch job, this.s)
    : w = job.w,
      batch = job,
      ticket = job.ticket,
      host = job.host,
      scope = job.scope,
      initial = rows(jsonDecode(jsonEncode(s.wire['rows']))),
      cursor = str(s.wire['before']) {
    final cut = initial.indexWhere((m) => m['key'] == cursor);
    if (cut > 0) initial.removeRange(0, cut);
  }
  final OfflineBatch? batch;
  Future<Snapshot> _fresh() =>
      batch?.verify(s.chat) ?? w.verifyTarget(s, ticket, writable: false);
  final Workbench w;
  final int ticket;
  final Snapshot s;
  final String host, scope;
  final List<Json> initial;
  String cursor;
  int savedFiles = 0, stepCount = 0;
  String status = '';
  bool cancelled = false, committing = false;
  bool get current =>
      !cancelled &&
      ticket == w.generation &&
      w.connected &&
      (batch?.current ?? (w.view?.binding == s.binding)) &&
      w.scope == scope &&
      w.host == host;
  void _guard(bool ok) {
    if (!current || !ok) throw StateError('会话、消息版本或历史分页已变化');
  }

  void _verifyRows(Snapshot fresh) {
    final page = rows(fresh.wire['rows']);
    final boundary = page.indexWhere((r) => r['key'] == fresh.wire['before']);
    if (boundary > 0) page.removeRange(0, boundary);
    _guard(
      fresh.binding == s.binding &&
          fresh.meta['temporary'] != true &&
          fresh.meta['attachedParent'] == null &&
          fresh.meta['readable'] != false &&
          fresh.meta['loadingHistory'] != true &&
          fresh.wire['readable'] != false &&
          fresh.wire['loadingHistory'] != true &&
          fresh.wire['temporary'] != true &&
          fresh.wire['attachedParent'] == null &&
          page.isNotEmpty &&
          page.length <= initial.length,
    );
    final tail = initial.skip(initial.length - page.length);
    String content(Iterable<Json> rows) => jsonEncode([
      for (final row in rows)
        [
          for (final key in const [
            'key',
            'version',
            'turnId',
            'interaction',
            'role',
            'kind',
            'phase',
            'title',
            'text',
            'output',
            'truncated',
            'attachments',
          ])
            row[key],
          if (row['kind'] == 'subAgentActivity') pureAgentNotice(row),
        ],
    ]);
    _guard(content(page) == content(tail));
    if (batch != null) {
      _guard(
        page.length == initial.length &&
            fresh.wire['before'] == s.wire['before'],
      );
      return;
    }
    final offset = w.messages.length - initial.length;
    _guard(offset >= 0 && content(w.messages.skip(offset)) == content(initial));
  }

  Future<int> capture({
    required bool history,
    bool attachments = false,
    bool processes = false,
    bool restart = false,
    required void Function(int) progress,
  }) async {
    _guard(initial.isNotEmpty);
    final fresh = batch == null ? await _fresh() : s;
    _verifyRows(fresh);
    final shelf = await w.library.shelf(host, scope: scope);
    _guard(shelf != null);
    final pages = [initial];
    final known = initial.map((r) => str(r['key'])).toSet();
    final seen = <String>{};
    int bytes = utf8.encode(jsonEncode(initial)).length;
    while (history && cursor.isNotEmpty) {
      _guard(seen.add(cursor) && seen.length <= 2000);
      final wire = await w.api.page(
        s.chat,
        'mode=older&limit=50&before=${encode(cursor)}',
        prose: s.separateProse,
      );
      _guard(safePage(s, wire));
      final page = rows(wire['rows']);
      final next = str(wire['before']);
      final boundary = page.indexWhere((r) => r['key'] == next);
      if (boundary > 0) page.removeRange(0, boundary);
      _guard(
        page.every((r) => known.add(r['key'])) &&
            (next.isEmpty || page.isNotEmpty),
      );
      pages.add(page);
      bytes += utf8.encode(jsonEncode(page)).length;
      if (bytes > archiveLimit || known.length > 100000) {
        throw StateError('记录过大，未替换已有副本');
      }
      cursor = str(wire['before']);
      progress(known.length);
    }
    final all = pages.reversed.expand((p) => p).toList();
    if (history) {
      for (final (i, row) in all.indexed) {
        if (row['truncated'] != true || isProcess(row)) continue;
        final key = str(row['key']), version = str(row['version']);
        if (key.isEmpty || !RegExp(r'^[a-f0-9]{24}$').hasMatch(version)) {
          continue;
        }
        final text = StringBuffer();
        int offset = 0;
        int? length;
        do {
          _guard(true);
          final piece = await readBodyPage(w.api, s, row, offset, length);
          _guard(true);
          final part = str(piece['text']);
          bytes += utf8.encode(part).length;
          if (bytes > archiveLimit) throw StateError('记录过大，未替换已有副本');
          text.write(part);
          length = piece['bodyLength'];
          offset = piece['next'] ?? length!;
        } while (offset < length!);
        all[i] = {...row, 'text': text.toString(), 'truncated': false};
      }
    }
    _guard(true);
    final details = <String, List<Json>>{};
    if (processes) {
      final reader = OfflineProcessReader(
        w.api,
        s,
        current: () => current,
        remaining: archiveLimit - bytes,
        keys: known,
      );
      for (final row in all.where(isProcess)) {
        _guard(true);
        status = '正在读取执行过程 · 已保存 $stepCount 条';
        progress(all.length);
        final steps = await reader.collect(row);
        details[row['key']] = steps;
        stepCount += steps.length;
      }
      status = '正在核对执行记录…';
      progress(all.length);
      _guard(true);
    }
    OfflineTransfer? transfer;
    if (attachments) {
      transfer = OfflineTransfer(shelf!, s, () => current, (value) {
        status = value;
        progress(all.length);
      });
      try {
        await transfer.run([
          ...all,
          ...details.values.expand((steps) => steps),
        ], restart: restart);
      } on StateError {
        rethrow;
      } catch (_) {
        throw StateError('附件读取中断。再次勾选可续传，原副本保留。');
      }
      savedFiles = transfer.count;
      status = '正在核对会话…';
    }
    final latest = await _fresh();
    _verifyRows(latest);
    if (details.isNotEmpty) {
      _guard(s.wire['sourceVersion'] == latest.wire['sourceVersion']);
      final watch = await w.api.page(s.chat, 'mode=watch&waitMs=0');
      _guard(
        watch['version'] == s.wire['sourceVersion'] && safeDetail(s, watch),
      );
    }
    _guard(true);
    committing = true;
    progress(all.length);
    await shelf!.store(
      s,
      all,
      scope: scope,
      earlier: cursor.isNotEmpty,
      transfer: transfer,
      processes: details,
      insertOnly: batch != null,
      current: () => current,
    );
    return all.length;
  }
}

// A batch reads the directory and protocol directly. It never opens a chat,
// attaches a runtime, changes the live subscription or loads a draft.
class OfflineBatch extends PassiveScope {
  OfflineBatch(super.w) : candidates = List.unmodifiable(w.chats);
  final List<Chat> candidates;
  bool started = false;
  final saved = <String>{}, skipped = <String>{}, failed = <String>{};
  String title = '', status = '正在核对离线存储…';
  int count = 0, stepCount = 0, savedFiles = 0;
  @override
  bool get current => super.current && w.archiveAvailable;

  Future<void> run(
    Set<String> keys,
    void Function() update, {
    bool processes = false,
    bool attachments = false,
  }) async {
    final targets = candidates.where((c) => keys.contains(c.key)).toList();
    check(
      !started &&
          keys.isNotEmpty &&
          targets.length == keys.length &&
          targets.map((c) => c.key).toSet().length == keys.length,
    );
    started = true;
    final shelf = await w.library.shelf(host, scope: scope);
    check(shelf != null);
    for (final chat in targets) {
      if (!current) break;
      title = chat.title;
      status = '正在核对对话…';
      count = 0;
      update();
      try {
        final s = await verify(chat);
        final old = await shelf!.existing(s);
        check(true);
        if (old != null) {
          skipped.add(chat.key);
        } else {
          final capture = OfflineCapture._passive(this, s);
          await capture.capture(
            history: true,
            processes: processes,
            attachments: attachments,
            progress: (n) {
              count = n;
              status = capture.committing
                  ? '正在保存本机副本…'
                  : capture.status.isEmpty
                  ? '已读取 $n 条消息'
                  : capture.status;
              if (current) update();
            },
          );
          saved.add(chat.key);
          stepCount += capture.stepCount;
          savedFiles += capture.savedFiles;
        }
      } catch (_) {
        if (!current) break;
        failed.add(chat.key);
      }
      if (current) update();
    }
  }
}
