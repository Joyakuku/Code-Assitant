import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'turn_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(TurnFixture())],
  );
  await store.read(workbenchProvider).connect(machine);
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
