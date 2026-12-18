import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'deep_session_fixture.dart';
import 'fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = DeepSessionFixture()..deepSample();
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(io)],
  );
  final w = store.read(workbenchProvider);
  await w.connect(machine);
  await w.choose(w.api.entries.last);
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
