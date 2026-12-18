import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'archive_fixture.dart';

class StartupFixture extends ArchiveFixture {
  final attempts = <String>[];
  Completer<void>? gate, ownerGate;
  bool loseSetting = false, failOwner = false, needsLogin = false;
  String? nextIdentity;

  @override
  Future<void> connect(String host, void Function(String) report) async {
    attempts.add(host);
    report('正在核验电脑');
    await gate?.future;
    if (needsLogin) throw const PrivateFailure('请点按已保存的电脑重新授权');
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    if (path == '/api/auth' && nextIdentity != null) {
      data['sessionSync']['identity'] = nextIdentity;
    }
    return data;
  }

  @override
  Future<String?> read(String name) async {
    if (name.startsWith('offline-owner:')) {
      await ownerGate?.future;
      if (failOwner) throw StateError('unreadable');
    }
    return super.read(name);
  }

  @override
  Future<void> save(String name, String? value) async {
    if (loseSetting && name == 'local:connect-on-launch:v1') return;
    await super.save(name, value);
  }
}
