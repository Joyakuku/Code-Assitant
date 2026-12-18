import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'tab_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = ProviderContainer(
    overrides: [
      transportProvider.overrideWithValue(TabFixture()..staged = 225),
    ],
  );
  final w = store.read(workbenchProvider);
  await w.connect(machine);
  await w.edit(
    '检查分支切换前后的滚动位置。',
    selection: const TextSelection(baseOffset: 2, extentOffset: 8),
  );
  await w.disconnect(pause: true);
  w.suspended = false;
  await w.connect(machine, resuming: true);
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
