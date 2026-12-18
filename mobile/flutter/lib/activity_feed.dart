import 'dart:async';
import 'catalog.dart';
import 'gateway.dart';
import 'transport.dart';

// Keep the list/session subscription intact. The sidebar owns one extra
// activity stream, never an individual conversation or a write permission.
List<Json> activityTopics(Entry entry, List<String> ids) {
  if (!entry.codex) {
    return const [];
  }
  final selected = ids.toSet().take(1000).toList();
  final uuid = RegExp(r'^[a-f0-9-]{36}$');
  if (!selected.every(uuid.hasMatch)) return const [];
  return [
    for (var start = 0; start < selected.length; start += 500)
      {
        'kind': 'activity',
        'hosts': {entry.host: selected.skip(start).take(500).toList()},
      },
  ];
}

class ActivityFeed {
  ActivityFeed(this.api, this.entry, this.ids, this.current, this.publish);
  final Gateway api;
  final Entry entry;
  final List<String> ids;
  final bool Function() current;
  final void Function(Map<String, Activity>) publish;
  late final topics = activityTopics(entry, ids);
  Map<String, Activity> _states = {};
  StreamSubscription<void>? _stream;
  Timer? _periodic, _event;
  bool _closed = false, _reading = false, _pending = false, _full = false;
  int _streamVersion = 0, _failures = 0;
  bool get valid => !_closed && current();

  void start() => _schedule(full: true);

  void _cancelStream() {
    _streamVersion++;
    _stream?.cancel();
    _stream = null;
  }

  void close() {
    _closed = true;
    _event?.cancel();
    _periodic?.cancel();
    _cancelStream();
  }

  void _deny() {
    if (!valid) return;
    close();
    publish(const {});
  }

  void _schedule({bool full = false}) {
    if (!valid) return;
    _full |= full;
    _pending = true;
    if (_reading || _event != null) return;
    _event = Timer(
      full ? Duration.zero : const Duration(milliseconds: 140),
      _read,
    );
  }

  void _listen() {
    if (_stream != null || _failures >= 2 || topics.isEmpty) return;
    final version = ++_streamVersion;
    bool active() => valid && version == _streamVersion;
    void failed([Object? error]) {
      if (!active()) return;
      if (error is GatewayHttpFailure && error.denied) {
        _deny();
        return;
      }
      _cancelStream();
      _failures++;
      _periodic?.cancel();
      _periodic = Timer(
        const Duration(seconds: 3),
        () => _schedule(full: true),
      );
    }

    try {
      _stream = api.io
          .updates(topics)
          .listen(
            (_) {
              if (active()) _schedule();
            },
            onError: failed,
            onDone: failed,
            cancelOnError: true,
          );
    } catch (error) {
      failed(error);
    }
  }

  void _nextFull() {
    _periodic?.cancel();
    _periodic = Timer(
      Duration(seconds: _stream == null ? 8 : 20),
      () => _schedule(full: true),
    );
  }

  Future<void> _read() async {
    _event = null;
    if (!valid || _reading) return;
    _reading = true;
    final full = _full;
    _full = _pending = false;
    final batch = full ? ids : ids.take(1000).toList();
    try {
      var supported = false;
      final changes = await readActivity(
        api,
        entry,
        batch,
        () => valid,
        subscriptionAllowed: (allowed) => supported = allowed,
      );
      if (!valid) return;
      if (!supported) {
        _cancelStream();
      }
      // A missing row also clears its previous badge. Do not lose rows
      // outside the streamed subset when a change arrives.
      if (full) {
        _states = changes;
      } else {
        final next = Map.of(_states);
        for (final id in batch) {
          next.remove(id);
        }
        _states = next..addAll(changes);
      }
      publish(_states);
      if (full && supported) _listen();
      if (valid && (full || !supported)) _nextFull();
    } catch (error) {
      if (!valid) return;
      if (error is GatewayHttpFailure && error.denied) {
        _deny();
        return;
      }
      _cancelStream();
      publish(_states = {});
      _nextFull();
    } finally {
      _reading = false;
      if (_pending) _schedule(full: _full);
    }
  }
}
