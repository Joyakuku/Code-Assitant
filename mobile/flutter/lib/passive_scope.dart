import 'timing.dart';
import 'reply_files.dart';
import 'dart:convert';
import 'gateway.dart';
import 'transport.dart';
import 'workbench.dart';

class PassiveScope {
  PassiveScope(this.w)
    : ticket = w.generation,
      connection = w.connection,
      host = w.host,
      scope = w.scope,
      entry = w.entry!;
  final Workbench w;
  final int ticket, connection;
  final String host, scope;
  final Entry entry;
  bool cancelled = false;
  bool get current =>
      !cancelled &&
      w.generation == ticket &&
      w.connection == connection &&
      w.connected &&
      !w.suspended &&
      !w.pickerPaused &&
      w.host == host &&
      w.scope == scope &&
      w.entry == entry;

  void check(bool ok) {
    if (!current || !ok) throw StateError('对话目录、访问权限或历史已变化');
  }

  Future<Snapshot> verify(Chat chat) async {
    check(chat.entry == entry && chat.row["archived"] != true);
    final enabled = await w.api.authenticate();
    check(enabled.contains(entry.id));
    final live = await w.api.member(entry, chat.id, offset: w.directoryOffset);
    check(
      live != null &&
          live.key == chat.key &&
          [
            'cwd',
            'owner',
            'provider',
            'auth',
            'draftAccountIdentity',
          ].every((k) => jsonEncode(live.row[k]) == jsonEncode(chat.row[k])),
    );
    final fresh = await w.api.recent(live!);
    check(
      ['owner', 'provider', 'auth'].every(
        (key) =>
            live.row[key] == null ||
            fresh.meta[key] == null ||
            jsonEncode(live.row[key]) == jsonEncode(fresh.meta[key]),
      ),
    );
    final wire = fresh.wire;
    check(
      RegExp(r'^[a-f0-9]{64}$').hasMatch(fresh.account) &&
          (chat.row['draftAccountIdentity'] == null ||
              chat.row['draftAccountIdentity'] == fresh.account) &&
          (chat.row['cwd'] == null || chat.row['cwd'] == fresh.meta['cwd']) &&
          (w.view?.chat.key != chat.key || w.view?.binding == fresh.binding) &&
          safePage(fresh, wire) &&
          wire['hasNewer'] != true,
    );
    check((await w.api.authenticate()).contains(entry.id));
    return fresh;
  }
}

bool safePage(Snapshot s, Json wire) {
  return safeDetail(s, wire) &&
      wire['reset'] != true &&
      wire['gaps'] != true &&
      (wire['hasMore'] == null ||
          wire['hasMore'] == str(wire['before']).isNotEmpty) &&
      (wire['before'] == null || wire['before'] is String) &&
      (wire['hasEarlier'] == null ||
          wire['hasEarlier'] == str(wire['before']).isNotEmpty) &&
      wire['pending'] != true &&
      wire['rows'] is List &&
      (wire['rows'] as List).every(
        (v) => v is Json && str(v['key']).isNotEmpty,
      );
}

bool safeDetail(Snapshot s, Json wire) {
  return [wire, obj(wire['session']), obj(wire['meta'])].every(
    (v) =>
        v['readable'] != false &&
        v['temporary'] != true &&
        v['attachedParent'] == null &&
        v['loadingHistory'] != true &&
        v['archived'] != true &&
        v['sideChat'] != true &&
        v['parentId'] == null &&
        v['attachedParentId'] == null &&
        v['orphanedSideChat'] != true &&
        (identical(v, wire) || v['id'] == null || v['id'] == s.chat.id) &&
        v['available'] != false &&
        obj(v['access'])['readable'] != false &&
        (v['draftAccountIdentity'] == null ||
            v['draftAccountIdentity'] == s.account) &&
        (v['cwd'] == null || v['cwd'] == s.meta['cwd']) &&
        (s.deep || v['host'] == null || v['host'] == s.chat.entry.host) &&
        ['owner', 'provider', 'auth'].every(
          (key) =>
              v[key] == null || jsonEncode(v[key]) == jsonEncode(s.meta[key]),
        ),
  );
}

class WindowReader extends PassiveScope {
  WindowReader(super.w, this.chat, {this.expectedBinding});
  final String? expectedBinding;
  final Chat chat;
  final replyFiles = ReplyFiles(restrictToSession: true);
  Snapshot? snapshot;
  List<Json> messages = [];
  String before = '';
  final _seen = <String>{};
  bool busy = false;

  Future<void> load({bool earlier = false}) async {
    check(!busy && (!earlier || before.isNotEmpty && !_seen.contains(before)));
    busy = true;
    final mark = w.timing.start(earlier ? Stage.older : Stage.window);
    try {
      final fresh = await verify(chat);
      check(expectedBinding == null || expectedBinding == fresh.binding);
      check(snapshot == null || snapshot!.binding == fresh.binding);
      var wire = fresh.wire;
      if (earlier) {
        check(snapshot!.separateProse == fresh.separateProse);
        check(snapshot!.wire['sourceVersion'] == fresh.wire['sourceVersion']);
        final cursor = before;
        wire = await w.api.page(
          chat,
          'mode=older&limit=50&before=${encode(cursor)}',
          prose: fresh.separateProse,
        );
        check(
          safePage(fresh, wire) &&
              (wire['sourceVersion'] == null ||
                  wire['sourceVersion'] == fresh.wire['sourceVersion']) &&
              wire['before'] != cursor &&
              !_seen.contains(wire['before']),
        );
        final version = fresh.wire['sourceVersion'];
        if (version != null && wire['sourceVersion'] == null) {
          final stamp = await w.api.page(chat, 'mode=watch&waitMs=0');
          check(stamp['version'] == version && safeDetail(fresh, stamp));
        }
        check((await w.api.authenticate()).contains(entry.id));
      }
      final next = str(wire['before']);
      final page = rows(wire['rows']);
      final cut = page.indexWhere((r) => r['key'] == next);
      if (cut > 0) page.removeRange(0, cut);
      final keys = <String>{
        if (earlier)
          for (final m in messages) str(m['key']),
      };
      check(
        (next.isEmpty || page.isNotEmpty) &&
            page.every((r) => keys.add(r['key'])),
      );
      if (earlier) {
        _seen.add(before);
      } else {
        _seen.clear();
        replyFiles.reset();
        snapshot = fresh;
      }
      before = next;
      messages = [...page, if (earlier) ...messages];
      replyFiles.update(snapshot!, wire, page, messages);
      mark(earlier ? Stage.history : Stage.verified);
    } catch (_) {
      mark(current ? Stage.failed : Stage.cancelled);
      rethrow;
    } finally {
      busy = false;
    }
  }
}
