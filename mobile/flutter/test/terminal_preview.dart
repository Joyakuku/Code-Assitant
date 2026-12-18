import 'package:code_assistant/main.dart';
import 'package:code_assistant/terminal_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'terminal_fixture.dart';
import 'fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = TerminalFixture();
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(io)],
  );
  final w = store.read(workbenchProvider);
  await w.connect(machine);
  const atTerminal = bool.fromEnvironment('OPEN_TEST_TERMINAL');
  if (atTerminal) {
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme(Brightness.light),
        darkTheme: theme(Brightness.dark),
        home: TerminalPage(w, w.draftKey),
      ),
    );
    return;
  }
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
