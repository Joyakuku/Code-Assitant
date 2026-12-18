import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

// A transcript only. This fixture has no process or network implementation.
class TerminalFixture extends Fixture {
  final actions = <Json>[], polls = <Uri>[];
  Iterable<Json> op(String name) => actions.where((e) => e['action'] == name);
  String id = '', loseAction = '', cwd = '/demo/Atlas';
  int? refused;
  bool missing = false, running = true, grant = true;
  Json reply = {}, metaPatch = {}, completionPatch = {};
  Completer<void>? inputGate, pollGate, completionGate;
  String buffer =
      '\x1b[?2004h\x1b[1;36mAtlas\x1b[0m  \x1b[32m~/Atlas\x1b[0m\r\n'
      '\$ ls\r\n\x1b[34mlib/     test/     docs/\x1b[0m\r\nREADME.md          pubspec.yaml\r\n\r\n'
      '\$ flutter test test/search_test.dart\r\n'
      '\x1b[32m✓\x1b[0m  Search restores the scroll position\r\n'
      '\x1b[32m✓\x1b[0m  Ignore stale results\r\n'
      '\x1b[32mAll tests passed!\x1b[0m\r\n\r\n\x1b[1;36mAtlas\x1b[0m  \x1b[32m~/Atlas\x1b[0m\r\n\$ ';
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    if (!uri.path.endsWith('/terminal')) {
      final result = await super.request(path, body);
      if (uri.path.endsWith('/sync') && result['meta'] != null) {
        final meta = <String, dynamic>{...obj(result['meta'])};
        meta['capabilities'] = {
          ...obj(meta['capabilities']),
          'terminal': grant,
        };
        return {
          ...result,
          'meta': {...meta, ...metaPatch},
        };
      }
      return result;
    }
    calls.add(path);
    if (refused != null) throw GatewayHttpFailure(refused!);
    if (q['mode'] != 'pty' ||
        q['host'] == null ||
        uri.path != '/api/sessions/$first/terminal') {
      throw StateError('route');
    }
    final source = {'mode': 'pty', 'host': q['host'], 'cwd': cwd};
    if (body == null && q['id'] == null) {
      return {...source, 'directory': 'project'};
    }
    if (body != null) {
      actions.add(body);
      if (body['action'] == 'open') id = body['id'];
      if (body['id'] != id) throw StateError('identity');
      if (body['action'] == loseAction) throw TimeoutException('lost');
      switch (body['action']) {
        case 'input':
          if (inputGate != null) await inputGate!.future;
          buffer +=
              '${str(body['data']).replaceAll(RegExp(r'\x1b\[(200|201)~'), '').trim()}\r\n/demo/Atlas\r\n\$ ';
          return {'accepted': true};
        case 'resize':
          return {'resized': true};
        case 'close':
          running = false;
          return {'closed': true};
        case 'complete':
          if (completionGate != null) await completionGate!.future;
          return {
            'replaceStart': 3,
            'replaceEnd': body['selectionStart'],
            'truncated': false,
            'candidates': [
              {'label': 'lib/', 'insertText': 'lib/'},
            ],
            if (body['text'] == 'cd li') 'truncated': true,
            ...completionPatch,
          };
      }
    } else {
      polls.add(uri);
      if (missing || q['id'] != id) throw TerminalMissing();
      if (pollGate != null) await pollGate!.future;
      if (q['waitMs'] == '1000') {
        await Future<void>.delayed(const Duration(milliseconds: 260));
      }
    }
    final pos = int.parse(q['after'] ?? '0');
    return {
      ...source,
      'output': String.fromCharCodes(buffer.runes.skip(pos)),
      'cursor': buffer.runes.length,
      'reset': false,
      'running': running,
      ...reply,
    };
  }
}
