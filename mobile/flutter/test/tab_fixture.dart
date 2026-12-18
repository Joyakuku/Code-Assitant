import 'dart:async';
import 'dart:math';
import 'package:code_assistant/transport.dart';
import 'project_fixture.dart';

class TabFixture extends ProjectFixture {
  int total = 245;
  String prefix = 'atlas';
  bool gitDenied = false, failNext = false, duplicate = false;
  Completer<void>? firstPage;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    final response = await super.request(path, body);
    final endpoint = uri.pathSegments.last;
    if (endpoint == 'sync' && gitDenied && response['meta'] != null) {
      final meta = obj(response['meta']);
      meta['capabilities'] = {...obj(meta['capabilities']), 'git': false};
    }
    if (endpoint == 'workspace' && q['path'] == '') {
      final offset = int.parse(q['offset']!);
      if (offset == 0) await firstPage?.future;
      if (failNext) {
        failNext = false;
        throw StateError('network');
      }
      final end = min(offset + 200, total);
      return {
        ...response,
        'total': total,
        'nextOffset': end == total ? null : end,
        'entries': [
          for (var i = offset; i < end; i++)
            {
              'name': '$prefix-${duplicate && i == 200 ? 0 : i}.dart',
              'path': '$prefix-${duplicate && i == 200 ? 0 : i}.dart',
              'kind': 'file',
              'size': i * 118,
            },
        ],
      };
    }
    if (endpoint == 'git-history') {
      final n = min(85, int.parse(q['limit']!));
      return {
        'hasMore': n < 85,
        'commits': [
          for (var i = 0; i < n; i++)
            {
              'subject': '检查工作区状态 $i',
              'id': i.toRadixString(16).padLeft(40, '0'),
              'author': 'Atlas',
              'date': '2026-12-18',
            },
        ],
      };
    }
    if (endpoint == 'git-branches') {
      return {
        ...response,
        'branches': [
          ...rows(response['branches']),
          for (var i = 0; i < 50; i++)
            {'name': 'feature/atlas-$i', 'id': target, 'current': false},
        ],
      };
    }
    return response;
  }
}
