part of 'workbench.dart';

class NetworkProbeResult {
  static const count = 5;
  NetworkProbeResult(List<double> samples)
    : successes = samples.length,
      average = samples.isEmpty
          ? null
          : samples.reduce((a, b) => a + b) / samples.length,
      variation = samples.length < 2
          ? null
          : [
                  for (int i = 1; i < samples.length; i++)
                    (samples[i] - samples[i - 1]).abs(),
                ].reduce((a, b) => a + b) /
                (samples.length - 1);

  final int successes;
  final double? average, variation;
  String get quality {
    if (successes == 0) return '无法连通';
    if (successes == count) {
      if (average! <= 150 && variation! <= 50) return '流畅';
      if (average! <= 400 && variation! <= 120) return '一般';
    }
    return '不稳定或较慢';
  }
}

/// One short foreground test. Only an explicit tap can start a new series.
class NetworkProbeController extends ChangeNotifier {
  NetworkProbeController(this.w) {
    w.addListener(_checkOwner);
  }
  final Workbench w;
  final _samples = <double>[];
  Timer? _next;
  NetworkProbeAttempt? _attempt;
  Object? _owner;
  NetworkProbeResult? result;
  String issue = '';
  bool busy = false;
  int completed = 0;

  Object? get _current {
    if (w._disposed ||
        !w.connected ||
        w.recovering ||
        w.suspended ||
        w.pickerPaused ||
        !WidgetsBindingState.foreground) {
      return null;
    }
    final io = w.io;
    return (
      w.connection,
      w.scope,
      w.view?.account,
      io is PrivateTransport ? io.authenticationEpoch : null,
    );
  }

  void _clear() {
    _next?.cancel();
    _attempt?.cancel();
    _attempt = null;
    _owner = null;
    _samples.clear();
    completed = 0;
    busy = false;
    issue = '';
    result = null;
  }

  /// Stop as soon as the test route is popped, before its exit animation.
  void stop() => _clear();

  void _checkOwner() {
    if (_owner != null && _current != _owner) {
      _clear();
      notifyListeners();
    }
  }

  void start() {
    if (busy || _current == null) return;
    _clear();
    _owner = _current;
    busy = true;
    notifyListeners();
    unawaited(_sample());
  }

  Future<void> _sample() async {
    _checkOwner();
    if (!busy) return;
    final attempt = _attempt = NetworkProbeAttempt();
    final timer = Stopwatch()..start();
    String problem = '';
    bool denied = false;
    double? elapsed;
    try {
      final reply = await attempt
          .read(w.io)
          .timeout(const Duration(seconds: 2));
      if (reply.length != 1 || reply['ok'] != true) {
        throw const FormatException('探测响应不匹配');
      }
      elapsed = timer.elapsedMicroseconds / 1000;
    } catch (error) {
      if (error is GatewayIdentityRejected ||
          error is GatewayHttpFailure && error.denied) {
        denied = true;
      } else if (error is StateError) {
        problem = '连接已变化，请重新连接后测试';
      } else if (error is HandshakeException) {
        problem = '无法核验私网证书，请检查电脑连接';
      } else if (!transientReadFailure(error) &&
          (error is! HttpException || error is GatewayHttpFailure)) {
        problem = '网关响应不匹配，请核对手机和电脑版本';
      }
    } finally {
      attempt.cancel();
    }
    if (_attempt != attempt) return;
    _attempt = null;
    _checkOwner();
    if (!busy) return;
    if (denied) {
      _clear();
      w._accessDenied();
      return;
    }
    if (elapsed != null) _samples.add(elapsed);
    completed++;
    if (problem.isNotEmpty) {
      busy = false;
      issue = problem;
    } else if (completed == NetworkProbeResult.count) {
      result = NetworkProbeResult(_samples);
      busy = false;
    } else {
      _next = Timer(const Duration(milliseconds: 150), _sample);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _clear();
    w.removeListener(_checkOwner);
    super.dispose();
  }
}
