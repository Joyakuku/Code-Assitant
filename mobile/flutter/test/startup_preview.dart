import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'startup_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = StartupFixture();
  final seed = Workbench(io);
  await seed.connect(machine);
  await seed.open(seed.chats.firstWhere((e) => e.id == second));
  await seed.edit('核对列表后再提交');
  await seed.disconnect();
  seed.dispose();
  io.gate = Completer();
  runApp(
    ProviderScope(
      overrides: [transportProvider.overrideWithValue(io)],
      child: const AssistantApp(),
    ),
  );
  await WidgetsBinding.instance.endOfFrame;
  await Future<void>.delayed(const Duration(seconds: 5));
  io.gate!.complete();
}
