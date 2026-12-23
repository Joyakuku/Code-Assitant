import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'transport.dart' show Json, samePayload;

abstract interface class ReadingPort {
  Future<List<Uint8List>> readFrames(String host);
  Future<String?> storeFrame(String host, String? receipt, Uint8List data);
  Future<void> eraseFrames(String host);
}

mixin AndroidReadingPort implements ReadingPort {
  static const _channel = MethodChannel('code_assistant/reading');
  String _id(String host) => sha256.convert(utf8.encode(host)).toString();
  @override
  Future<List<Uint8List>> readFrames(String host) async => (await _channel
      .invokeListMethod<Uint8List>('read', {'host': _id(host)}))!;
  @override
  Future<String?> storeFrame(String host, String? receipt, Uint8List data) =>
      _channel.invokeMethod<String>('write', {
        'host': _id(host),
        'receipt': receipt,
        'data': data,
      });
  @override
  Future<void> eraseFrames(String host) =>
      _channel.invokeMethod<void>('erase', {'host': _id(host)});
}

/// Encrypted framing is handled by Android. Only display data crosses this
/// boundary. A receipt cannot be used with another host or a replaced file.
class ReadingJournal {
  ReadingJournal(this.port);
  final ReadingPort port;
  String? _host, _receipt;
  Json? _base;
  int _bytes = 0, _count = 0;
  bool get needsCheckpoint => _bytes >= 256 * 1024 || _count >= 128;

  void reset() {
    _host = null;
    _base = null;
    _receipt = null;
    _bytes = _count = 0;
  }

  Future<void> erase(String host) async {
    if (_host == host) reset();
    await port.eraseFrames(host);
  }

  static Map<String, Json> _index(Json data) {
    final list = (data['rows'] as List).cast<Json>();
    if (list.isEmpty || list.length > 110) throw const FormatException();
    final index = {for (final row in list) row['key'] as String: row};
    if (index.length != list.length) throw const FormatException();
    return index;
  }

  static Uint8List _encode(Json record) => utf8.encode(jsonEncode(record));

  static Future<Uint8List> _bytesFor(Json record) async {
    final rows = (record['rows'] ?? record['set'] ?? const []) as List;
    var n = 0;
    for (final row in rows) {
      n += (row['text'] as String).length;
      if (n > 32768) return compute(_encode, record);
    }
    return _encode(record);
  }

  static Json? delta(Json old, Json next) {
    final before = _index(old), after = _index(next);
    final set = <Json>[];
    for (final row in after.values) {
      final previous = before[row['key']];
      if (samePayload(row, previous)) continue;
      final text = row['text'] as String;
      final prefix = previous?['text'] as String?;
      if (prefix != null && prefix.isNotEmpty && text.startsWith(prefix)) {
        set.add({
          ...row,
          'text': text.substring(prefix.length),
          'prefix': prefix.length,
        });
      } else {
        set.add(row);
      }
    }
    final patch = <String, dynamic>{
      if (!samePayload(before.keys.toList(), after.keys.toList()))
        'order': after.keys.toList(),
      if (set.isNotEmpty) 'set': set,
      for (final field in ['mark', 'open', 'title', 'gaps', 'newTail'])
        if (!samePayload(old[field], next[field])) field: next[field],
    };
    return patch.isEmpty ? null : patch;
  }

  static Json restore(List<Uint8List> frames) {
    if (frames.isEmpty || frames.length > 129) throw const FormatException();
    final base = jsonDecode(utf8.decode(frames.first)) as Json;
    if (base['schema'] != 2) throw const FormatException();
    var index = _index(base);
    // A long answer can have 128 small suffixes. Flatten each surviving
    // answer once so restoration never copies its whole prefix per frame.
    final pending = <String, StringBuffer>{};
    for (final frame in frames.skip(1)) {
      final patch = jsonDecode(utf8.decode(frame)) as Json;
      final order =
          (patch['order'] as List?)?.cast<String>() ?? index.keys.toList();
      if (order.isEmpty ||
          order.length > 110 ||
          order.toSet().length != order.length) {
        throw const FormatException();
      }
      final changed = <String>{};
      for (final row in (patch['set'] as List? ?? []).cast<Json>()) {
        if (!order.contains(row['key']) || !changed.add(row['key'] as String)) {
          throw const FormatException();
        }
        final key = row['key'] as String;
        if (row.containsKey('prefix')) {
          final prior = index[key]?['text'];
          if (prior is! String) throw const FormatException();
          final text = pending.putIfAbsent(key, () => StringBuffer(prior));
          if (text.length != row.remove('prefix')) {
            throw const FormatException();
          }
          text.write(row['text'] as String);
        } else {
          pending.remove(key);
        }
        index[key] = row;
      }
      if (!order.every(index.containsKey)) throw const FormatException();
      index = {for (final k in order) k: index[k]!};
      pending.removeWhere((key, _) => !index.containsKey(key));
      for (final field in ['mark', 'open', 'title', 'gaps', 'newTail']) {
        if (patch.containsKey(field)) base[field] = patch[field];
      }
    }
    for (final entry in pending.entries) {
      index[entry.key]!['text'] = entry.value.toString();
    }
    base['rows'] = index.values.toList();
    return base;
  }

  Future<bool> save(String host, Json data, {required bool idle}) async {
    final prior = _base;
    final matches =
        prior != null &&
        _host == host &&
        prior['scope'] == data['scope'] &&
        prior['binding'] == data['binding'];
    final compact = needsCheckpoint && (idle || _count >= 128);
    if (matches && !compact) {
      final patch = delta(prior, data);
      if (patch == null) return false;
      final bytes = await _bytesFor(patch);
      final receipt = await port.storeFrame(host, _receipt, bytes);
      if (receipt != null) {
        _bytes += bytes.length;
        _count++;
        _receipt = receipt;
        _base = data;
        return true;
      }
    }
    final bytes = await _bytesFor(data);
    final receipt = await port.storeFrame(host, null, bytes);
    if (receipt == null) throw StateError('本机存储不可用');
    _receipt = receipt;
    _host = host;
    _base = data;
    _bytes = _count = 0;
    return true;
  }
}
