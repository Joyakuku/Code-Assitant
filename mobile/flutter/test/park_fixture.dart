import 'dart:async';
import 'package:code_assistant/transport.dart';
import 'fixture.dart';

class ParkFixture extends Fixture implements SuspendableTransport {
  int stops = 0, parks = 0, wakes = 0;
  bool parked = false;
  int _epoch = 0;
  Completer<void>? delay;
  @override
  Future<void> park() async {
    parks++;
    final ticket = ++_epoch;
    await delay?.future;
    if (_epoch == ticket) parked = true;
  }

  @override
  Future<void> close() async {
    _epoch++;
    stops++;
    parked = false;
  }

  @override
  Future<void> connect(String host, void Function(String) report) async {
    if (parked) {
      parked = false;
      wakes++;
      report('正在复核私网节点');
      report('已复用私网节点');
    }
    await super.connect(host, report);
  }
}
