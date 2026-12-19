part of 'offline.dart';

extension PreviewLibrary on OfflineLibrary {
  Future<void> forgetPreviews(String host) => _serial(() async {
    if (!supported || io is! PreviewTransport) return;
    _require(
      await _call({'op': 'previewForget', 'host': _digest('host:$host')}) ==
          true,
    );
  });

  Future<PreviewStore?> grantPreviews(
    String host,
    String scope,
    Snapshot s,
  ) async {
    if (!supported ||
        io is! PreviewTransport ||
        s.deep ||
        s.wire['temporary'] == true ||
        s.wire['attachedParent'] != null ||
        s.meta['temporary'] == true ||
        s.meta['attachedParent'] != null ||
        s.meta['preview'] == true ||
        !_hash.hasMatch(s.account)) {
      return null;
    }
    try {
      final target = await shelf(host, scope: scope);
      if (target == null) return null;
      return await _serial(() async {
        final grant = await target._call('previewGrant', {
          'client': _digest(jsonEncode([s.chat.entry.id, s.chat.entry.host])),
          'account': _digest('account:${s.account}'),
        });
        _require(_hash.hasMatch(str(grant)));
        return PreviewStore._(target, grant as String, s.binding);
      });
    } catch (_) {
      return null;
    }
  }
}

class PreviewUsage {
  PreviewUsage._(this._shelf, this._revision, this.bytes, this.count);
  final OfflineShelf _shelf;
  final String _revision;
  final int bytes, count;
}

extension PreviewInventory on OfflineShelf {
  Future<PreviewUsage> previewUsage() => library._serial(() async {
    final data = await _call('previewStorage') as Map;
    _require(
      _hash.hasMatch(str(data['revision'])) &&
          data['bytes'] is int &&
          data['bytes'] >= 0 &&
          data['count'] is int &&
          data['count'] >= 0,
    );
    return PreviewUsage._(this, data['revision'], data['bytes'], data['count']);
  });
  Future<void> discardPreviews(PreviewUsage usage) => library._serial(() async {
    _require(identical(usage._shelf, this) && usage.count > 0);
    _require(
      await _call('previewClear', {'revision': usage._revision}) == true,
    );
  });
}

// A grant is scoped to a verified account on a specific client. A new
// identity or authorization deletes the old lease and all its resources.
class PreviewStore {
  PreviewStore._(this._shelf, this._lease, this.binding);
  final OfflineShelf _shelf;
  final String _lease, binding;

  Future<Object?> _request(
    String op,
    String path,
    bool Function() current, [
    Json fields = const {},
  ]) => _shelf.library._serial(() async {
    try {
      await _shelf._guard();
      if (!current()) return null;
      return await _shelf.library._call({
        ..._shelf._route,
        'op': op,
        'lease': _lease,
        'id': _digest(jsonEncode([_lease, binding, path])),
        ...fields,
      });
    } catch (_) {
      return null;
    }
  });

  Future<({Uint8List bytes, String mime, String digest, int uid})?> read(
    String path,
    bool Function() current,
  ) async {
    final raw = await _request('previewGet', path, current);
    if (raw == null) return null;
    try {
      final header = jsonDecode((raw as Map)['header']) as List;
      final body = raw['body'] as Uint8List;
      _require(
        header.length == 3 &&
            body.isNotEmpty &&
            body.length <= 8 * mib &&
            header[0] == body.length &&
            const [
              'image/jpeg',
              'image/png',
              'image/webp',
            ].contains(header[1]) &&
            header[2] == await imageDigest(body) &&
            current() &&
            raw['uid'] is int &&
            raw['uid'] > 0,
      );
      return (
        bytes: body,
        mime: header[1] as String,
        digest: header[2] as String,
        uid: raw['uid'] as int,
      );
    } catch (_) {
      await drop(path, current);
      return null;
    }
  }

  Future<void> put(
    String path,
    bool Function() current,
    Uint8List bytes,
    String mime,
    String digest,
  ) async {
    await _request('previewPut', path, current, {
      'header': jsonEncode([bytes.length, mime, digest]),
      'body': bytes,
    });
  }

  Future<void> touch(String path, bool Function() current, int uid) async {
    await _request('previewTouch', path, current, {'uid': uid});
  }

  Future<void> drop(String path, bool Function() current) async {
    await _request('previewDrop', path, current);
  }
}
