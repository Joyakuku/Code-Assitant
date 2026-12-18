import 'package:code_assistant/network_timing.dart';
import 'package:code_assistant/timing.dart';
import 'package:code_assistant/timing_page.dart';
import 'package:flutter/material.dart';

void main() {
  int ms = 0;
  final network = NetworkTiming(milliseconds: () => ms)
    ..select(NetworkLevel.detailed);
  final log = TimingLog(network);
  log.start(Stage.chat)(Stage.merged);
  final stream = network.begin('/api/updates', post: true)!;
  ms = 31;
  stream.headers(200);
  stream.received(48);
  ms = 1075;
  final sample = network.begin(
    '/api/sessions/demo/sync?mode=recent',
    post: false,
  )!;
  ms += 51;
  sample.headers(
    200,
    samples: ['${sample.id},80000,81400,92000,12580,4586'],
    connections: ['90abcdef12345678,3'],
  );
  ms += 4;
  sample.received(12580);
  ms += 2;
  sample.finish(TransferEnd.complete);
  ms = 2450;
  stream.received(190);
  ms = 3180;
  runApp(
    MaterialApp(
      theme: ThemeData(colorSchemeSeed: const Color(0xff2853ce)),
      home: TimingPage(log),
    ),
  );
}
