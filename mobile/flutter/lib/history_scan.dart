import 'dart:async';
import 'transport.dart';

/// A scan which exhausted its continuation budget may only be restarted
/// by a new explicit read, not the automatic transport retry.
final class HistoryScanStopped extends TimeoutException {
  HistoryScanStopped() : super('历史仍在准备');
}

/// A continuation belongs to a single logical read. Keep its unacknowledged
/// position in memory while the gateway prepares the directory. A new token
/// or an explicit reset immediately supersedes that position.
final class HistoryScan {
  HistoryScan({this.budget = const Duration(seconds: 45)});
  final Duration budget;
  final _elapsed = Stopwatch()..start();
  final _tokens = <String>{};
  static final _token = RegExp(r'^[a-f0-9]{32}$');
  bool _restarted = false;
  int _reads = 0;
  String? _pending;

  bool get started => _tokens.isNotEmpty || _restarted;
  bool permits([Duration delay = Duration.zero]) =>
      _reads < 32 && _elapsed.elapsed + delay < budget;

  Future<Json> read(
    Future<Json> Function(String? token) request, {
    required bool Function() current,
    bool resume = false,
  }) async {
    while (true) {
      if (!current()) throw StateError('读取已取消');
      final remaining = budget - _elapsed.elapsed;
      if (remaining <= Duration.zero || ++_reads > 32) {
        throw HistoryScanStopped();
      }
      final data = await request(
        _pending,
      ).timeout(remaining, onTimeout: () => throw HistoryScanStopped());
      if (!current()) throw StateError('读取已取消');
      if (data['readable'] == false) return data;
      final preparing = !resume || data['status'] == 'preparing';
      // A server deadline covers the whole scan. Do not hand it to the
      // preparation poller, launch /sync, or restart the same search.
      if (resume && preparing && data['reason'] == 'scan_exhausted') {
        throw HistoryScanStopped();
      }
      final reset =
          preparing &&
          (resume ? data['reason'] == 'scan_reset' : data['scanReset'] == true);
      if (reset) {
        if (_restarted || data.containsKey('scan')) {
          throw HistoryScanStopped();
        }
        _restarted = true;
        _pending = null;
        continue;
      }
      final more =
          preparing &&
          (resume ? data['reason'] == 'scan' : data.containsKey('scan'));
      if (!more) {
        if (data.containsKey('scan')) throw const FormatException('历史分页无效');
        if (!resume ||
            !preparing ||
            !const {'directory', 'unavailable'}.contains(data['reason'])) {
          _pending = null;
        }
        return data;
      }
      final next = str(data['scan']);
      if (next.length != 32 || !_token.hasMatch(next) || !_tokens.add(next)) {
        throw HistoryScanStopped();
      }
      _pending = next;
    }
  }
}
