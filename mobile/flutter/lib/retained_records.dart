part of 'offline.dart';

const _detached = 'detached-v1:';
const _retainedKey = 'retained-records-v1';

const _previousHosts = 'offline-previous-hosts-v1';
String _accountsKey(String host) => 'offline-accounts:$host';
final _markerPattern = RegExp(r'^detached-v1:([0-9a-f]{64}):[0-9a-f]{32}$');
String _markerOwner(String marker) =>
    _markerPattern.firstMatch(marker)!.group(1)!;
String _routeNonce() {
  final random = Random.secure();
  final nonce = List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  return nonce;
}

String _newMarker(String owner) => '$_detached$owner:${_routeNonce()}';

// The label is for display only. Each handle belongs to one verification
// and keeps the exact encrypted route values needed for compare-and-swap.
class RetainedAccount {
  RetainedAccount._(this.host, this._marker, this._route, [this._accounts]);
  final String host, _marker, _route;
  final String? _accounts;
  String get _owner => _markerOwner(_marker);
  String get label =>
      '${_accounts == null ? "已移除" : "先前登录"} · 账号 ${_owner.substring(0, 8)}';
}

class RetainedAccess {
  RetainedAccess._(this._library, this._records, this._current);
  final OfflineLibrary _library;
  final List<RetainedAccount> _records;
  final _locked = <LockedCleanup>[];
  List<LockedCleanup> get locked =>
      active ? List.unmodifiable(_locked) : const [];
  final bool Function() _current;
  bool get active => _library._access == this && _current();
  List<RetainedAccount> get accounts =>
      active ? List.unmodifiable(_records) : const [];
  List<String> get hosts => accounts.map((a) => a.host).toSet().toList();
  void close() {
    if (_library._access == this) _library._access = null;
  }

  Future<OfflineShelf> open(String host) async =>
      openAccount(accounts.singleWhere((a) => a.host == host));

  Future<OfflineShelf> openAccount(RetainedAccount account) =>
      _library._serial(() async {
        _require(
          active &&
              _records.contains(account) &&
              !_library._rejected.contains(account.host),
        );
        final shelf = OfflineShelf._(
          _library,
          account.host,
          account._owner,
          this,
          account,
        );
        await shelf._guard();
        return shelf;
      });
}

extension RetainedRecords on OfflineLibrary {
  Future<Set<String>> _previous() async {
    final raw = jsonDecode(await io.read(_previousHosts) ?? '[]') as List;
    final hosts = raw.cast<String>().toSet();
    _require(
      hosts.length == raw.length &&
          hosts.every((host) => serveHost('https://$host') == host),
    );
    return hosts;
  }

  List<String> _parseAccounts(String host, String? raw) {
    if (raw == null) return [];
    final data = jsonDecode(raw) as List;
    _require(data.length == 3 && data[0] == 1 && data[1] == host);
    final records = (data[2] as List).cast<String>().toList();
    _require(
      records.every(_markerPattern.hasMatch) &&
          records.map(_markerOwner).toSet().length == records.length,
    );
    return records;
  }

  Future<void> _recordAccounts(String host, List<String> markers) async {
    final key = _accountsKey(host);
    final raw = markers.isEmpty ? null : jsonEncode([1, host, markers]);
    await io.save(key, raw);
    _require(await io.read(key) == raw);
    final hosts = await _previous();
    if (markers.isEmpty ? hosts.remove(host) : hosts.add(host)) {
      final index = hosts.isEmpty ? null : jsonEncode(hosts.toList());
      await io.save(_previousHosts, index);
      _require(await io.read(_previousHosts) == index);
    }
  }

