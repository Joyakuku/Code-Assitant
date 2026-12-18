part of 'offline.dart';

const _lockedPrefix = 'rejected-v2:';
bool _isDenied(String? route) =>
    route == OfflineLibrary._denied || route?.startsWith(_lockedPrefix) == true;

String? _rejectedOwner(String host, String route) {
  if (!route.startsWith(_lockedPrefix)) return null;
  final parts = route.substring(_lockedPrefix.length).split(':');
  if (parts.length != 3 ||
      parts.first != _digest('host:$host') ||
      !_hash.hasMatch(parts[1]) ||
      !RegExp(r'^[a-f0-9]{32}$').hasMatch(parts.last)) {
    return null;
  }
  return parts[1];
}

extension _RejectedRoutes on OfflineLibrary {
  // A denial must work even when the previous owner cannot be recovered.
  // Never infer an identity from the address, a display label or an old index.
  Future<String> _rejectionRoute(String host) async {
    if (io is DeviceVerification && io is DraftDirectoryPort) {
      try {
        final prior = await io.read(_key(host));
        if (prior != null) {
          String? owner = _rejectedOwner(host, prior);
          if (_hash.hasMatch(prior)) {
            owner = prior;
          } else if (_markerPattern.hasMatch(prior) &&
              (await _index())[host] == prior) {
            owner = _markerOwner(prior);
          }
          if (owner != null) {
            final nonce = _routeNonce();
            return '$_lockedPrefix${_digest('host:$host')}:$owner:$nonce';
          }
        }
      } catch (_) {
        // Fall back to an unaddressable denial.
      }
    }
    return OfflineLibrary._denied;
  }

  Future<void> _rememberRejected(String host) async {
    try {
      final hosts = await _previous();
      if (hosts.add(host)) {
        await io.save(_previousHosts, jsonEncode(hosts.toList()));
      }
    } catch (_) {
      // Discovery is optional. The durable denial takes priority.
    }
  }
}

// Do not expose a reader or any content through a revoked account. Even the
// confirmation object is private to this operation and verification lifetime.
class LockedCleanup {
  LockedCleanup._(this._access, this.host, this._owner, this._route);
  final RetainedAccess _access;
  final String host, _owner, _route;
  String get label => _owner.substring(0, 8);
  OfflineCleanup? _plan;
  bool _busy = false;
  Future<void> prepare() async {
    _require(_access.active && !_busy);
    _busy = true;
    _plan = null;
    try {
      final shelf = _CleanupOnlyShelf(_access, host, _owner, _route);
      _plan = await shelf.prepareCleanup(disconnected: () => _access.active);
    } finally {
      _busy = false;
    }
  }

  void cancel() => _plan = null;

  Future<void> erase() async {
    final plan = _plan;
    _require(plan != null && _access.active && !_busy);
    _busy = true;
    _plan = null;
    try {
      await plan!._shelf.clearAccount(plan, disconnected: () => _access.active);
      final library = _access._library;
      await library._serial(() async {
        await plan._shelf._guard();
        // Keep the rejection in force even after all indexed data is gone.
        await library.io.save(library._key(host), OfflineLibrary._denied);
        _require(
          await library.io.read(library._key(host)) == OfflineLibrary._denied,
        );
        _access._locked.remove(this);
      });
    } finally {
      _busy = false;
    }
  }
}

final class _CleanupOnlyShelf extends OfflineShelf {
  _CleanupOnlyShelf(
    RetainedAccess grant,
    String host,
    String owner,
    this._denial,
  ) : super._(grant._library, host, owner, grant);
  final String _denial;
  @override
  Map<String, String?> get _routeCheck => {library._key(host): _denial};
  @override
  void _checkAccess() {
    _require(
      unlocked &&
          _revision == library._revision(host) &&
          _rejectedOwner(host, _denial) == _owner,
    );
  }

  @override
  Future<Object?> _call(String op, [Json args = const {}]) {
    _require(op == 'list' && args.isEmpty);
    return super._call(op, args);
  }
}
