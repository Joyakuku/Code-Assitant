import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'folding_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = FoldingFixture()
    ..populate(running: const bool.fromEnvironment('LIVE_STEPS'));
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(io)],
  );
  await store.read(workbenchProvider).connect(machine);
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
