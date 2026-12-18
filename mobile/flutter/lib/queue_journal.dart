import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'message_queue.dart';
import 'transport.dart';
import 'workbench.dart';

/// Single editor per conversation. Temporary side chats keep no text on disk.
class QueueJournal {
  QueueJournal(this.w, String scope, this.temporary, this.current)
    : key = 'queue-editor:$scope';
  final Workbench w;
  final String key;
  final bool temporary;
  final bool Function() current;
  String? _raw;
  String id = '', signature = '', text = '', attempt = '';
  bool get active => id.isNotEmpty;
  bool get uncertain => attempt.isNotEmpty;
  static final _id = RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$');
  final _cached = Expando<String>();
  String _signature(QueueItem item) => _cached[item] ??= sha256
      .convert(
        utf8.encode(
          jsonEncode([item.id, item.text, item.attachments, item.editId]),
        ),
      )
      .toString();
  void _guard() {
    if (!current()) throw StateError('会话已变化');
  }

  Future<String?> _read() async =>
      temporary ? w.temporaryDrafts[key] : await w.io.read(key);
  void _adopt(String? raw) {
    final data = raw == null ? <String, dynamic>{} : obj(jsonDecode(raw));
    if (raw != null &&
        (!_id.hasMatch(str(data['id'])) ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(str(data['signature'])) ||
            data['text'] is! String ||
            str(data['text']).runes.length > 100000 ||
            data['attempt'] != '' && !_id.hasMatch(str(data['attempt'])))) {
      throw StateError('无法核对本机编辑记录');
    }
    _raw = raw;
    id = str(data['id']);
    signature = str(data['signature']);
    text = str(data['text']);
    attempt = str(data['attempt']);
  }

  Future<void> restore() => w.serializeEditor(() async {
    _guard();
    final value = await _read();
    _guard();
    _adopt(value);
  });
  QueueItem? target(MessageQueue page) =>
      !active || uncertain || page.capabilities['edit'] != true
      ? null
      : page.queued
            .where((e) => e.id == id && _signature(e) == signature)
            .singleOrNull;
  bool applied(MessageQueue page) {
    if (!active || !uncertain) return false;
    final row = page.queued.where((e) => e.id == id).singleOrNull;
    if (row != null) return row.editId == attempt && row.text == text;
    final receipt = page.receipts.singleOrNull;
    final edit = obj(receipt?['edit']);
    return receipt?['id'] == id &&
        edit['status'] == 'applied' &&
        edit['id'] == attempt &&
        edit['text'] == text;
  }

  Future<void> begin(MessageQueue page, QueueItem item) async {
    if (active ||
        page.capabilities['edit'] != true ||
        !page.queued.contains(item)) {
      throw StateError('消息不可编辑');
    }
    await _replace(item.id, _signature(item), item.text, '');
  }

  Future<void> save(String value, {String reserve = ''}) async {
    if (!active || uncertain || reserve.isNotEmpty && !_id.hasMatch(reserve)) {
      throw StateError('请核对原消息');
    }
    await _replace(id, signature, value, reserve);
  }

  Future<void> discard() async {
    if (!active) throw StateError('请重新核对');
    await _replace('', '', '', '');
  }

  Future<void> _replace(
    String source,
    String digest,
    String value,
    String token,
  ) {
    final before = _raw;
    return w.serializeEditor(() async {
      _guard();
      if (value.runes.length > 100000 || await _read() != before) {
        throw StateError('本机记录有变化');
      }
      _guard();
      final raw = source.isEmpty
          ? null
          : jsonEncode({
              'id': source,
              'signature': digest,
              'text': value,
              'attempt': token,
            });
      if (temporary) {
        if (raw == null) {
          w.temporaryDrafts.remove(key);
        } else {
          w.temporaryDrafts[key] = raw;
        }
      } else {
        try {
          await w.io.save(key, raw);
        } catch (_) {
          if (await _read() != raw) rethrow;
        }
      }
      _adopt(raw);
    });
  }
}
