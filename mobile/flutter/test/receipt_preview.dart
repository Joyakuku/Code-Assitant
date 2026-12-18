import 'package:code_assistant/queue_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'fixture.dart';
import 'control_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = ControlFixture()
    ..active = true
    ..populate()
    ..lose = true;
  final w = Workbench(io);
  await w.connect(machine);
  await w.edit('请核对发布说明，补充两张手机截图。');
  await w.act(w.view!, 'steer');
  io.lose = false;
  io.receiptStatus = 'accepted';
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff2655d4)),
      ),
      home: QueuePage(w, w.view!, w.generation),
    ),
  );
}
