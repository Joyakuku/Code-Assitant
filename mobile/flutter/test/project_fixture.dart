import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

const samplePng =
    'iVBORw0KGgoAAAANSUhEUgAAANwAAACMCAMAAAAgCjdEAAAAJFBMVEXp7v/R2/mcsexig903YdInVc6+zPRGbdbi6P1vjuDb4/v///+J1ELSAAABJUlEQVR42u3cS3KDMBBFUfOxMc7+95uBJ0llIpRQ4nXOWUHfEiVg0rcbAAAAAL8wzct6v7p1mafjaY9t9NzNtsextOc+euJD9ueBttf1n8fv1lf7uaW13e9r89llPZNve+tdMnrQLo23Ss49+dXW1DaNHrNT0/tuHj1lp7klbhk9ZaelJS7vPfC2tsSNHrKbuFTiUolLJS6VuB8+TidOnDhx4sSJEydOXIG4EOJSiUslLpW4VOJSiUslLpW4VH1x5/+J/8k/uzhx4sSJOy8uhLhU4lKJSyUuVV/cJb4/xIkTJ07cyLgQ4lKJSyUulbhU4lKJS/Xv40pv1Si9D6X0JpvSO4hKb4+qvfer9Ma22rv2Sm9JrL3fsvZm0lvtnbIAAAAAx3wCJHexKfWT+qUAAAAASUVORK5CYII=';

class ProjectFixture extends Fixture {
  String repository = 'c' * 64, revision = 'd' * 40;
  String cwd = '/demo/Atlas';
  bool swapped = false,
      clean = false,
      merging = false,
      corrupt = false,
      conflict = false;
  String scope = '.', target = 'e' * 40;
  int staged = 1;
  bool extraBranch = false;
  Json gitStatus(Map<String, String> q) {
    final onlyStaged = q['section'] == 'staged';
    final offset = int.parse(q['offset'] ?? '0');
    final entries = [
      if (!clean) ...[
        for (var i = 0; i < staged; i++)
          {
            'path': i == 0 ? 'lib/main.dart' : 'lib/file$i.dart',
            'index': 'M',
            'worktree': i == 0 ? 'M' : '.',
            'submodule': false,
            'untracked': false,
            'conflict': false,
          },
        if (!onlyStaged)
          {
            'path': 'test/chat_test.dart',
            'untracked': true,
            'submodule': false,
            'index': '?',
            'worktree': '?',
            'conflict': false,
          },
      ],
    ];
    return {
      'available': true,
      'branch': 'main',
      'commit': revision,
      'version': repository,
      'scope': scope,
      'section': onlyStaged ? 'staged' : 'all',
      'operation': merging ? 'merge' : null,
      'counts': {
        'total': clean ? 0 : staged + 1,
        'staged': clean ? 0 : staged,
        'unstaged': clean || staged == 0 ? 0 : 1,
        'untracked': clean ? 0 : 1,
        'conflict': 0,
      },
      'entries': entries.skip(offset).take(200).toList(),
      'offset': offset,
      'total': entries.length,
      'nextOffset': entries.length > offset + 200 ? offset + 200 : null,
    };
  }

  Completer<void>? wait;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    if (uri.path.endsWith('/git-action') && body != null) {
      writes.add(path);
      bodies.add(body);
      if (receipt != null) await receipt!.future;
      if (lose) throw TimeoutException('lost');
      final action = body['action'];
      return {
        'outcome': conflict ? 'conflict' : 'success',
        'state': {
          'available': true,
          'version': '7' * 64,
          'scope': scope,
          'branch': corrupt
              ? 'wrong'
              : ['switch-branch', 'create-branch'].contains(action)
              ? body['branch']
              : 'main',
          'commit': action == 'switch-branch' ? target : revision,
          'operation': conflict ? 'merge' : null,
        },
      };
    }
    if (!uri.path.contains('/workspace') || body != null) {
      final data = await super.request(path, body);
      for (final row in rows(data['sessions'])) {
        if (row['id'] == first) row['cwd'] = cwd;
      }
      return data;
    }
    calls.add(path);
    await wait?.future;
    final file = q['path'] ?? '';
    switch (uri.pathSegments.last) {
      case 'workspace':
        final entries = <Json>[
          if (file.isEmpty) ...[
            {'kind': 'directory', 'name': 'lib', 'path': 'lib'},
            {'kind': 'directory', 'name': 'test', 'path': 'test'},
            {
              'kind': 'file',
              'name': 'README.md',
              'path': 'README.md',
              'size': 2914,
            },
            {
              'kind': 'file',
              'name': 'pubspec.yaml',
              'path': 'pubspec.yaml',
              'size': 734,
            },
            if (q['hidden'] == 'true')
              {
                'kind': 'file',
                'name': '.gitignore',
                'path': '.gitignore',
                'size': 76,
              },
            {'kind': 'blocked', 'name': 'external', 'path': 'external'},
          ] else if (file == 'lib')
            {
              'kind': 'file',
              'name': 'main.dart',
              'path': 'lib/main.dart',
              'size': 232,
            },
        ].where((e) => str(e['name']).contains(q['search'] ?? '')).toList();
        return {
          'path': file,
          'sort': q['sort'],
          'entries': entries,
          'total': entries.length,
          'nextOffset': null,
        };
      case 'preview':
        if (file == 'assets/atlas.png') {
          return {
            'path': file,
            'name': 'atlas.png',
            'kind': 'image',
            'size': 398,
            'mime': 'image/png',
            'data': samplePng,
          };
        }
        return {
          'path': file,
          'name': file.split('/').last,
          'kind': 'text',
          'text': file == 'README.md'
              ? '# Atlas 项目\n\n本地开发与测试说明。\n\n[查看入口](lib/main.dart#L2)\n\n![示例截图](assets/atlas.png)'
              : 'void main() {\n  runApp(const Atlas());\n}',
        };
      case 'git-status':
        return gitStatus(q);
      case 'git-diff':
      case 'git-history-diff':
        if (swapped) repository = 'f' * 64;
        return {
          'path': file,
          'section': q['section'],
          'kind': 'diff',
          'text':
              '--- lib/main.dart\n+++ lib/main.dart\n@@ -1,3 +1,3 @@\n void main() {\n-  runApp(Atlas());\n+  runApp(const Atlas());\n }',
        };
      case 'git-history':
        return {
          'commits': [
            {
              'subject': '保留分支切换前的阅读位置',
              'author': 'Atlas',
              'date': '2026-12-17T10:00:00Z',
              'id': revision,
            },
          ],
        };
      case 'git-branches':
        return {
          'branches': [
            if (extraBranch)
              {'name': 'feature', 'id': target, 'current': false},
            {
              'name': 'main',
              'id': revision,
              'current': true,
              'upstream': 'origin/main',
            },
          ],
        };
      case 'git-commit':
        return {
          'id': revision,
          'message': '保留分支切换前的阅读位置',
          'author': 'Atlas',
          'entries': [
            {'path': 'lib/main.dart', 'change': 'M'},
          ],
        };
      default:
        throw StateError('unexpected path');
    }
  }
}
