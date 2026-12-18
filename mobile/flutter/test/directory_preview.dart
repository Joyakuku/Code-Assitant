import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'file_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(FileFixture())],
  );
  final w = store.read(workbenchProvider);
  await w.connect(machine);
  await w.edit('检查项目目录，保留原草稿');
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
