import 'dart:convert';
import 'package:crypto/crypto.dart';

// Derived data only. Never use these counts as a draft, delivery decision
// or recovery record. Group fields by the exact editor binding.
class DraftUsage {
  const DraftUsage(this.active, this.pending);
  final int active, pending;

  factory DraftUsage.decode(Object? raw) {
    if (raw case {'active': int active, 'pending': int pending}
        when active >= 0 &&
            pending >= 0 &&
            pending <= active &&
            active <= 9007199254740991) {
      return DraftUsage(active, pending);
    }
    throw StateError('本机草稿统计不可用');
  }

  static String owner(String scope) =>
      sha256.convert(utf8.encode('scope:$scope')).toString();

  static const fields = ['draft', 'quotes', 'files', 'composition', 'outbox'];
  static Map<String, Object>? field(String name) {
    final split = name.indexOf(':');
    if (split <= 0) return null;
    final index = fields.indexOf(name.substring(0, split));
    if (index < 0) return null;
    final key = name.substring(split + 1);
    final side = key.startsWith('side:');
    final root = side ? key.substring(5) : key;
    if (!root.startsWith('[')) return null;
    try {
      // A side key contains a second JSON array. The first array consists
      // only of JSON strings, so locate its end outside quoted values.
      var end = root.length;
      if (side) {
        var quoted = false;
        for (var i = 1; i < root.length; i++) {
          final unit = root.codeUnitAt(i);
          if (quoted && unit == 92) {
            i++;
            continue;
          }
          if (unit == 34) quoted = !quoted;
          if (!quoted && unit == 93) {
            end = i + 1;
            break;
          }
        }
        if (!root.startsWith(':[', end)) return null;
        final child = jsonDecode(root.substring(end + 1));
        if (child is! List ||
            child.length != 3 ||
            child[1] != false ||
            child[0] is! String ||
            child[2] is! String) {
          return null;
        }
      }
      if (jsonDecode(root.substring(0, end)) case [
        String scope,
        String binding,
      ] when scope.isNotEmpty && binding.isNotEmpty) {
        return {
          'owner': owner(scope),
          'session': sha256.convert(utf8.encode(key)).toString(),
          'bit': 1 << index,
        };
      }
    } on FormatException {
      return null;
    }
    return null;
  }
}

// Only main conversations with a verified binding can be listed offline.
// Keep presentation data out of the keys used by SharedPreferences.
abstract interface class DraftDirectoryPort {
  void describeDraft(String key, String title, String project, String app);
  Future<List<dynamic>> draftDirectory(String owner);
}

abstract interface class DraftUsagePort {
  Future<DraftUsage> draftUsage(String scope);
}
