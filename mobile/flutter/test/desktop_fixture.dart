import 'dart:convert';
import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class DesktopFixture extends Fixture {
  bool attached = false;
  int? rejection, afterRejection;
  String? rejectionCode;
  Json changes = {}, grants = {}, after = {}, directoryChanges = {};
  Json response = {'ok': true, 'connected': true};
  int attachedReads = 0;
  bool swapOnOpen = false;
  void Function()? onMarker;
  final posted = Completer<void>();
  @override
  Future<void> save(String name, String? value) async {
    await super.save(name, value);
    if (name.startsWith('desktop-attach:') && value != null) onMarker?.call();
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path);
    if (uri.path.endsWith('/reconnect') && body != null) {
      calls.add(path);
      writes.add(path);
      bodies.add(body);
      if (!posted.isCompleted) posted.complete();
      await receipt?.future;
      if (rejection != null) {
        throw GatewayHttpFailure(rejection!, code: rejectionCode);
      }
      attached = true;
      if (lose) throw TimeoutException('unknown');
      return response;
    }
    if (attached && afterRejection != null && path == '/api/auth') {
      throw GatewayHttpFailure(afterRejection!);
    }
    final data = obj(jsonDecode(jsonEncode(await super.request(path, body))));

    if (uri.path == '/api/sessions') {
      for (final r in rows(data['sessions'])) {
        r.addAll({
          'origin': 'desktop',
          'owner': 'local-owner',
          ...directoryChanges,
        });
      }
    }
    if (uri.path.endsWith('/sync') && data['meta'] != null) {
      if (attached) attachedReads++;
      final m = obj(data['meta']);
      m['access'] = Json.of(obj(m['access']))
        ..addAll({
          'source': 'desktop',
          'canReconnect': true,
          'runtime': attached ? 'desktop' : null,
          ...grants,
        });
      m.addAll({
        'connected': attached,
        'owner': 'original',
        'provider': 'provider',
        'auth': 'original',
        ...changes,
        if (attached) ...after,
        if (swapOnOpen && attachedReads > 1) 'owner': 'swapped',
      });
    }
    return data;
  }
}
