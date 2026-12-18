import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/task_alerts.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'alert_fixture.dart';
import 'fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = AlertFixture();
  final w = Workbench(io, alertPort: AndroidAlerts());
  await w.init();
  await w.connect(machine);
  runApp(
    ProviderScope(
      overrides: [workbenchProvider.overrideWith((_) => w)],
      child: const AssistantApp(),
    ),
  );
  Timer.periodic(const Duration(seconds: 5), (timer) {
    if (io.reads > 0) {
      io.addAlert();
      timer.cancel();
    }
  });
}
