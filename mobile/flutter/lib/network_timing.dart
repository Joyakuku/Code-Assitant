import 'dart:async';
import 'dart:collection';
import 'dart:math';

enum NetworkLevel {
  off('关闭并清空'),
  light('轻量'),
  detailed('详细');

  const NetworkLevel(this.label);
  final String label;
}

enum TransferEnd { complete, failed, cancelled }

/// Only these labels can enter the report. Neither the URI nor its final
/// segment (which can be a filename, account or token) is retained.
enum RequestKind {
  auth('认证'),
  resume('会话恢复'),
  clients('接入列表'),
  sessions('会话目录'),
  recent('最近消息'),
  older('历史分页'),
  body('消息正文'),
  process('执行过程'),
  range('区间消息'),
  watch('状态监听'),
  side('侧聊'),
  delivery('回执'),
  send('发送'),
  queue('队列'),
  updates('实时订阅'),
  upload('上传'),
  download('下载'),
  asset('预览资源'),
  reply('回复请求'),
  stop('停止'),
  terminal('终端'),
  other('其他');

  const RequestKind(this.label);
  final String label;
  static RequestKind classify(String path) {
    final cut = path.indexOf('?');
    final route = cut < 0 ? path : path.substring(0, cut);
    final last = route.substring(route.lastIndexOf('/') + 1);
    if (last == 'sync' && cut >= 0) {
      return switch (RegExp(
        r'[?&]mode=(recent|older|body|process|range|watch)(&|$)',
      ).firstMatch(path)?.group(1)) {
        'recent' => recent,
        'older' => older,
        'body' => body,
        'process' => process,
        'range' => range,
        'watch' => watch,
        _ => other,
      };
    }
    if (route.contains('/desktop-images/') || route.contains('/files/')) {
      return asset;
    }
    return switch (last) {
      'auth' => auth,
      'resume' => resume,
      'clients' => clients,
      'sessions' || 'list' => sessions,
      'side-chat' => side,
      'delivery' => delivery,
      'send' => send,
      'message-management' => queue,
      'updates' => updates,
      'upload' || 'draft-upload' => upload,
      'download' || 'content' => download,
      'preview' => asset,
      'reply-request' => reply,
      'interrupt-turn' => stop,
      'terminal' => terminal,
      _ => other,
    };
  }
}

typedef GatewaySample = ({
  int verifyUs,
  int prepareUs,
  int rawBytes,
  int sentBytes,
  String? connection,
});
typedef RequestRecord = ({
  RequestKind kind,
  bool post,
  int status,
  int bytes,
  int elapsed,
  TransferEnd end,
  String? id,
  int? headersMs,
  int? firstMs,
  GatewaySample? gateway,
});
typedef TrafficSecond = ({int second, int bytes, Map<String, int> groups});

/// One log per transport. No background timer, storage or logging callbacks.
class NetworkTiming {
  NetworkTiming({int Function()? milliseconds}) {
    final watch = Stopwatch()..start();
    _clock = milliseconds ?? () => watch.elapsedMilliseconds;
  }
  late final int Function() _clock;
  final _requests = Queue<RequestRecord>();
  final _windows = <int, Map<String, int>>{};
  int _epoch = 0, _origin = 0;
  int _offered = 0, _reused = 0;
  int get offered => _offered;
  int get reused => _reused;
  void recordResume(int offered, int reused) {
    if (_level == NetworkLevel.off ||
        offered <= 0 ||
        reused < 0 ||
        reused > offered) {
      return;
    }
    _offered += offered;
    _reused += reused;
  }

  NetworkLevel _level = NetworkLevel.off;
  NetworkLevel get level => _level;
  List<RequestRecord> get requests => List.unmodifiable(_requests);
  bool get hasData => _requests.isNotEmpty || _windows.isNotEmpty;
  void select(NetworkLevel next) {
    if (_level == next) return;
    _level = next;
    clear();
  }

  void clear() {
    _epoch++;
    _offered = _reused = 0;
    _requests.clear();
    _windows.clear();
    _origin = _clock();
  }

