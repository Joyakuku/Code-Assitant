import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'reply_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = ReplyFixture()
    ..populate()
    ..sample();
  if (const bool.fromEnvironment('MESSAGE_HEADER')) {
    io.messages.first.addAll({
      'kind': 'functionCallOutput',
      'timestamp': DateTime(2026, 12, 16, 15, 42).millisecondsSinceEpoch,
    });
  }
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(io)],
  );
  await store.read(workbenchProvider).connect(machine);
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
