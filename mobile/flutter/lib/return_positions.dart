import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'gateway.dart';

String bindingDigest(String value) =>
    sha256.convert(utf8.encode(value)).toString();

typedef _Key = ({String scope, String chat, String identity});

// A one-shot navigation hint. Reading it consumes it, so a regular back
// gesture, failed verification or canceled route cannot reopen a detail.
class ReturnPositions<T> {
  final _saved = <_Key, T>{};
  _Key _key(String scope, Snapshot s) =>
      (scope: scope, chat: s.chat.key, identity: bindingDigest(s.binding));

  void clear() => _saved.clear();

  void reconcile(String scope, Snapshot s, bool allowed) {
    final current = _key(scope, s);
    _saved.removeWhere(
      (k, _) =>
          k.scope != scope ||
          k.chat == current.chat && (!allowed || current != k),
    );
  }

  T? take(String scope, Snapshot s) {
    reconcile(scope, s, true);
    return _saved.remove(_key(scope, s));
  }

  void save(String scope, Snapshot s, T value) {
    if (s.account.isEmpty) return;
    take(scope, s);
    _saved[_key(scope, s)] = value;
    if (_saved.length > 12) _saved.remove(_saved.keys.first);
  }
}
