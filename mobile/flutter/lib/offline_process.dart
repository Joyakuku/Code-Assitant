import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'gateway.dart';
import 'reading.dart';
import 'transport.dart';

// Same field order as the committed timeline's process-group fingerprint.
// A watch stamp alone cannot prove an older group's contents.
String processFingerprint(List<Json> entries) => sha256
    .convert(
      utf8.encode(
        jsonEncode([
          for (final row in entries)
            [
              for (final key in [
                'key',
                'version',
                'status',
                'title',
                'toolName',
                'timestamp',
                'model',
                'effort',
              ])
                row[key],
            ],
        ]),
      ),
    )
    .toString()
    .substring(0, 24);

class OfflineProcessReader {
  OfflineProcessReader(
    this.api,
    this.snapshot, {
    required this.current,
    required this.remaining,
    required this.keys,
  });
  final Gateway api;
  final Snapshot snapshot;
  final bool Function() current;
  final Set<String> keys;
  int remaining;
  static final _version = RegExp(r'^[0-9a-f]{24}$');
  void check(bool valid) {
    if (!current() || !valid) throw StateError('执行记录不完整或已变化，原副本保留');
  }

  void charge(int bytes) {
    remaining -= bytes;
    if (remaining < 0) throw StateError('执行记录与消息超过 16 MiB，原副本保留');
  }

  Future<List<Json>> collect(Json root) async {
    final count = root['processCount'];
    check(
      _version.hasMatch(str(snapshot.wire['sourceVersion'])) &&
          count is int &&
          count > 0 &&
          count <= 100000 - keys.length &&
          str(root['turnId']).isNotEmpty &&
          root['processCursor'] == root['key'] &&
          _version.hasMatch(str(root['version'])),
    );
    final pages = <List<Json>>[];
    String previous = '', next = '';
    do {
      check(true);
      final page = await readProcessPage(
        api,
        snapshot,
        root,
        previous: previous,
        next: next,
      );
      final items = rows(page['rows']);
      check(
        items.every(
              (r) =>
                  keys.add(r['key']) &&
                  _version.hasMatch(str(r['version'])) &&
                  (r['detailCursor'] == null || r['detailCursor'] == r['key']),
            ) &&
            keys.length <= 100000,
      );
      charge(utf8.encode(jsonEncode(items)).length);
      // A live request starts at the tail. Historical requests start at the head.
      if (pages.isEmpty) {
        check(page['hasEarlier'] != true || page['hasMore'] != true);
      } else if (previous.isNotEmpty) {
        check(page['hasMore'] == true);
      } else {
        check(page['hasEarlier'] == true);
      }
      final backward =
          previous.isNotEmpty || pages.isEmpty && page['hasEarlier'] == true;
      pages.add(items);
      previous = backward ? str(page['previous']) : '';
      next = backward ? '' : str(page['next']);
      if (previous.isEmpty && next.isEmpty) {
        final ordered = (backward ? pages.reversed : pages)
            .expand((e) => e)
            .toList();
        check(
          ordered.length == count &&
              processFingerprint(ordered) == root['version'],
        );
        for (final (i, row) in ordered.indexed) {
          if (row['truncated'] == true) ordered[i] = await _body(row);
        }
        return ordered;
      }
      check(pages.length < 2000 && pages.length < count);
    } while (true);
  }

  Future<Json> _body(Json row) async {
    final data = StringBuffer();
    int offset = 0, pages = 0;
    int? total;
    Json? first;
    do {
      check(++pages <= 2000);
      final page = await readBodyPage(
        api,
        snapshot,
        row,
        offset,
        total,
        allowImageOnly: true,
      );
      if (first == null && page['attachments'] != null) {
        charge(utf8.encode(jsonEncode(page['attachments'])).length);
      }
      first ??= page;
      check(
        page['truncated'] != true &&
            ['activityInputLength', 'activityOutputOffset'].every(
              (k) =>
                  (row[k] == null || row[k] == page[k]) && first![k] == page[k],
            ) &&
            jsonEncode(first['attachments']) == jsonEncode(page['attachments']),
      );
      final text = str(page['text']);
      charge(utf8.encode(text).length);
      total = page['bodyLength'];
      data.write(text);
      if (page['next'] == null) break;
      offset = page['next'];
    } while (true);
    return {
      ...row,
      'text': data.toString(),
      'truncated': false,
      for (final k in [
        'activityInputLength',
        'activityOutputOffset',
        'attachments',
      ])
        if (first[k] != null) k: first[k],
    };
  }
}
