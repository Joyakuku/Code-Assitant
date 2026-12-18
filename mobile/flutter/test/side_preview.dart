import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'side_reply_fixture.dart';
import 'fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = SideReplyFixture()..ledger.populate();
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(io)],
  );
  final w = store.read(workbenchProvider);
  await w.connect(machine);
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
