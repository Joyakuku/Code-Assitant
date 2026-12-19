import 'package:flutter/services.dart';
import 'transport.dart';

const backgroundModes = {'off': '关闭', 'smart': '智能保持', 'always': '持久在线'};

enum BackgroundDecision { stop, standby, finish, observe, restricted }

/// The gateway reports facts; only the platform can grant execution time.
class TaskSnapshot {
  const TaskSnapshot(
    this.stream,
    this.revision,
    this.running,
    this.waiting,
    this.complete,
  );
  final String stream;
  final int revision, running, waiting;
  final bool complete;

  factory TaskSnapshot.parse(Json data) {
    bool count(dynamic v) => v is int && v >= 0 && v <= 9007199254740991;
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(str(data['streamId'])) ||
        !count(data['revision']) ||
        data['revision'] == 0 ||
        !count(data['running']) ||
        !count(data['waiting']) ||
        data['complete'] is! bool) {
      throw const FormatException('任务状态不完整');
    }
    return TaskSnapshot(
      data['streamId'],
      data['revision'],
      data['running'],
      data['waiting'],
      data['complete'],
    );
  }

  BackgroundDecision decide(
    String mode, {
    required bool granted,
    bool stopped = false,
  }) {
    if (stopped || mode == 'off' || !backgroundModes.containsKey(mode)) {
      return BackgroundDecision.stop;
    }
    if (mode == 'smart' && complete && running == 0 && waiting > 0) {
      return BackgroundDecision.standby;
    }
    if (!granted) return BackgroundDecision.restricted;
    if (mode == 'always' || running > 0) return BackgroundDecision.observe;
    return complete ? BackgroundDecision.finish : BackgroundDecision.restricted;
  }
}

abstract interface class BackgroundHost {
  void listen(void Function(int, String)? listener);
  Future<bool> arm(String host, String mode, int generation);
  Future<bool> start(String host, String mode, int generation);
  Future<void> stop(int generation);
}

class AndroidBackground implements BackgroundHost {
  static const channel = MethodChannel('code_assistant/background');
  @override
  void listen(void Function(int, String)? listener) {
    channel.setMethodCallHandler(
      listener == null
          ? null
          : (call) async {
              final args = call.arguments;
              if (call.method == 'stopped' &&
                  args is Map &&
                  args['generation'] is int) {
                listener(args['generation'], str(args['reason']));
              }
            },
    );
  }

  Future<bool> _invoke(
    String name,
    int generation, [
    String? host,
    String? mode,
  ]) async {
    try {
      return await channel.invokeMethod<bool>(name, {
            'generation': generation,
            'host': ?host,
            'mode': ?mode,
          }) ==
          true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> arm(String host, String mode, int generation) =>
      _invoke('arm', generation, host, mode);
  @override
  Future<bool> start(String host, String mode, int generation) =>
      _invoke('start', generation, host, mode);
  @override
  Future<void> stop(int generation) async {
    await _invoke('stop', generation);
  }
}