  NetworkSample? begin(String path, {required bool post}) {
    if (level == NetworkLevel.off) return null;
    try {
      String? id;
      if (level == NetworkLevel.detailed) {
        final rng = Random.secure();
        id = List.generate(
          8,
          (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
      }
      return NetworkSample._(
        this,
        _epoch,
        _clock(),
        RequestKind.classify(path),
        post,
        id,
      );
    } catch (_) {
      // A diagnostic failure must not abort or retry the real request.
      return null;
    }
  }

  void _count(String key, int size, int now) {
    if (now < _origin || size <= 0) return;
    final second = (now - _origin) ~/ 1000;
    final bin = _windows.putIfAbsent(second, () {
      _windows.removeWhere((k, _) => k < second - 30);
      return <String, int>{};
    });
    final field = bin.length >= 8 && !bin.containsKey(key) ? '其余请求' : key;
    bin[field] = (bin[field] ?? 0) + size;
  }

  List<TrafficSecond> get traffic {
    if (_level != NetworkLevel.detailed) return const [];
    final end = (_clock() - _origin) ~/ 1000;
    final result = <TrafficSecond>[];
    for (int i = max(0, end - 30); i < end; i++) {
      final groups = _windows[i] ?? const <String, int>{};
      result.add((
        second: i + 1,
        bytes: groups.values.fold<int>(0, (a, b) => a + b),
        groups: Map<String, int>.unmodifiable(groups),
      ));
    }
    return result;
  }
}

class NetworkSample {
  NetworkSample._(
    this._log,
    this._epoch,
    this._start,
    this.kind,
    this.post,
    this._id,
  );
  final NetworkTiming _log;
  final int _epoch, _start;
  final RequestKind kind;
  final bool post;
  final String? _id;
  bool _done = false;
  int _status = 0, _bytes = 0;
  int? _headers, _first;
  GatewaySample? _gateway;
  bool get _live => !_done && _epoch == _log._epoch;
  String? get id => _live ? _id : null;

  // Response header fields are untrusted. Ignore duplicates, malformed
  // numbers, other request IDs and impossible clock ranges.
  void headers(int status, {List<String>? samples, List<String>? connections}) {
    if (!_live) return;
    _status = status;
    if (_id == null) return;
    try {
      final elapsed = _headers = max(0, _log._clock() - _start);
      final value = samples?.singleOrNull;
      if (status < 200 ||
          status >= 300 ||
          value == null ||
          value.length > 101 ||
          !RegExp(r'^[a-f0-9]{16}(,[0-9]{1,16}){5}$').hasMatch(value)) {
        return;
      }
      final fields = value.split(',');
      if (fields.first != _id) return;
      final n = fields.skip(1).map(int.parse).toList();
      if (n.any((v) => v > 9007199254740991) ||
          n[0] > n[1] ||
          n[1] > n[2] ||
          n[2] - n[0] > (elapsed + 2) * 1000) {
        return;
      }
      final conn = connections?.singleOrNull;
      _gateway = (
        verifyUs: n[1] - n[0],
        prepareUs: n[2] - n[1],
        rawBytes: n[3],
        sentBytes: n[4],
        connection:
            conn != null &&
                RegExp(r'^[a-f0-9]{16},[1-9][0-9]{0,8}$').hasMatch(conn)
            ? conn
            : null,
      );
    } catch (_) {}
  }

  void received(int size) {
    if (!_live || size <= 0) return;
    _bytes += size;
    if (_id == null) return;
    try {
      final now = _log._clock();
      _first ??= max(0, now - _start);
      _log._count('${kind.label} · $_id', size, now);
    } catch (_) {}
  }

  void finish(TransferEnd end) {
    if (!_live) return;
    _done = true;
    try {
      _log._requests.add((
        kind: kind,
        post: post,
        status: _status,
        bytes: _bytes,
        elapsed: max(0, _log._clock() - _start),
        end: end,
        id: _id,
        headersMs: _headers,
        firstMs: _first,
        gateway: _gateway,
      ));
      if (_log._requests.length > 96) _log._requests.removeFirst();
    } catch (_) {}
  }

  // Do not buffer or re-subscribe to a response. A paused download and
  // cancellation of an idle event stream must reach the socket immediately.
  Stream<List<int>> observe(Stream<List<int>> source) {
    late final StreamController<List<int>> out;
    late final StreamSubscription<List<int>> sub;
    out = StreamController<List<int>>(
      sync: true,
      onListen: () {
        sub = source.listen(
          (block) {
            received(block.length);
            out.add(block);
          },
          onError: (Object error, StackTrace stack) {
            finish(TransferEnd.failed);
            out.addError(error, stack);
          },
          onDone: () {
            finish(TransferEnd.complete);
            out.close();
          },
        );
      },
      onPause: () => sub.pause(),
      onResume: () => sub.resume(),
      onCancel: () {
        finish(TransferEnd.cancelled);
        return sub.cancel();
      },
    );
    return out.stream;
  }
}
