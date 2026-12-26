import 'dart:convert';
import 'gateway.dart';
import 'slash_input.dart';
import 'transport.dart';

enum MailState { pending, checking, failed }

class LocalMessage {
  LocalMessage._(this.id, this.text, this.state) {
    if (!_identifier.hasMatch(id) || !valid(text)) {
      throw StateError('无法识别本机待发消息');
    }
  }
  static final _identifier = RegExp(
    r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
  );
  static bool valid(String text) =>
      text.length <= 100000 &&
      text.trim().isNotEmpty &&
      !SlashInput(text).reserved;
  final String id, text;
  final MailState state;
  Json get row => {'id': id, 'text': text, 'state': state.name};
}

/// Immutable FIFO. An unresolved delivery stays sealed across reconnects.
/// A changed record gets a new revision even when its text changes back.
class Outbox {
  const Outbox.empty() : items = const [], raw = null, damaged = false;
  const Outbox._damaged() : items = const [], raw = null, damaged = true;
  Outbox._(Iterable<LocalMessage> rows, this.raw)
    : items = List.unmodifiable(rows),
      damaged = false {
    if (items.isEmpty ||
        items.length > 100 ||
        raw!.length > 1000000 ||
        items.map((v) => v.id).toSet().length != items.length ||
        items.skip(1).any((m) => m.state != MailState.pending)) {
      throw StateError('待发列表超出容量或内容无效');
    }
  }
  final List<LocalMessage> items;
  final String? raw;
  final bool damaged;
  bool get occupied => damaged || items.isNotEmpty;
  bool get canAdd =>
      !damaged &&
      items.length < 100 &&
      (items.isEmpty || items.first.state == MailState.pending);
  factory Outbox.restore(String? raw) {
    if (raw == null) return const Outbox.empty();
    try {
      final data = jsonDecode(raw) as Json;
      if (data['version'] != 1 ||
          !LocalMessage._identifier.hasMatch(data['revision']) ||
          data.length != 3) {
        throw const FormatException();
      }
      return Outbox._([
        for (final row in data['items'] as List)
          if (row is Json && row.length == 3)
            LocalMessage._(
              row['id'],
              row['text'],
              MailState.values.byName(row['state']),
            )
          else
            throw const FormatException(),
      ], raw);
    } catch (_) {
      return const Outbox._damaged();
    }
  }
  Outbox _with(List<LocalMessage> next) => next.isEmpty
      ? const Outbox.empty()
      : Outbox._(
          next,
          jsonEncode({
            'version': 1,
            'revision': uuid.v4(),
            'items': [for (final item in next) item.row],
          }),
        );
  Outbox add(String text) {
    if (!canAdd) throw StateError('请先核对第一条待发或清理列表');
    return _with([
      ...items,
      LocalMessage._(uuid.v4(), text, MailState.pending),
    ]);
  }

  Outbox amend(LocalMessage item, String? text) {
    if (!items.contains(item) || item.state == MailState.checking) {
      throw StateError('此消息无法修改');
    }
    return _with([
      for (final m in items)
        if (m != item)
          m
        else if (text != null)
          LocalMessage._(
            m.state == MailState.failed ? uuid.v4() : m.id,
            text,
            MailState.pending,
          ),
    ]);
  }

  Outbox claim(LocalMessage item) {
    if (items.first != item || item.state != MailState.pending) {
      throw StateError('只能发送第一条待发消息');
    }
    return _with([
      LocalMessage._(item.id, item.text, MailState.checking),
      ...items.skip(1),
    ]);
  }

  Outbox settle(String id, {required bool accepted}) {
    final first = items.first;
    if (first.state != MailState.checking || first.id != id) {
      throw StateError('待发记录已变化');
    }
    return _with([
      if (!accepted) LocalMessage._(id, first.text, MailState.failed),
      ...items.skip(1),
    ]);
  }

  Future<void> replace(
    Transport io,
    String key,
    Outbox next, {
    Map<String, String?>? source,
    LocalMessage? toDraft,
    String? offlineEdit,
    bool clearEdit = false,
    Map<String, String?> route = const {},
  }) async {
    final name = 'outbox:$key';
    if (damaged ||
        next.damaged ||
        toDraft != null &&
            (source == null ||
                (source['draft'] ?? '').isNotEmpty ||
                !items.contains(toDraft) ||
                toDraft.state == MailState.checking ||
                next.items.any((row) => row.id == toDraft.id)) ||
        !await io.replaceDraft(
          {
            name: raw,
            ...route,
            if (clearEdit) 'offline-edit:$key': offlineEdit,
            'pending:$key': null,
            if (source != null)
              for (final entry in source.entries)
                '${entry.key}:$key': entry.value,
          },
          {
            name: next.raw,
            if (clearEdit) 'offline-edit:$key': null,
            if (source != null) ...{
              'draft:$key': toDraft?.text,
              'quotes:$key': null,
            },
          },
        )) {
      throw StateError('本机待发或原草稿已变化，请重新打开核对');
    }
  }
}