  // Called while the regular route is blank. Only the immediately preceding
  // verified owner (or a matched v1 marker) can become a former account.
  Future<void> _switchAccount(String host, String? prior, String owner) async {
    if (io is! DeviceVerification) return;
    final raw = await io.read(_accountsKey(host));
    final records = _parseAccounts(host, raw);
    records.removeWhere((m) => _markerOwner(m) == owner);
    if (prior != null && !_rejected.contains(host)) {
      if (_hash.hasMatch(prior)) {
        records.removeWhere((m) => _markerOwner(m) == prior);
        records.insert(0, _newMarker(prior));
      } else if (_markerPattern.hasMatch(prior) &&
          _markerOwner(prior) != owner &&
          (await _index())[host] == prior) {
        records.removeWhere((m) => _markerOwner(m) == _markerOwner(prior));
        records.insert(0, prior);
      }
    }
    if (raw != null || records.isNotEmpty || _isDenied(prior)) {
      await _recordAccounts(host, records);
    }
  }

  Future<Map<String, String>> _index() async {
    final values = jsonDecode(await io.read(_retainedKey) ?? '{}') as Json;
    final result = <String, String>{};
    for (final e in values.entries) {
      _require(
        serveHost('https://${e.key}') == e.key &&
            _markerPattern.hasMatch(str(e.value)),
      );
      result[e.key] = e.value;
    }
    return result;
  }

  Future<void> _saveIndex(Map<String, String> values) async {
    final raw = values.isEmpty ? null : jsonEncode(values);
    await io.save(_retainedKey, raw);
    _require(await io.read(_retainedKey) == raw);
  }

  Future<void> detach(String host) {
    _require(serveHost('https://$host') == host && supported);
    _access?.close();
    _blocked.add(host);
    _revisions[host] = _revision(host) + 1;
    return _serial(() async {
      final key = _key(host);
      final owner = await io.read(key);
      if (owner == null || _isDenied(owner) || _rejected.contains(host)) {
        // Rejection is stronger than local screen-lock verification.
        if (_rejected.contains(host) && !_isDenied(owner)) {
          await io.save(key, OfflineLibrary._denied);
          _require(await io.read(key) == OfflineLibrary._denied);
        }
        return;
      }
      final index = await _index();
      if (owner.startsWith(_detached)) {
        _require(index[host] == owner);
        return;
      }
      _require(_hash.hasMatch(owner));
      final marker = _newMarker(owner);
      index[host] = marker;
      // An interrupted update may leave an inert index row, never a grant.
      await _saveIndex(index);
      _require(await io.read(key) == owner && !_rejected.contains(host));
      await io.save(key, marker);
      _require(await io.read(key) == marker);
    });
  }

  void closeRetained() => _access?.close();

  Future<RetainedAccess?> unlockRetained(bool Function() current) async {
    final device = io;
    if (!supported ||
        device is! DeviceVerification ||
        _checking ||
        !current()) {
      return null;
    }
    _checking = true;
    _access?.close();
    try {
      if (!await (device as DeviceVerification).verifyDevice() || !current()) {
        return null;
      }
      return await _serial(() async {
        _require(current());
        final detached = await _index();
        final previous = await _previous();
        final records = <RetainedAccount>[];
        final access = RetainedAccess._(this, records, current);
        for (final host in {...detached.keys, ...previous}) {
          _require(current());
          final route = await io.read(_key(host));
          if (route == null) continue;
          if (_isDenied(route)) {
            final owner = _rejectedOwner(host, route);
            if (owner != null && io is DraftDirectoryPort) {
              access._locked.add(LockedCleanup._(access, host, owner, route));
            }
            continue;
          }
          if (_rejected.contains(host)) continue;
          if (route == detached[host]) {
            records.add(RetainedAccount._(host, route, route));
          } else if (!_hash.hasMatch(route)) {
            continue;
          }
          if (!previous.contains(host)) continue;
          final raw = await io.read(_accountsKey(host));
          final owner = _hash.hasMatch(route) ? route : _markerOwner(route);
          for (final marker in _parseAccounts(host, raw)) {
            if (_markerOwner(marker) != owner) {
              records.add(RetainedAccount._(host, marker, route, raw));
            }
          }
        }
        _require(current());
        return _access = access;
      });
    } finally {
      _checking = false;
    }
  }

  Future<void> _unlinkIndex(String host) async {
    final records = await _index();
    if (records.remove(host) != null) await _saveIndex(records);
  }
}
