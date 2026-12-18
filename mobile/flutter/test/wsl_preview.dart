import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'wsl_fixture.dart';
import 'fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = WslFixture();
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(io)],
  );
  final w = store.read(workbenchProvider);
  await w.connect(machine);
  await w.choose(w.api.entries.singleWhere((e) => e.id == ubuntu));
  await w.edit('再检查一下 Ubuntu 下的测试结果');
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
