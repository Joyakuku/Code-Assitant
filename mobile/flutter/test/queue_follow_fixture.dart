import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/transport.dart';
import 'control_fixture.dart';

class ObservedQueue extends ControlFixture {
  String native = 'present';
  int reads = 0, journalReads = 0;
  bool fail = false;
  int? status;
  Completer<void>? blocked;
  @override
  Future<String?> read(String key) async {
    if (key.startsWith('queue-editor:')) journalReads++;
    return super.read(key);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final value = await super.request(path, body);
    if (body != null || !Uri.parse(path).path.endsWith('/message-management')) {
      return value;
    }
    reads++;
    if (status != null) throw GatewayHttpFailure(status!);
    if (fail) throw TimeoutException('simulated');
    if (native == 'absent') value.remove('nativeQueue');
    if (native == 'null') value['nativeQueue'] = null;
    if (native == 'bad') {
      value['nativeQueue'] = [
        {'id': 'x'},
      ];
    }
    final snapshot = obj(jsonDecode(jsonEncode(value)));
    final barrier = blocked;
    blocked = null;
    await barrier?.future;
    return snapshot;
  }
}
