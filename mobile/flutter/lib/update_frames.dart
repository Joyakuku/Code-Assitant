import 'dart:async';

/// The POST updates endpoint sends only indexes into this subscription.
/// No text or identity from an event may be used as a chat response.
typedef UpdateFrame = ({Set<int> changed, Set<int> unavailable});

class UpdateFrames {
  UpdateFrames(this.count) {
    if (count < 1 || count > 16) throw RangeError.range(count, 1, 16);
  }

  final int count;
  static final _event = RegExp(
    r'^data: \{"changed":\[([0-9,]*)\],"unavailable":\[([0-9,]*)\]\}$',
  );
  static final _index = RegExp(r'^(0|[1-9][0-9]?)$');
  final _line = <int>[];
  bool _cr = false, _blank = false, _failed = false;
  Never _reject() {
    _failed = true;
    throw const FormatException('更新事件无效，请重新连接');
  }

  UpdateFrame _read() {
    final text = String.fromCharCodes(_line);
    if (text == ': heartbeat') {
      return (changed: const {}, unavailable: const {});
    }
    final m = _event.firstMatch(text);
    if (m == null) _reject();
    final seen = <int>{};
    final changed = <int>{}, unavailable = <int>{};
    for (final (list, target) in [(m[1]!, changed), (m[2]!, unavailable)]) {
      if (list.isEmpty) continue;
      for (final item in list.split(',')) {
        if (!_index.hasMatch(item)) _reject();
        final id = int.parse(item);
        if (id >= count || !seen.add(id)) _reject();
        target.add(id);
      }
    }
    if (seen.isEmpty) _reject();
    return (
      changed: Set<int>.unmodifiable(changed),
      unavailable: Set<int>.unmodifiable(unavailable),
    );
  }

  Iterable<UpdateFrame> add(List<int> bytes) sync* {
    if (_failed) _reject();
    for (final b in bytes) {
      if (_cr && b != 10) _reject();
      if (b == 13) {
        _cr = true;
      } else if (b == 10) {
        _cr = false;
        if (_line.isEmpty) _reject();
        if (_blank) {
          final frame = _read();
          _line.clear();
          _blank = false;
          yield frame;
        } else {
          _blank = true;
        }
      } else {
        if (_blank || b < 32 || b > 126 || _line.length >= 128) _reject();
        _line.add(b);
      }
    }
  }

  void finish() {
    if (_failed || _cr || _blank || _line.isNotEmpty) _reject();
  }

  Stream<UpdateFrame> decode(Stream<List<int>> input) => input.transform(
    StreamTransformer.fromHandlers(
      handleData: (bytes, sink) {
        for (final frame in add(bytes)) {
          sink.add(frame);
        }
      },
      handleDone: (sink) {
        try {
          finish();
        } on FormatException catch (e) {
          sink.addError(e);
        } finally {
          sink.close();
        }
      },
    ),
  );
}

// An async generator waiting for a heartbeat cannot release its socket until
// another event arrives. Propagate cancellation straight to the response.
Stream<Set<int>> watchUpdates(
  UpdateFrames parser,
  Future<Stream<List<int>>> Function() open,
  bool Function() current, {
  bool includeUnavailable = false,
  void Function()? cancelOpening,
  void Function(Set<int>)? unavailable,
  void Function()? observed,
}) {
  StreamSubscription<UpdateFrame>? input;
  var cancelled = false;
  late final StreamController<Set<int>> output;
  Future<void> start() async {
    try {
      final response = await open();
      if (cancelled || !current()) {
        await response.listen(null).cancel();
        if (!cancelled) await output.close();
        return;
      }
      input = parser
          .decode(response)
          .timeout(const Duration(seconds: 18))
          .listen(
            (frame) {
              if (cancelled || !current()) return;
              observed?.call();
              if (cancelled) return;
              if (frame.unavailable.isNotEmpty) {
                unavailable?.call(frame.unavailable);
                if (cancelled || !current()) return;
              }
              if (includeUnavailable && frame.unavailable.isNotEmpty) {
                output.add({...frame.changed, ...frame.unavailable});
              } else if (frame.changed.isNotEmpty) {
                output.add(frame.changed);
              }
            },
            onError: (Object error, StackTrace stack) {
              if (cancelled) return;
              output.addError(error, stack);
              output.close();
            },
            onDone: () {
              if (!cancelled) output.close();
            },
            cancelOnError: true,
          );
      if (output.isPaused) input?.pause();
    } catch (error, stack) {
      if (!cancelled && !output.isClosed) {
        output.addError(error, stack);
        await output.close();
      }
    }
  }

  output = StreamController<Set<int>>(
    onListen: start,
    onPause: () => input?.pause(),
    onResume: () => input?.resume(),
    onCancel: () async {
      cancelled = true;
      if (input == null) cancelOpening?.call();
      await input?.cancel();
    },
  );
  return output.stream;
}
