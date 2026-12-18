import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:code_assistant/transport.dart';
import 'body_fixture.dart';

Json tailDelta(Json data, String path, String full) {
  final uri = Uri.parse(path);
  final known = uri.queryParametersAll['known'] ?? [];
  final tail = uri.queryParameters['tailFrom'];
  final list = rows(data['rows']);
  final same = [
    for (final r in list)
      if (known.contains("${r['key']}:${r['version']}")) r['key'],
  ];
  final points = tail == null ? 0 : int.parse(tail.split(':').last);
  return {
    ...data,
    'index': [
      for (final (i, row) in list.indexed)
        {...row, 'order': i}
          ..remove('text')
          ..remove('title'),
    ],
    'unchanged': same,
    'rows': [
      for (final (i, row) in list.indexed)
        if (!same.contains(row['key'])) {...row, 'order': i},
    ],
    if (tail != null &&
        points < full.runes.length &&
        !same.contains(list.last['key']))
      'bodyPrefix': {
        'key': list.last['key'],
        'points': points,
        'length': full.runes.length,
        'sha256': sha256
            .convert(utf8.encode(String.fromCharCodes(full.runes.take(points))))
            .toString(),
      },
  };
}

class TailFixture extends BodyFixture {
  TailFixture() {
    preview = '正在检查消息版本。🌙';
    chunks = [preview + ('第一段文字。é🌙\n\n' * 430)];
    active = true;
  }
  @override
  Json get answer => {
    ...super.answer,
    'turnStatus': active ? 'inProgress' : 'completed',
  };
  @override
  Json get questionRow => {
    ...super.questionRow,
    'version': 'c' * 24,
    'turnStatus': active ? 'inProgress' : 'completed',
  };
  final requests = <String>[];
  int? reject;
  Completer<void>? pending;
  void Function(Json)? alterDelta;
  void grow({bool done = false}) {
    source = String.fromCharCode(source.codeUnitAt(0) + 1) * 24;
    version = String.fromCharCode(version.codeUnitAt(0) + 1) * 24;
    active = !done;
    chunks.add('\n\n继续检查下一段 🌍。版本 ${version[0]}。');
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    if (!path.contains('mode=recent')) return data;
    requests.add(path);
    if (!path.contains('known=')) return data;
    await pending?.future;
    if (reject != null && path.contains('tailFrom=')) {
      throw HttpException('网关请求失败 ($reject)');
    }
    final result = tailDelta(data, path, full);
    alterDelta?.call(result);
    return result;
  }
}
