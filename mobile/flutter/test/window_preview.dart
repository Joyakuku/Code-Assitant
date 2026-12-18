import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'window_fixture.dart';
import 'window_media_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = ProviderContainer(
    overrides: [
      transportProvider.overrideWithValue(
        const bool.fromEnvironment('WINDOW_MEDIA')
            ? (WindowMediaFixture()..sample())
            : WindowFixture(),
      ),
    ],
  );
  await store.read(workbenchProvider).connect(machine);
  await store.read(workbenchProvider).edit('主会话的草稿留在这里');
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
