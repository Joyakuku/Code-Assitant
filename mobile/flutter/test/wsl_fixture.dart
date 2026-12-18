import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'terminal_fixture.dart';
import 'fixture.dart';

final ubuntu = 'wsl:${'a' * 32}', debian = 'wsl:${'d' * 32}';

class WslFixture extends TerminalFixture {
  final enabled = {ubuntu, debian};
  final live = {debian};
  final entries = <Json>[
    for (final host in [ubuntu, debian])
      {
        'id': host,
        'kind': 'wsl-cli',
        'enabled': true,
        'name': 'WSL Codex · ${host == ubuntu ? 'Ubuntu' : 'Debian'}',
      },
  ];
  Json rowPatch = {},
      detached = {},
      grants = {},
      after = {},
      response = {'ok': true, 'connected': true};
  bool desktop = true;
  String? createdHost;
  void Function()? onMarker;
  final posted = Completer<void>();
  @override
  Future<void> save(String name, String? value) async {
    await super.save(name, value);
    if (name.startsWith('wsl-attach:') && value != null) onMarker?.call();
  }

  Json identity(String host) {
    final active = live.contains(host);
    return {
      'host': host,
      'endpointId': host,
      'connected': active,
      'access': {
        'source': 'cli',
        'runtime': 'wsl',
        'readOnly': !active,
        'canSend': active,
        'canReconnect': true,
        'canApprove': active,
        'canChangeModel': active,
        'canConfigure': active,
        'canInterrupt': active,
        'canUseSideChat': false,
        'canEditMessages': false,
        'canUseGoal': false,
        ...grants,
      },
    };
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    final host = q['host'] ?? q['entry'] ?? '';
    if (uri.path.endsWith('/reconnect') && body != null) {
      calls.add(path);
      writes.add(path);
      bodies.add(body);
      if (!posted.isCompleted) posted.complete();
      await receipt?.future;
      live.add(host);
      if (lose) throw TimeoutException('lost');
      return response;
    }
    final data = await super.request(path, body);
    if (path == '/api/auth') {
      data['enabledClients'] = [
        if (desktop) 'codex',
        cli,
        'deepseek',
        ...enabled,
      ];
    }
    if (path == '/api/clients') {
      final parent = rows(data['clients']).first;
      final children = rows(parent['entries']);
      children.first['enabled'] = desktop;
      parent['entries'] = [...children, ...entries];
    }
    if (!host.startsWith('wsl:')) return data;
    if (uri.path == '/api/sessions') {
      if (body != null) return {'id': second, 'host': createdHost ?? host};
      return {
        ...data,
        'sessions': [
          for (final r in rows(data['sessions']))
            <String, dynamic>{...r, ...identity(host), ...rowPatch},
        ],
      };
    }
    if (uri.path.endsWith('/sync') && data['meta'] != null) {
      obj(data['meta']).addAll({
        ...identity(host),
        'provider': 'original',
        if (!live.contains(host)) ...detached,
        if (live.contains(host)) ...after,
      });
    }
    if (uri.path == '/api/projects') {
      data['projects'] = [
        for (final prefix in [host, 'local'])
          {
            'host': host,
            'key': '$prefix|/demo/Atlas',
            'name': 'Atlas',
            'type': 'cli',
            'cwd': '/demo/Atlas',
            'environment': 'cli|$host',
          },
      ];
    }
    return data;
  }
}
